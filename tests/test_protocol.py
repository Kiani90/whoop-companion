import pytest

from protocol.binary import unpack_from
from protocol.checksums import (
    crc8,
    crc16_modbus,
    crc32,
    validate_crc8,
    validate_crc16_modbus,
    validate_crc32,
)
from protocol.framing import FrameError, extract_length_prefixed_frames


CHECKSUM_VECTOR = b"123456789"


def test_crc_known_vectors_and_validation() -> None:
    assert crc8(CHECKSUM_VECTOR) == 0xF4
    assert crc16_modbus(CHECKSUM_VECTOR) == 0x4B37
    assert crc32(CHECKSUM_VECTOR) == 0xCBF43926
    assert validate_crc8(CHECKSUM_VECTOR, 0xF4)
    assert validate_crc16_modbus(CHECKSUM_VECTOR, 0x4B37)
    assert validate_crc32(CHECKSUM_VECTOR, 0xCBF43926)
    assert not validate_crc8(CHECKSUM_VECTOR, 0)
    assert not validate_crc16_modbus(CHECKSUM_VECTOR, 0)
    assert not validate_crc32(CHECKSUM_VECTOR, 0)


@pytest.mark.parametrize(
    ("wire_data", "kwargs", "expected_frames", "expected_remainder"),
    [
        (
            b"\x00\x03abc\x00",
            {"length_size": 2, "byte_order": "big"},
            [b"\x00\x03abc"],
            b"\x00",
        ),
        (b"\x03ab", {"length_size": 1}, [], b"\x03ab"),
        (b"\x01x\x02yz", {"length_size": 1}, [b"\x01x", b"\x02yz"], b""),
        (
            b"\x00\x03abc",
            {"length_size": 2, "byte_order": "big"},
            [b"\x00\x03abc"],
            b"",
        ),
        (
            b"\x04abc",
            {"length_size": 1, "length_includes_header": True},
            [b"\x04abc"],
            b"",
        ),
    ],
)
def test_frame_boundaries(
    wire_data: bytes,
    kwargs: dict,
    expected_frames: list[bytes],
    expected_remainder: bytes,
) -> None:
    frames, remainder = extract_length_prefixed_frames(wire_data, **kwargs)
    assert frames == expected_frames
    assert remainder == expected_remainder


def test_frame_parser_retains_partial_prefix() -> None:
    assert extract_length_prefixed_frames(b"\x01") == ([], b"\x01")


@pytest.mark.parametrize(
    ("data", "kwargs"),
    [
        (b"\x01\x00", {"length_size": 1, "length_includes_header": True}),
        (b"\x04data", {"length_size": 1, "max_frame_size": 4}),
    ],
)
def test_invalid_frame_lengths_raise(data: bytes, kwargs: dict) -> None:
    with pytest.raises(FrameError):
        extract_length_prefixed_frames(data, **kwargs)


def test_unpack_from_uses_explicit_endianness_and_checks_bounds() -> None:
    assert unpack_from("H", b"\x34\x12", byte_order="little") == (0x1234,)
    assert unpack_from("H", b"\x12\x34", byte_order="big") == (0x1234,)
    with pytest.raises(ValueError, match="not enough bytes"):
        unpack_from("I", b"\x01\x02")
