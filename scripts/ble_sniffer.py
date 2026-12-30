"""Capture raw BLE notifications from a WHOOP strap without decoding payloads."""

import argparse
import asyncio
import json
import logging
from datetime import datetime, timezone
from pathlib import Path

from bleak import BleakClient, BleakScanner

from protocol.fd4b import (
    FD4BFrameError,
    FD4BReassembler,
    GET_HELLO_HARVARD,
    SEND_HISTORICAL_DATA,
    build_fd4b_command,
    parse_fd4b_frame,
)

WHOOP_SERVICE_UUIDS = {
    "61080001-8d6d-82b8-614a-1c8cb0f8dcc6",
    "fd4b0001-cce1-4033-93ce-002d5875f58a",
}
WHOOP_5_COMMAND_WRITE_UUID = "fd4b0002-cce1-4033-93ce-002d5875f58a"
WHOOP_5_HISTORY_CHARACTERISTIC_UUIDS = {
    "fd4b0003-cce1-4033-93ce-002d5875f58a",
    "fd4b0004-cce1-4033-93ce-002d5875f58a",
    "fd4b0005-cce1-4033-93ce-002d5875f58a",
    "fd4b0007-cce1-4033-93ce-002d5875f58a",
}
DEFAULT_CAPTURE_PATH = (
    Path(__file__).resolve().parents[1] / "captures" / "raw_capture.jsonl"
)
DEFAULT_HISTORY_CAPTURE_PATH = (
    Path(__file__).resolve().parents[1] / "captures" / "history_capture.jsonl"
)
LOGGER = logging.getLogger("whoop_ble_sniffer")


def append_jsonl(path: Path, record: dict) -> None:
    with path.open("a", encoding="utf-8", newline="\n") as capture_file:
        capture_file.write(json.dumps(record, separators=(",", ":")) + "\n")


async def choose_device(address: str | None, scan_timeout: float):
    if address:
        return address

    devices = await BleakScanner.discover(timeout=scan_timeout)
    if not devices:
        raise RuntimeError("No BLE devices found")

    for index, device in enumerate(devices):
        LOGGER.info("%d: %s (%s)", index, device.name or "Unknown", device.address)
    selection = int(input("Select device number: "))
    if not 0 <= selection < len(devices):
        raise ValueError("Selected device number is out of range")
    return devices[selection]


