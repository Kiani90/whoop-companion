import json
from collections import Counter
from pathlib import Path

import pytest

from protocol.fd4b import (
    HISTORY_COMPLETE,
    HISTORY_END,
    HISTORY_START,
    PACKET_TYPE_COMMAND_RESPONSE,
    PACKET_TYPE_EVENT,
    PACKET_TYPE_HISTORICAL_DATA,
    PACKET_TYPE_METADATA,
    decode_historical_record,
    decode_history_marker,
    parse_fd4b_frame,
)

CAPTURE_PATH = Path(__file__).parent / "fixtures" / "history_capture_synthetic.jsonl"


def captured_frames():
    rows = [
        json.loads(line)
        for line in CAPTURE_PATH.read_text(encoding="utf-8").splitlines()
        if line.strip()
    ]
    frames = []
    for row in rows:
        for result in row.get("frames", []):
            if "frame_hex" in result:
                frames.append(
                    (row["characteristic_uuid"], parse_fd4b_frame(bytes.fromhex(result["frame_hex"])))
                )
    return frames


def test_synthetic_capture_frames_have_valid_checksums_and_expected_channel_types() -> None:
    frames = captured_frames()
    assert len(frames) >= 59
    assert all(frame.crc16_ok and frame.crc32_ok for _, frame in frames)

    channel_counts = Counter(uuid for uuid, _ in frames)
    assert channel_counts["fd4b0003-cce1-4033-93ce-002d5875f58a"] >= 1
    assert channel_counts["fd4b0004-cce1-4033-93ce-002d5875f58a"] >= 1
    assert channel_counts["fd4b0005-cce1-4033-93ce-002d5875f58a"] >= 57

    response = next(
        frame
        for uuid, frame in frames
        if uuid == "fd4b0003-cce1-4033-93ce-002d5875f58a"
        and frame.packet_type == PACKET_TYPE_COMMAND_RESPONSE
    )
    assert response.opcode == 22
    assert response.payload[0] == 1
    assert response.payload[1] == 1

    event = next(
        frame
        for uuid, frame in frames
        if uuid == "fd4b0004-cce1-4033-93ce-002d5875f58a"
        and frame.packet_type == PACKET_TYPE_EVENT
    )
    assert event.event_id == 29


def test_synthetic_historical_version_18_records_decode_losslessly() -> None:
    records = [
        decode_historical_record(frame)
        for _, frame in captured_frames()
        if frame.packet_type == PACKET_TYPE_HISTORICAL_DATA
    ]
    assert len(records) >= 20
    assert all(record.version == 18 for record in records)

    first_twenty = records[:20]
    assert first_twenty[0].record_index == 100_000
    assert first_twenty[-1].record_index == 100_019
    assert first_twenty[0].timestamp_utc.isoformat() == "2024-01-01T00:00:00+00:00"
    assert first_twenty[-1].timestamp_utc.isoformat() == "2024-01-01T00:00:19+00:00"
    assert first_twenty[0].subsecond_raw == 0
    assert [record.heart_rate_bpm for record in first_twenty] == [
        70, 71, 72, 73, 74, 75, 76, 77, 78, 79,
        80, 81, 82, 83, 84, 85, 86, 87, 88, 89,
    ]
    assert first_twenty[0].rr_intervals_ms == ()
    assert first_twenty[1].rr_intervals_ms == (800, 810)
    assert first_twenty[12].rr_intervals_ms == (820, 830)
    assert first_twenty[0].skin_temperature_raw == 3200
    assert first_twenty[0].skin_temperature_c == pytest.approx(32.0)
    assert first_twenty[13].skin_temperature_c == pytest.approx(32.0)
    assert all(record.spo2_raw == 98 for record in first_twenty)
    assert all(record.spo2_percent == 98 for record in first_twenty)
    assert first_twenty[0].gravity_g_xyz == pytest.approx(
        (0.1, 0.2, 0.9), abs=0.00001
    )
    assert first_twenty[0].dynamic_acceleration_g == pytest.approx(0.05, abs=0.00001)


def test_synthetic_history_markers_decode_without_acknowledging() -> None:
    markers = [
        decode_history_marker(frame)
        for _, frame in captured_frames()
        if frame.packet_type == PACKET_TYPE_METADATA
    ]
    starts = [marker for marker in markers if marker.subtype == HISTORY_START]
    ends = [marker for marker in markers if marker.subtype == HISTORY_END]
    completes = [marker for marker in markers if marker.subtype == HISTORY_COMPLETE]

    assert len(starts) == 1
    assert len(ends) == 5
    assert not completes
    assert [marker.expected_record_count for marker in ends] == [51] * 5
    assert {marker.end_data for marker in ends} == {bytes(range(1, 9))}
