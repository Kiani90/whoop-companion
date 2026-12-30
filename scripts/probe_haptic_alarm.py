"""Interactively probe selected FD4B clock/alarm command candidates.

Run from the repository root with ``python -m scripts.probe_haptic_alarm``.
Unverified opcodes are never sent automatically. Each candidate command
requires an explicit confirmation; use only with a strap you are authorized
to test.
"""

import argparse
import asyncio
import json
import logging
import time
from datetime import datetime, timezone
from pathlib import Path

from bleak import BleakClient, BleakScanner

from protocol.fd4b import (
    FD4BFrameError,
    FD4BReassembler,
    GET_HELLO_HARVARD,
    HISTORICAL_DATA_RESULT,
    build_fd4b_command,
    parse_fd4b_frame,
)

LOGGER = logging.getLogger("fd4b_haptic_alarm_probe")
COMMAND_WRITE_UUID = "fd4b0002-cce1-4033-93ce-002d5875f58a"
COMMAND_RESPONSE_UUID = "fd4b0003-cce1-4033-93ce-002d5875f58a"
SUBSCRIBE_UUIDS = (
    COMMAND_RESPONSE_UUID,
    "fd4b0004-cce1-4033-93ce-002d5875f58a",
    "fd4b0005-cce1-4033-93ce-002d5875f58a",
    "fd4b0007-cce1-4033-93ce-002d5875f58a",
)
HAPTIC_OPCODE_CANDIDATES = (0x4F, 0x13, 0x42, 0x52)
ALARM_OPCODE_CANDIDATES = (0x42, 0x43, 0x14, 0x15)
DEFAULT_LOG_PATH = (
    Path(__file__).resolve().parents[1]
    / "captures"
    / "haptic_alarm_probe.jsonl"
)
TRIM_ACK_OPCODE = HISTORICAL_DATA_RESULT


def parse_opcode(value: str) -> int:
    """Parse an opcode written as 0xNN or bare hexadecimal NN."""
    normalized = value.strip()
    try:
        opcode = int(normalized, 16)
    except ValueError:
        raise ValueError("opcode must be written in hexadecimal") from None
    if not 0 <= opcode <= 0xFF:
        raise ValueError("opcode must be between 0x00 and 0xFF")
    return opcode


def unix_timestamp_payload(timestamp: int) -> bytes:
    if not 0 <= timestamp <= 0xFFFFFFFF:
        raise ValueError("Unix timestamp must fit in an unsigned 32-bit value")
    return timestamp.to_bytes(4, byteorder="little", signed=False)


class ProbeLog:
    def __init__(self, path: Path) -> None:
        self.path = path
        self.path.parent.mkdir(parents=True, exist_ok=True)

    def write(self, event: str, **fields: object) -> None:
        row = {
            "timestamp_utc": datetime.now(timezone.utc).isoformat(),
            "event": event,
            **fields,
        }
        with self.path.open("a", encoding="utf-8", newline="\n") as output:
            output.write(json.dumps(row, separators=(",", ":")) + "\n")
        print(json.dumps(row, separators=(",", ":")), flush=True)


async def choose_device(address: str | None, scan_timeout: float):
    if address:
        return address
    devices = await BleakScanner.discover(timeout=scan_timeout)
    if not devices:
        raise RuntimeError("No BLE devices found")
    for index, device in enumerate(devices):
        print(f"{index}: {device.name or 'Unknown'} ({device.address})")
    try:
        selection = int(await asyncio.to_thread(input, "Select device number: "))
    except ValueError as exc:
        raise ValueError("Device selection must be a number") from exc
    if not 0 <= selection < len(devices):
        raise ValueError("Selected device number is out of range")
    return devices[selection]


async def prompt(message: str) -> str:
    return await asyncio.to_thread(input, message)


async def send_command(
    client: BleakClient,
    characteristic,
    log: ProbeLog,
    opcode: int,
    payload: bytes,
    description: str,
) -> None:
    if opcode == TRIM_ACK_OPCODE:
        raise ValueError("The history-result opcode can acknowledge/trim memory")
    frame = build_fd4b_command(opcode, payload)
    fields = {
        "opcode": f"0x{opcode:02X}",
        "description": description,
        "payload_hex": payload.hex(),
        "frame_hex": frame.hex(),
    }
    log.write("tx_pending", **fields)
    try:
        await client.write_gatt_char(
            characteristic,
            frame,
            response="write" in characteristic.properties,
        )
    except Exception as exc:
        log.write("tx_failed", **fields, error=str(exc))
        raise
    log.write("tx_sent", **fields)
    await asyncio.sleep(1.5)