async def capture(
    address: str | None,
    output_path: Path,
    scan_timeout: float,
    history_output_path: Path = DEFAULT_HISTORY_CAPTURE_PATH,
) -> None:
    device = await choose_device(address, scan_timeout)
    output_path.parent.mkdir(parents=True, exist_ok=True)
    history_output_path.parent.mkdir(parents=True, exist_ok=True)

    async with BleakClient(device) as client:
        LOGGER.info("Connected to %s", getattr(device, "address", device))
        try:
            paired = await client.pair()
            if not paired:
                LOGGER.warning("BLE pairing was not established")
        except Exception as exc:
            LOGGER.warning("BLE pairing failed; continuing with the connection: %s", exc)

        services = client.services
        matching_service_found = False
        notification_characteristics = []
        command_write_characteristic = None
        history_reassemblers: dict[str, FD4BReassembler] = {}

        for service in services:
            LOGGER.info("GATT service UUID: %s", service.uuid)
            if service.uuid.lower() in WHOOP_SERVICE_UUIDS:
                matching_service_found = True
            for characteristic in service.characteristics:
                LOGGER.info(
                    "GATT characteristic UUID: %s (properties: %s)",
                    characteristic.uuid,
                    ", ".join(characteristic.properties),
                )
                for descriptor in characteristic.descriptors:
                    LOGGER.info("GATT descriptor UUID: %s", descriptor.uuid)
                if (
                    characteristic.uuid.lower() == WHOOP_5_COMMAND_WRITE_UUID
                    and (
                        "write" in characteristic.properties
                        or "write-without-response" in characteristic.properties
                    )
                ):
                    command_write_characteristic = characteristic
                if characteristic.uuid.lower() in WHOOP_5_HISTORY_CHARACTERISTIC_UUIDS:
                    history_reassemblers[characteristic.uuid.lower()] = FD4BReassembler()
                if "notify" in characteristic.properties or "indicate" in characteristic.properties:
                    notification_characteristics.append((service.uuid, characteristic))

        if not matching_service_found:
            LOGGER.warning("Neither known WHOOP service UUID was discovered")

        if not notification_characteristics:
            raise RuntimeError("Connected device exposes no notify/indicate characteristics")

        def make_handler(service_uuid: str, characteristic_uuid: str):
            def on_notification(_sender, payload: bytearray) -> None:
                record = {
                    "timestamp_utc": datetime.now(timezone.utc).isoformat(),
                    "service_uuid": service_uuid,
                    "characteristic_uuid": characteristic_uuid,
                    "data_hex": bytes(payload).hex(),
                }
                print(f"{characteristic_uuid} {record['data_hex']}", flush=True)
                append_jsonl(output_path, record)

                normalized_uuid = characteristic_uuid.lower()
                if normalized_uuid in history_reassemblers:
                    frames = history_reassemblers[normalized_uuid].feed(payload)
                    checked_frames = []
                    for raw_frame in frames:
                        try:
                            parsed = parse_fd4b_frame(raw_frame)
                        except FD4BFrameError as exc:
                            checked_frames.append(
                                {
                                    "frame_hex": raw_frame.hex(),
                                    "parse_error": str(exc),
                                    "crc16_ok": False,
                                    "crc32_ok": False,
                                }
                            )
                            LOGGER.warning(
                                "Malformed FD4B frame from %s: %s",
                                characteristic_uuid,
                                exc,
                            )
                            continue
                        checked_frames.append(
                            {
                                "frame_hex": raw_frame.hex(),
                                "packet_type": parsed.packet_type,
                                "sequence": parsed.sequence,
                                "opcode": parsed.opcode,
                                "crc16_ok": parsed.crc16_ok,
                                "crc32_ok": parsed.crc32_ok,
                            }
                        )
                        if not parsed.checksums_ok:
                            LOGGER.warning(
                                "FD4B checksum failure from %s: CRC16=%s CRC32=%s",
                                characteristic_uuid,
                                parsed.crc16_ok,
                                parsed.crc32_ok,
                            )

                    stream = history_reassemblers[normalized_uuid]
                    history_record = {
                        "timestamp_utc": record["timestamp_utc"],
                        "service_uuid": service_uuid,
                        "characteristic_uuid": characteristic_uuid,
                        "kind": "notification",
                        "data_hex": record["data_hex"],
                        "frame_status": (
                            "frame"
                            if checked_frames
                            else "incomplete"
                            if stream.has_pending_data
                            else "unframed"
                        ),
                        "frames": checked_frames,
                    }
                    append_jsonl(history_output_path, history_record)

            return on_notification

        subscribed = []
        for service_uuid, characteristic in notification_characteristics:
            try:
                await client.start_notify(
                    characteristic,
                    make_handler(service_uuid, characteristic.uuid),
                )
            except Exception as exc:
                LOGGER.warning(
                    "Could not subscribe to %s; continuing with other characteristics: %s",
                    characteristic.uuid,
                    exc,
                )
                continue
            subscribed.append(characteristic)
            LOGGER.info("Subscribed to %s", characteristic.uuid)

        if command_write_characteristic is not None:
            for opcode, name in (
                (GET_HELLO_HARVARD, "GET_HELLO_HARVARD"),
                (SEND_HISTORICAL_DATA, "SEND_HISTORICAL_DATA"),
            ):
                try:
                    await client.write_gatt_char(
                        command_write_characteristic,
                        build_fd4b_command(opcode, b"\x00"),
                        response="write" in command_write_characteristic.properties,
                    )
                    LOGGER.info("Sent framed %s command", name)
                except Exception as exc:
                    LOGGER.warning("Could not send %s: %s", name, exc)
        else:
            LOGGER.warning("WHOOP 5.0 command-write characteristic fd4b0002 not found")

        LOGGER.info("Appending raw notifications to %s", output_path)
        LOGGER.info("Appending FD4B notifications and checksum results to %s", history_output_path)
        try:
            await asyncio.Event().wait()
        finally:
            for characteristic in subscribed:
                await client.stop_notify(characteristic)


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--address", help="BLE address; omit to scan and select")
    parser.add_argument(
        "--output",
        type=Path,
        default=DEFAULT_CAPTURE_PATH,
        help=f"JSONL output path (default: {DEFAULT_CAPTURE_PATH})",
    )
    parser.add_argument(
        "--history-output",
        type=Path,
        default=DEFAULT_HISTORY_CAPTURE_PATH,
        help=f"FD4B history output path (default: {DEFAULT_HISTORY_CAPTURE_PATH})",
    )
    parser.add_argument("--scan-timeout", type=float, default=8.0)
    return parser.parse_args()


def main() -> None:
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
    args = parse_args()
    asyncio.run(
        capture(
            args.address,
            args.output,
            args.scan_timeout,
            args.history_output,
        )
    )


if __name__ == "__main__":
    main()
