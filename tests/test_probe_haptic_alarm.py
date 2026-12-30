import pytest

from scripts.probe_haptic_alarm import (
    ALARM_OPCODE_CANDIDATES,
    HAPTIC_OPCODE_CANDIDATES,
    parse_opcode,
    unix_timestamp_payload,
)


def test_opcode_parser_accepts_hex_notation_and_checks_byte_range() -> None:
    assert parse_opcode("0x4f") == 0x4F
    assert parse_opcode("4F") == 0x4F
    with pytest.raises(ValueError):
        parse_opcode("100")


def test_timestamp_payload_is_unsigned_little_endian_seconds() -> None:
    assert unix_timestamp_payload(0x12345678) == bytes.fromhex("78563412")
    with pytest.raises(ValueError):
        unix_timestamp_payload(-1)
    with pytest.raises(ValueError):
        unix_timestamp_payload(0x1_0000_0000)


def test_candidate_lists_match_the_requested_non_destructive_probes() -> None:
    assert HAPTIC_OPCODE_CANDIDATES == (0x4F, 0x13, 0x42, 0x52)
    assert ALARM_OPCODE_CANDIDATES == (0x42, 0x43, 0x14, 0x15)
