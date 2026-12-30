"""Endian-explicit helpers for unpacking captured binary fields."""

import struct
from typing import Any


def unpack_from(
    format_string: str,
    data: bytes | bytearray | memoryview,
    offset: int = 0,
    *,
    byte_order: str = "little",
) -> tuple[Any, ...]:
    """Unpack fields at offset using an explicit little- or big-endian format."""
    if byte_order not in ("little", "big"):
        raise ValueError("byte_order must be 'little' or 'big'")
    if offset < 0:
        raise ValueError("offset must be non-negative")
    if not format_string or format_string[0] in "@=<>!":
        raise ValueError("format_string must not include a struct byte-order prefix")

    prefix = "<" if byte_order == "little" else ">"
    parser = struct.Struct(prefix + format_string)
    if offset + parser.size > len(data):
        raise ValueError("not enough bytes to unpack the requested fields")
    return parser.unpack_from(data, offset)