async def confirm_and_send(
    client: BleakClient,
    characteristic,
    log: ProbeLog,
    opcode: int,
    payload: bytes,
    description: str,
) -> None:
    confirmation = await prompt(
        f"Transmit {description} opcode 0x{opcode:02X}? "
        f"Type SEND {opcode:02X} to confirm: "
    )
    if confirmation.strip().upper() != f"SEND {opcode:02X}":
        print("Skipped; no frame sent.")
        return
    await send_command(
        client,
        characteristic,
        log,
        opcode,
        payload,
        description,
    )


async def set_clock(
    client: BleakClient,
    characteristic,
    log: ProbeLog,
    opcode: int,
) -> None:
    print(
        "Only enter an independently identified SET_CLOCK opcode. "
        "Undocumented opcodes may have unrelated effects."
    )
    timestamp = int(time.time())
    print(f"Clock value: {timestamp} ({datetime.fromtimestamp(timestamp, timezone.utc).isoformat()})")
    await confirm_and_send(
        client,
        characteristic,
        log,
        opcode,
        unix_timestamp_payload(timestamp),
        "SET_CLOCK",
    )


async def get_clock(
    client: BleakClient,
    characteristic,
    log: ProbeLog,
    opcode: int,
) -> None:
    await confirm_and_send(
        client,
        characteristic,
        log,
        opcode,
        b"",
        "GET_CLOCK",
    )


async def probe_haptic(
    client: BleakClient,
    characteristic,
    log: ProbeLog,
) -> None:
    print("Haptic opcode candidates:")
    for index, opcode in enumerate(HAPTIC_OPCODE_CANDIDATES, 1):
        print(f"  {index}. 0x{opcode:02X}")
    try:
        selected = int(await prompt("Choose candidate (1-4, blank cancels): "))
    except ValueError:
        print("Skipped; no frame sent.")
        return
    if not 1 <= selected <= len(HAPTIC_OPCODE_CANDIDATES):
        print("Skipped; no frame sent.")
        return
    opcode = HAPTIC_OPCODE_CANDIDATES[selected - 1]
    length = (await prompt("Pattern payload length (1 or 4): ")).strip()
    if length == "1":
        payload = b"\x01"
    elif length == "4":
        payload = b"\x01\x00\x00\x00"
    else:
        print("Skipped; select payload length 1 or 4.")
        return
    print("This command may vibrate the strap.")
    await confirm_and_send(
        client,
        characteristic,
        log,
        opcode,
        payload,
        f"RUN_HAPTIC_PATTERN candidate (payload length {len(payload)})",
    )


async def probe_alarm(
    client: BleakClient,
    characteristic,
    log: ProbeLog,
) -> None:
    print("Alarm opcode candidates:")
    for index, opcode in enumerate(ALARM_OPCODE_CANDIDATES, 1):
        print(f"  {index}. 0x{opcode:02X}")
    try:
        selected = int(await prompt("Choose candidate (1-4, blank cancels): "))
    except ValueError:
        print("Skipped; no frame sent.")
        return
    if not 1 <= selected <= len(ALARM_OPCODE_CANDIDATES):
        print("Skipped; no frame sent.")
        return
    try:
        offset = int(await prompt("Alarm time offset in seconds [120]: ") or "120")
    except ValueError:
        print("Skipped; offset must be an integer.")
        return
    if offset < 60:
        print("Skipped; choose at least 60 seconds to avoid an immediate alarm.")
        return
    timestamp = int(time.time()) + offset
    opcode = ALARM_OPCODE_CANDIDATES[selected - 1]
    print(
        f"Candidate alarm time: {timestamp} "
        f"({datetime.fromtimestamp(timestamp, timezone.utc).isoformat()})"
    )
    await confirm_and_send(
        client,
        characteristic,
        log,
        opcode,
        unix_timestamp_payload(timestamp),
        "SET_ALARM_TIME candidate",
    )


async def interactive_menu(
    client: BleakClient,
    characteristic,
    log: ProbeLog,
    set_clock_opcode: int | None,
    get_clock_opcode: int | None,
) -> None:
    while True:
        print(
            "\nFD4B command probe (each command is manual and confirmation-gated):\n"
            "  1. SET_CLOCK (enter opcode if not supplied)\n"
            "  2. GET_CLOCK (enter opcode if not supplied)\n"
            "  3. RUN_HAPTIC_PATTERN candidate\n"
            "  4. SET_ALARM_TIME candidate\n"
            "  5. Listen for 1.5 seconds\n"
            "  0. Disconnect and exit"
        )
        choice = (await prompt("Choice: ")).strip()
        if choice == "0":
            return
        if choice == "1":
            opcode = set_clock_opcode
            if opcode is None:
                try:
                    value = await prompt("SET_CLOCK opcode (hex, blank cancels): ")
                    if not value.strip():
                        continue
                    opcode = parse_opcode(value)
                except ValueError as exc:
                    print(f"Invalid opcode: {exc}")
                    continue
            await set_clock(client, characteristic, log, opcode)
        elif choice == "2":
            opcode = get_clock_opcode
            if opcode is None:
                try:
                    value = await prompt("GET_CLOCK opcode (hex, blank cancels): ")
                    if not value.strip():
                        continue
                    opcode = parse_opcode(value)
                except ValueError as exc:
                    print(f"Invalid opcode: {exc}")
                    continue
            await get_clock(client, characteristic, log, opcode)
        elif choice == "3":
            await probe_haptic(client, characteristic, log)
        elif choice == "4":
            await probe_alarm(client, characteristic, log)
        elif choice == "5":
            await asyncio.sleep(1.5)
        else:
            print("Unknown menu option.")


