package com.example.whoop_companion

import android.Manifest
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothGattServer
import android.bluetooth.BluetoothGattServerCallback
import android.bluetooth.BluetoothGattService
import android.bluetooth.BluetoothManager
import android.bluetooth.le.AdvertiseCallback
import android.bluetooth.le.AdvertiseData
import android.bluetooth.le.AdvertiseSettings
import android.content.pm.PackageManager
import android.os.Build
import android.os.ParcelUuid
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.UUID

class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL = "whoop_companion/hr_broadcaster"
        private const val PERMISSION_REQUEST = 44102
        private val HEART_RATE_SERVICE = UUID.fromString("0000180d-0000-1000-8000-00805f9b34fb")
        private val HEART_RATE_MEASUREMENT = UUID.fromString("00002a37-0000-1000-8000-00805f9b34fb")
        private val CLIENT_CONFIGURATION = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb")
    }

    private var gattServer: BluetoothGattServer? = null
    private var measurementCharacteristic: BluetoothGattCharacteristic? = null
    private var advertiseCallback: AdvertiseCallback? = null
    private var pendingStart: MethodChannel.Result? = null
    private var lastMeasurement = byteArrayOf(0x10, 0)
    private val subscribedDevices = mutableSetOf<BluetoothDevice>()

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> startBroadcaster(result)
                    "stop" -> {
                        stopBroadcaster()
                        result.success(null)
                    }
                    "publish" -> {
                        val bytes = call.argument<ByteArray>("measurement")
                        if (bytes == null || bytes.size < 2) {
                            result.error("INVALID_MEASUREMENT", "Invalid Heart Rate Measurement", null)
                        } else {
                            publish(bytes)
                            result.success(null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun startBroadcaster(result: MethodChannel.Result) {
        val manager = getSystemService(BLUETOOTH_SERVICE) as BluetoothManager
        val adapter = manager.adapter
        if (adapter == null || !adapter.isEnabled) {
            result.error("BLUETOOTH_UNAVAILABLE", "Bluetooth is unavailable or disabled", null)
            return
        }
        val missing = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            listOf(Manifest.permission.BLUETOOTH_ADVERTISE, Manifest.permission.BLUETOOTH_CONNECT)
                .filter { checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED }
        } else {
            emptyList()
        }
        if (missing.isNotEmpty()) {
            if (pendingStart != null) {
                result.error("START_IN_PROGRESS", "Bluetooth permission request is already active", null)
                return
            }
            pendingStart = result
            requestPermissions(missing.toTypedArray(), PERMISSION_REQUEST)
            return
        }
        beginGattServer(manager, adapter, result)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != PERMISSION_REQUEST) return
        val result = pendingStart ?: return
        pendingStart = null
        if (grantResults.isEmpty() || grantResults.any { it != PackageManager.PERMISSION_GRANTED }) {
            result.error("PERMISSION_DENIED", "Bluetooth advertising permission was denied", null)
            return
        }
        val manager = getSystemService(BLUETOOTH_SERVICE) as BluetoothManager
        val adapter = manager.adapter
        if (adapter == null || !adapter.isEnabled) {
            result.error("BLUETOOTH_UNAVAILABLE", "Bluetooth is unavailable or disabled", null)
            return
        }
        beginGattServer(manager, adapter, result)
    }

    private fun beginGattServer(
        manager: BluetoothManager,
        adapter: BluetoothAdapter,
        result: MethodChannel.Result
    ) {
        if (advertiseCallback != null) {
            result.success(null)
            return
        }
        val advertiser = adapter.bluetoothLeAdvertiser
        if (advertiser == null) {
            result.error("ADVERTISING_UNAVAILABLE", "This device cannot advertise BLE services", null)
            return
        }
        val server = manager.openGattServer(this, gattCallback)
        if (server == null) {
            result.error("GATT_SERVER_UNAVAILABLE", "Could not open the BLE GATT server", null)
            return
        }
        gattServer = server
        val service = BluetoothGattService(HEART_RATE_SERVICE, BluetoothGattService.SERVICE_TYPE_PRIMARY)
        val characteristic = BluetoothGattCharacteristic(
            HEART_RATE_MEASUREMENT,
            BluetoothGattCharacteristic.PROPERTY_READ or BluetoothGattCharacteristic.PROPERTY_NOTIFY,
            BluetoothGattCharacteristic.PERMISSION_READ
        )
        characteristic.value = lastMeasurement
        characteristic.addDescriptor(
            BluetoothGattDescriptor(
                CLIENT_CONFIGURATION,
                BluetoothGattDescriptor.PERMISSION_READ or BluetoothGattDescriptor.PERMISSION_WRITE
            )
        )
        service.addCharacteristic(characteristic)
        measurementCharacteristic = characteristic
        pendingStart = result
        if (!server.addService(service)) {
            pendingStart = null
            closeGattServer()
            result.error("GATT_SERVICE_FAILED", "Could not add the Heart Rate service", null)
        }
    }

    private val gattCallback = object : BluetoothGattServerCallback() {
        override fun onServiceAdded(status: Int, service: BluetoothGattService) {
            val result = pendingStart ?: return
            if (status != BluetoothGatt.GATT_SUCCESS) {
                pendingStart = null
                closeGattServer()
                result.error("GATT_SERVICE_FAILED", "Heart Rate service setup failed: $status", null)
                return
            }
            val adapter = (getSystemService(BLUETOOTH_SERVICE) as BluetoothManager).adapter
            val advertiser = adapter?.bluetoothLeAdvertiser
            if (advertiser == null) {
                pendingStart = null
                closeGattServer()
                result.error("ADVERTISING_UNAVAILABLE", "BLE advertiser became unavailable", null)
                return
            }
            val callback = object : AdvertiseCallback() {
                override fun onStartSuccess(settingsInEffect: AdvertiseSettings) {
                    advertiseCallback = this
                    pendingStart = null
                    result.success(null)
                }

                override fun onStartFailure(errorCode: Int) {
                    pendingStart = null
                    closeGattServer()
                    result.error("ADVERTISING_FAILED", "BLE advertising failed: $errorCode", null)
                }
            }
            advertiseCallback = callback
            advertiser.startAdvertising(
                AdvertiseSettings.Builder()
                    .setAdvertiseMode(AdvertiseSettings.ADVERTISE_MODE_LOW_LATENCY)
                    .setTxPowerLevel(AdvertiseSettings.ADVERTISE_TX_POWER_MEDIUM)
                    .setConnectable(true)
                    .build(),
                AdvertiseData.Builder()
                    .addServiceUuid(ParcelUuid(HEART_RATE_SERVICE))
                    .setIncludeDeviceName(false)
                    .build(),
                callback
            )
        }

        override fun onConnectionStateChange(device: BluetoothDevice, status: Int, newState: Int) {
            if (newState == BluetoothGatt.STATE_DISCONNECTED) subscribedDevices.remove(device)
        }

        override fun onDescriptorWriteRequest(
            device: BluetoothDevice,
            requestId: Int,
            descriptor: BluetoothGattDescriptor,
            preparedWrite: Boolean,
            responseNeeded: Boolean,
            offset: Int,
            value: ByteArray
        ) {
            if (descriptor.uuid != CLIENT_CONFIGURATION || offset != 0) {
                if (responseNeeded) {
                    gattServer?.sendResponse(device, requestId, BluetoothGatt.GATT_INVALID_OFFSET, offset, null)
                }
                return
            }
            descriptor.value = value
            if (value.contentEquals(BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE)) {
                subscribedDevices.add(device)
            } else {
                subscribedDevices.remove(device)
            }
            if (responseNeeded) {
                gattServer?.sendResponse(device, requestId, BluetoothGatt.GATT_SUCCESS, 0, null)
            }
            if (device in subscribedDevices) publish(lastMeasurement)
        }

        override fun onCharacteristicReadRequest(
            device: BluetoothDevice,
            requestId: Int,
            offset: Int,
            characteristic: BluetoothGattCharacteristic
        ) {
            if (characteristic.uuid != HEART_RATE_MEASUREMENT || offset > lastMeasurement.size) {
                gattServer?.sendResponse(device, requestId, BluetoothGatt.GATT_INVALID_OFFSET, offset, null)
                return
            }
            gattServer?.sendResponse(
                device,
                requestId,
                BluetoothGatt.GATT_SUCCESS,
                offset,
                lastMeasurement.copyOfRange(offset, lastMeasurement.size)
            )
        }
    }

    private fun publish(value: ByteArray) {
        lastMeasurement = value
        val server = gattServer ?: return
        val characteristic = measurementCharacteristic ?: return
        characteristic.value = value
        subscribedDevices.toList().forEach { device ->
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                server.notifyCharacteristicChanged(device, characteristic, false, value)
            } else {
                @Suppress("DEPRECATION")
                server.notifyCharacteristicChanged(device, characteristic, false)
            }
        }
    }

    private fun stopBroadcaster() {
        val adapter = (getSystemService(BLUETOOTH_SERVICE) as BluetoothManager).adapter
        advertiseCallback?.let { adapter?.bluetoothLeAdvertiser?.stopAdvertising(it) }
        advertiseCallback = null
        pendingStart?.error("STOPPED", "BLE broadcaster stopped", null)
        pendingStart = null
        closeGattServer()
    }

    private fun closeGattServer() {
        gattServer?.clearServices()
        gattServer?.close()
        gattServer = null
        measurementCharacteristic = null
        subscribedDevices.clear()
    }

    override fun onDestroy() {
        stopBroadcaster()
        super.onDestroy()
    }
}
