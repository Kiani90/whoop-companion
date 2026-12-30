import asyncio
import json
from pathlib import Path
from types import SimpleNamespace

import pytest

from protocol.fd4b import (
    GET_HELLO_HARVARD,
    SEND_HISTORICAL_DATA,
    TOGGLE_REALTIME_HR,
    build_fd4b_command,
    parse_fd4b_frame,
)
from scripts import ble_sniffer


class FakeBleakClient:
    def __init__(self) -> None:
        self.failed_characteristic = SimpleNamespace(
            uuid="fd4b0003-cce1-4033-93ce-002d5875f58a",
            properties=["notify"],
            descriptors=[],
        )
        self.notify_characteristic = SimpleNamespace(
            uuid="fd4b0005-cce1-4033-93ce-002d5875f58a",
            properties=["notify"],
            descriptors=[],
        )
        self.write_characteristic = SimpleNamespace(
            uuid=ble_sniffer.WHOOP_5_COMMAND_WRITE_UUID,
            properties=["write"],
            descriptors=[],
        )
        self.services = [
            SimpleNamespace(
                uuid="fd4b0001-cce1-4033-93ce-002d5875f58a",
                characteristics=[
                    self.failed_characteristic,
                    self.notify_characteristic,
                    self.write_characteristic,
                ],
            )
        ]
        self.callbacks = {}
        self.start_attempts = []
        self.pair_called = False
        self.write_calls = []
        self.write_finished = asyncio.Event()

    async def __aenter__(self):
        return self

    async def __aexit__(self, *_args) -> None:
        return None

    async def pair(self) -> bool:
        self.pair_called = True
        return True

    async def start_notify(self, characteristic, callback) -> None:
        self.start_attempts.append(characteristic.uuid)
        if characteristic is self.failed_characteristic:
            raise RuntimeError("BleakError: Access Denied")
        self.callbacks[characteristic.uuid] = callback

    async def write_gatt_char(self, characteristic, data, *, response) -> None:
        self.write_calls.append((characteristic, data, response))
        if len(self.write_calls) == 2:
            self.write_finished.set()

    async def stop_notify(self, _characteristic) -> None:
        return None


def test_capture_continues_after_access_denied_and_logs_raw_notification(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    async def run_capture() -> None:
        fake_client = FakeBleakClient()
        monkeypatch.setattr(ble_sniffer, "BleakClient", lambda _device: fake_client)
        output_path = tmp_path / "raw_capture.jsonl"
        history_output_path = tmp_path / "history_capture.jsonl"

        capture_task = asyncio.create_task(
            ble_sniffer.capture(
                "test-device",
                output_path,
                scan_timeout=0.1,
                history_output_path=history_output_path,
            )
        )
        await asyncio.wait_for(fake_client.write_finished.wait(), timeout=1)
        fake_client.callbacks[fake_client.notify_characteristic.uuid](
            1, bytearray(build_fd4b_command(TOGGLE_REALTIME_HR, b"\x01"))
        )

        capture_task.cancel()
        with pytest.raises(asyncio.CancelledError):
            await capture_task

        assert fake_client.pair_called
        assert fake_client.start_attempts == [
            fake_client.failed_characteristic.uuid,
            fake_client.notify_characteristic.uuid,
        ]
        sent_frames = [parse_fd4b_frame(call[1]) for call in fake_client.write_calls]
        assert [frame.opcode for frame in sent_frames] == [
            GET_HELLO_HARVARD,
            SEND_HISTORICAL_DATA,
        ]
        assert all(frame.checksums_ok for frame in sent_frames)
        assert all(call[0] is fake_client.write_characteristic for call in fake_client.write_calls)
        assert all(call[2] is True for call in fake_client.write_calls)
        record = json.loads(output_path.read_text(encoding="utf-8").strip())
        assert record["characteristic_uuid"] == fake_client.notify_characteristic.uuid
        history_record = json.loads(
            history_output_path.read_text(encoding="utf-8").strip()
        )
        assert history_record["characteristic_uuid"] == fake_client.notify_characteristic.uuid
        assert history_record["frame_status"] == "frame"
        assert history_record["frames"][0]["crc16_ok"]
        assert history_record["frames"][0]["crc32_ok"]

    asyncio.run(run_capture())
    assert (
        f"{FakeBleakClient().notify_characteristic.uuid} "
        in capsys.readouterr().out
    )
