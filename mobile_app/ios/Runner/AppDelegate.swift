import Flutter
import CoreBluetooth
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    guard let registrar = engineBridge.pluginRegistry.registrar(
      forPlugin: "HrBroadcasterPlugin"
    ) else {
      NSLog("Could not register the heart-rate broadcaster plugin")
      return
    }
    HrBroadcasterPlugin.register(
      with: registrar
    )
  }
}

private final class HrBroadcasterPlugin: NSObject, FlutterPlugin, CBPeripheralManagerDelegate {
  private static let serviceId = CBUUID(string: "180D")
  private static let measurementId = CBUUID(string: "2A37")
  private let channelName = "whoop_companion/hr_broadcaster"
  private var peripheral: CBPeripheralManager?
  private var measurement: CBMutableCharacteristic?
  private var pendingStart: FlutterResult?
  private var subscribers = Set<UUID>()
  private var latestValue = Data([0x10, 0])
  private var queuedValue: Data?

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "whoop_companion/hr_broadcaster",
      binaryMessenger: registrar.messenger()
    )
    let instance = HrBroadcasterPlugin()
    registrar.addMethodCallDelegate(instance, channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "start":
      start(result)
    case "stop":
      stop()
      result(nil)
    case "publish":
      guard
        let arguments = call.arguments as? [String: Any],
        let typedData = arguments["measurement"] as? FlutterStandardTypedData,
        typedData.data.count >= 2
      else {
        result(FlutterError(
          code: "INVALID_MEASUREMENT",
          message: "Invalid Heart Rate Measurement",
          details: nil
        ))
        return
      }
      publish(typedData.data)
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func start(_ result: @escaping FlutterResult) {
    if peripheral?.state == .poweredOn, measurement != nil {
      result(nil)
      return
    }
    if pendingStart != nil {
      result(FlutterError(
        code: "START_IN_PROGRESS",
        message: "BLE broadcaster is already starting",
        details: nil
      ))
      return
    }
    pendingStart = result
    if peripheral == nil {
      peripheral = CBPeripheralManager(delegate: self, queue: nil)
    } else if peripheral?.state == .poweredOn {
      addHeartRateService()
    } else if peripheral?.state == .poweredOff || peripheral?.state == .unauthorized {
      failStart("Bluetooth is disabled or not authorized")
    }
  }

  private func addHeartRateService() {
    guard let peripheral else { return }
    peripheral.removeAllServices()
    let characteristic = CBMutableCharacteristic(
      type: Self.measurementId,
      properties: [.read, .notify],
      value: nil,
      permissions: [.readable]
    )
    let service = CBMutableService(type: Self.serviceId, primary: true)
    service.characteristics = [characteristic]
    measurement = characteristic
    peripheral.add(service)
  }

  private func stop() {
    peripheral?.stopAdvertising()
    peripheral?.removeAllServices()
    measurement = nil
    subscribers.removeAll()
    queuedValue = nil
    if let pendingStart {
      pendingStart(FlutterError(
        code: "STOPPED",
        message: "BLE broadcaster stopped",
        details: nil
      ))
      self.pendingStart = nil
    }
  }

  private func publish(_ value: Data) {
    latestValue = value
    guard
      let peripheral,
      let measurement,
      peripheral.state == .poweredOn,
      !subscribers.isEmpty
    else { return }
    if !peripheral.updateValue(value, for: measurement, onSubscribedCentrals: nil) {
      queuedValue = value
    }
  }

  private func failStart(_ message: String) {
    guard let result = pendingStart else { return }
    pendingStart = nil
    result(FlutterError(code: "BLE_UNAVAILABLE", message: message, details: nil))
  }

  func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
    guard pendingStart != nil else { return }
    if peripheral.state == .poweredOn {
      addHeartRateService()
    } else if peripheral.state == .poweredOff || peripheral.state == .unauthorized ||
                peripheral.state == .unsupported {
      failStart("Bluetooth peripheral mode is unavailable: \(peripheral.state.rawValue)")
    }
  }

  func peripheralManager(
    _ peripheral: CBPeripheralManager,
    didAdd service: CBService,
    error: Error?
  ) {
    if let error {
      failStart("Could not add Heart Rate service: \(error.localizedDescription)")
      return
    }
    guard service.uuid == Self.serviceId else { return }
    peripheral.startAdvertising([
      CBAdvertisementDataServiceUUIDsKey: [Self.serviceId]
    ])
  }

  func peripheralManagerDidStartAdvertising(
    _ peripheral: CBPeripheralManager,
    error: Error?
  ) {
    if let error {
      failStart("BLE advertising failed: \(error.localizedDescription)")
      return
    }
    guard let result = pendingStart else { return }
    pendingStart = nil
    result(nil)
  }

  func peripheralManager(
    _ peripheral: CBPeripheralManager,
    central: CBCentral,
    didSubscribeTo characteristic: CBCharacteristic
  ) {
    subscribers.insert(central.identifier)
    publish(latestValue)
  }

  func peripheralManager(
    _ peripheral: CBPeripheralManager,
    central: CBCentral,
    didUnsubscribeFrom characteristic: CBCharacteristic
  ) {
    subscribers.remove(central.identifier)
  }

  func peripheralManager(
    _ peripheral: CBPeripheralManager,
    didReceiveRead request: CBATTRequest
  ) {
    guard request.characteristic.uuid == Self.measurementId else {
      peripheral.respond(to: request, withResult: .requestNotSupported)
      return
    }
    guard request.offset <= latestValue.count else {
      peripheral.respond(to: request, withResult: .invalidOffset)
      return
    }
    request.value = latestValue.subdata(in: request.offset..<latestValue.count)
    peripheral.respond(to: request, withResult: .success)
  }

  func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) {
    guard
      let queuedValue,
      let measurement,
      peripheral.updateValue(queuedValue, for: measurement, onSubscribedCentrals: nil)
    else { return }
    self.queuedValue = nil
  }
}
