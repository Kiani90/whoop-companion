import json
from pathlib import Path

import pytest

from protocol.fd4b import (
    COMMAND_PACKET_TYPE,
    FD4BFrameError,
    FD4BReassembler,
    GET_HELLO_HARVARD,
    HISTORICAL_DATA_RESULT,
    SEND_HISTORICAL_DATA,
    TOGGLE_REALTIME_HR,
    build_fd4b_command,
    parse_fd4b_frame,
)


def test_official_format_vector_has_valid_crc16_and_crc32() -> None:
    frame = parse_fd4b_frame(
        bytes.fromhex("aa0108000001e67123019101363e5c8d")
    )
    assert frame.packet_type == COMMAND_PACKET_TYPE
    assert frame.sequence == 1
    assert frame.opcode == 0x91
    assert frame.payload == b"\x01"
    assert frame.crc16_ok
    assert frame.crc32_ok


@pytest.mark.parametrize(
    ("opcode", "payload"),
    [
        (GET_HELLO_HARVARD, b"\x00"),
        (TOGGLE_REALTIME_HR, b"\x01"),
        (SEND_HISTORICAL_DATA, b"\x00"),
        (HISTORICAL_DATA_RESULT, b"\x01" + bytes(range(8))),
    ],
)
def test_builder_creates_valid_padded_command(opcode: int, payload: bytes) -> None:
    frame = parse_fd4b_frame(build_fd4b_command(opcode, payload))
    assert frame.packet_type == COMMAND_PACKET_TYPE
    assert frame.opcode == opcode
    assert frame.payload.startswith(payload)
    assert len(frame.raw[8:-4]) % 4 == 0
    assert frame.crc16_ok
    assert frame.crc32_ok


def test_parser_reports_crc16_and_crc32_failures_separately() -> None:
    original = build_fd4b_command(GET_HELLO_HARVARD, b"\x00")

    bad_header_crc = bytearray(original)
    bad_header_crc[6] ^= 0x01
    parsed_header = parse_fd4b_frame(bad_header_crc)
    assert not parsed_header.crc16_ok
    assert parsed_header.crc32_ok

    bad_payload_crc = bytearray(original)
    bad_payload_crc[8] ^= 0x01
    parsed_payload = parse_fd4b_frame(bad_payload_crc)
    assert parsed_payload.crc16_ok
    assert not parsed_payload.crc32_ok


def test_reassembler_handles_fragments_and_concatenated_frames() -> None:
    first = build_fd4b_command(GET_HELLO_HARVARD, b"\x00")
    second = build_fd4b_command(SEND_HISTORICAL_DATA, b"\x00")
    reassembler = FD4BReassembler()

    assert reassembler.feed(first[:5]) == []
    assert reassembler.has_pending_data
    assert reassembler.feed(first[5:] + second) == [first, second]
    assert not reassembler.has_pending_data


def test_reassembler_checks_header_crc_before_trusting_declared_length() -> None:
    valid = build_fd4b_command(GET_HELLO_HARVARD, b"\x00")
    invalid_header = bytearray(valid)
    invalid_header[2:4] = (4096).to_bytes(2, "little")
    reassembler = FD4BReassembler()

    assert reassembler.feed(bytes(invalid_header) + valid) == [valid]


def test_synthetic_fd4b0007_diagnostic_is_not_a_checksummed_frame() -> None:
    capture_path = Path(__file__).parent / "fixtures" / "raw_capture_synthetic.jsonl"
    records = [
        json.loads(line)
        for line in capture_path.read_text(encoding="utf-8").splitlines()
        if line.strip()
    ]
    diagnostic = next(
        record
        for record in records
        if record["characteristic_uuid"]
        == "fd4b0007-cce1-4033-93ce-002d5875f58a"
    )
    raw = bytes.fromhex(diagnostic["data_hex"])
    assert len(raw) == 101
    assert raw[0] != 0xAA
    with pytest.raises(FD4BFrameError, match="start-of-frame"):
        parse_fd4b_frame(raw)
