"""Checksum routines used by protocol decoders."""

import binascii


def crc8(data: bytes | bytearray | memoryview, initial: int = 0) -> int:
    """Return CRC-8 polynomial-0x07 checksum (init/xorout 0)."""
    if not 0 <= initial <= 0xFF:
        raise ValueError("initial must fit in one byte")

    checksum = initial
    for value in data:
        checksum ^= value
        for _ in range(8):
            checksum = ((checksum << 1) ^ 0x07) & 0xFF if checksum & 0x80 else (checksum << 1) & 0xFF
    return checksum


def crc16_modbus(data: bytes | bytearray | memoryview, initial: int = 0xFFFF) -> int:
    """Return CRC-16/MODBUS using reflected polynomial 0xA001."""
    if not 0 <= initial <= 0xFFFF:
        raise ValueError("initial must fit in two bytes")

    checksum = initial
    for value in data:
        checksum ^= value
        for _ in range(8):
            checksum = (checksum >> 1) ^ 0xA001 if checksum & 1 else checksum >> 1
    return checksum


def crc32(data: bytes | bytearray | memoryview) -> int:
    """Return the standard reflected CRC-32/ISO-HDLC checksum."""
    return binascii.crc32(data) & 0xFFFFFFFF


def validate_crc8(data: bytes | bytearray | memoryview, expected: int) -> bool:
    """Return whether expected matches the CRC-8 checksum."""
    if not 0 <= expected <= 0xFF:
        raise ValueError("expected must fit in one byte")
    return crc8(data) == expected


def validate_crc16_modbus(data: bytes | bytearray | memoryview, expected: int) -> bool:
    """Return whether expected matches the CRC-16/MODBUS checksum."""
    if not 0 <= expected <= 0xFFFF:
        raise ValueError("expected must fit in two bytes")
    return crc16_modbus(data) == expected


def validate_crc32(data: bytes | bytearray | memoryview, expected: int) -> bool:
    """Return whether expected matches the standard CRC-32 checksum."""
    if not 0 <= expected <= 0xFFFFFFFF:
        raise ValueError("expected must fit in four bytes")
    return crc32(data) == expected