async def run_probe(args: argparse.Namespace) -> None:
    device = await choose_device(args.address, args.scan_timeout)
    log = ProbeLog(args.log)
    reassembler = FD4BReassembler()
    subscribed = []
    async with BleakClient(device) as client:
        characteristics = {
            characteristic.uuid.lower(): characteristic
            for service in client.services
            for characteristic in service.characteristics
        }
        command = characteristics.get(COMMAND_WRITE_UUID)
        if command is None:
            raise RuntimeError(f"Command characteristic {COMMAND_WRITE_UUID} not found")
        if not {"write", "write-without-response"}.intersection(command.properties):
            raise RuntimeError(f"Characteristic {COMMAND_WRITE_UUID} is not writable")

        def make_handler(uuid: str):
            def on_notification(_sender, data: bytearray) -> None:
                chunk = bytes(data)
                if uuid == COMMAND_RESPONSE_UUID:
                    log.write(
                        "rx_fd4b0003_chunk",
                        characteristic_uuid=uuid,
                        data_hex=chunk.hex(),
                    )
                    for raw_frame in reassembler.feed(chunk):
                        try:
                            frame = parse_fd4b_frame(raw_frame)
                        except FD4BFrameError as exc:
                            log.write(
                                "rx_fd4b0003_malformed",
                                frame_hex=raw_frame.hex(),
                                error=str(exc),
                            )
                            continue
                        log.write(
                            "rx_fd4b0003_response",
                            frame_hex=raw_frame.hex(),
                            packet_type=frame.packet_type,
                            opcode=f"0x{frame.opcode:02X}",
                            payload_hex=frame.payload.hex(),
                            crc16_ok=frame.crc16_ok,
                            crc32_ok=frame.crc32_ok,
                        )
                else:
                    log.write(
                        "rx_notification_summary",
                        characteristic_uuid=uuid,
                        byte_count=len(chunk),
                    )

            return on_notification

        response_subscribed = False
        for uuid in SUBSCRIBE_UUIDS:
            characteristic = characteristics.get(uuid)
            if characteristic is None:
                LOGGER.warning("Characteristic %s was not discovered", uuid)
                continue
            if not {"notify", "indicate"}.intersection(characteristic.properties):
                LOGGER.warning("Characteristic %s does not support notifications", uuid)
                continue
            try:
                await client.start_notify(characteristic, make_handler(uuid))
            except Exception as exc:
                LOGGER.warning("Could not subscribe to %s: %s", uuid, exc)
                continue
            subscribed.append(characteristic)
            LOGGER.info("Subscribed to %s", uuid)
            if uuid == COMMAND_RESPONSE_UUID:
                response_subscribed = True
        if not response_subscribed:
            raise RuntimeError("Could not subscribe to fd4b0003 command responses")

        log.write("connected", subscribed_uuids=[item.uuid.lower() for item in subscribed])
        await send_command(
            client,
            command,
            log,
            GET_HELLO_HARVARD,
            b"\x00",
            "GET_HELLO_HARVARD session handshake",
        )
        await interactive_menu(
            client,
            command,
            log,
            args.set_clock_opcode,
            args.get_clock_opcode,
        )
        for characteristic in subscribed:
            try:
                await client.stop_notify(characteristic)
            except Exception as exc:
                LOGGER.warning("Could not unsubscribe from %s: %s", characteristic.uuid, exc)


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--address", help="BLE address; omit to scan and select")
    parser.add_argument("--scan-timeout", type=float, default=8.0)
    parser.add_argument("--set-clock-opcode", type=parse_opcode)
    parser.add_argument("--get-clock-opcode", type=parse_opcode)
    parser.add_argument(
        "--log",
        type=Path,
        default=DEFAULT_LOG_PATH,
        help=f"Local JSONL command/response log (default: {DEFAULT_LOG_PATH})",
    )
    return parser.parse_args()


def main() -> None:
    logging.basicConfig(
        level=logging.INFO,
        format="%(asctime)s %(levelname)s %(message)s",
    )
    asyncio.run(run_probe(parse_args()))


if __name__ == "__main__":
    main()
