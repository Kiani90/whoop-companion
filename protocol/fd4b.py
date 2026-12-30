"""WHOOP 5.0/MG FD4B command framing and receive-side validation."""

import math
import struct
from dataclasses import dataclass
from datetime import datetime, timezone
from itertools import count

from .checksums import crc16_modbus, crc32

SOF = 0xAA
FORMAT_VERSION = 0x01
COMMAND_PACKET_TYPE = 0x23

GET_HELLO_HARVARD = 35
TOGGLE_REALTIME_HR = 3
SEND_HISTORICAL_DATA = 22
HISTORICAL_DATA_RESULT = 23

PACKET_TYPE_COMMAND_RESPONSE = 36
PACKET_TYPE_HISTORICAL_DATA = 47
PACKET_TYPE_EVENT = 48
PACKET_TYPE_METADATA = 49

HISTORY_START = 1
HISTORY_END = 2
HISTORY_COMPLETE = 3

HEADER_SIZE = 8
CRC32_SIZE = 4
MAX_DECLARED_LENGTH = 16 * 1024

_command_sequences = count()


class FD4BFrameError(ValueError):
    """Raised when an input does not have a supported FD4B frame structure."""


@dataclass(frozen=True)
class FD4BFrame:
    raw: bytes
    format_version: int
    declared_length: int
    role_a: int
    role_b: int
    packet_type: int
    sequence: int
    opcode: int
    payload: bytes
    crc16_expected: int
    crc16_actual: int
    crc32_expected: int
    crc32_actual: int

    @property
    def crc16_ok(self) -> bool:
        return self.crc16_expected == self.crc16_actual

    @property
    def crc32_ok(self) -> bool:
        return self.crc32_expected == self.crc32_actual

    @property
    def checksums_ok(self) -> bool:
        return self.crc16_ok and self.crc32_ok

    @property
    def inner(self) -> bytes:
        return bytes((self.packet_type, self.sequence, self.opcode)) + self.payload

    @property
    def event_id(self) -> int | None:
        if self.packet_type != PACKET_TYPE_EVENT or len(self.inner) < 4:
            return None
        return int.from_bytes(self.inner[2:4], "little")


@dataclass(frozen=True)
class HistoricalSensorRecord:
    version: int
    record_index: int
    unix_timestamp: int
    timestamp_utc: datetime
    subsecond_raw: int
    validity_flag: int
    heart_rate_bpm: int | None
    rr_intervals_ms: tuple[int, ...]
    dynamic_acceleration_g: float | None
    gravity_g_xyz: tuple[float, float, float] | None
    skin_temperature_raw: int | None
    skin_temperature_c: float | None
    spo2_raw: int | None
    spo2_percent: int | None
    raw_inner: bytes


@dataclass(frozen=True)
class HistoryMarker:
    subtype: int
    name: str
    expected_record_count: int | None
    end_data: bytes | None
    raw_inner: bytes


def decode_historical_record(frame: FD4BFrame) -> HistoricalSensorRecord:
    """Decode a WHOOP 5.0 version-18 historical biometric summary record.

    Subsecond units are retained as a raw field because their scale is not
    established by this capture. RR values are retained verbatim in ms,
    including values outside typical physiological ranges.
    """
    if not frame.checksums_ok:
        raise FD4BFrameError("cannot decode a frame with a failed checksum")
    if frame.packet_type != PACKET_TYPE_HISTORICAL_DATA:
        raise FD4BFrameError("frame is not HISTORICAL_DATA")

    inner = frame.inner
    if frame.sequence != 18:
        raise FD4BFrameError(f"unsupported historical record version: {frame.sequence}")
    if len(inner) < 75:
        raise FD4BFrameError("version-18 record is truncated")

    rr_count = inner[15]
    if rr_count > 8:
        raise FD4BFrameError("version-18 RR count exceeds the supported maximum")
    rr_end = 16 + rr_count * 2
    if rr_end > len(inner):
        raise FD4BFrameError("version-18 RR values are truncated")
    rr_intervals = tuple(
        int.from_bytes(inner[offset : offset + 2], "little")
        for offset in range(16, rr_end, 2)
    )

    def read_float32(offset: int) -> float | None:
        value = struct.unpack_from("<f", inner, offset)[0]
        return value if math.isfinite(value) else None

    dynamic_acceleration = read_float32(33)
    gravity_x = read_float32(37)
    gravity_y = read_float32(41)
    gravity_z = read_float32(45)
    gravity_xyz = (
        (gravity_x, gravity_y, gravity_z)
        if gravity_x is not None and gravity_y is not None and gravity_z is not None
        else None
    )

    skin_temperature_raw = int.from_bytes(inner[65:67], "little")
    skin_temperature_c = (
        skin_temperature_raw / 100.0
        if 500 <= skin_temperature_raw <= 4500
        else None
    )
    spo2_raw = inner[74]
    spo2_percent = spo2_raw if 70 <= spo2_raw <= 100 else None
    unix_timestamp = int.from_bytes(inner[7:11], "little")

    return HistoricalSensorRecord(
        version=frame.sequence,
        record_index=int.from_bytes(inner[3:7], "little"),
        unix_timestamp=unix_timestamp,
        timestamp_utc=datetime.fromtimestamp(unix_timestamp, timezone.utc),
        subsecond_raw=int.from_bytes(inner[11:13], "little"),
        validity_flag=inner[13],
        heart_rate_bpm=inner[14] or None,
        rr_intervals_ms=rr_intervals,
        dynamic_acceleration_g=dynamic_acceleration,
        gravity_g_xyz=gravity_xyz,
        skin_temperature_raw=skin_temperature_raw,
        skin_temperature_c=skin_temperature_c,
        spo2_raw=spo2_raw,
        spo2_percent=spo2_percent,
        raw_inner=inner,
    )


def decode_history_marker(frame: FD4BFrame) -> HistoryMarker:
    """Decode HISTORY_START/END/COMPLETE metadata without acknowledging it."""
    if not frame.checksums_ok:
        raise FD4BFrameError("cannot decode a frame with a failed checksum")
    if frame.packet_type != PACKET_TYPE_METADATA:
        raise FD4BFrameError("frame is not METADATA")

    names = {
        HISTORY_START: "HISTORY_START",
        HISTORY_END: "HISTORY_END",
        HISTORY_COMPLETE: "HISTORY_COMPLETE",
    }
    inner = frame.inner
    if len(inner) < 3:
        raise FD4BFrameError("metadata frame is truncated")

    expected_count = None
    end_data = None
    if frame.opcode == HISTORY_END:
        if len(inner) < 21:
            raise FD4BFrameError("HISTORY_END metadata is truncated")
        expected_count = int.from_bytes(inner[9:13], "little")
        end_data = inner[13:21]

    return HistoryMarker(
        subtype=frame.opcode,
        name=names.get(frame.opcode, f"UNKNOWN_METADATA_{frame.opcode}"),
        expected_record_count=expected_count,
        end_data=end_data,
        raw_inner=inner,
    )


def build_fd4b_command(opcode: int, payload: bytes = b"") -> bytes:
    """Build a padded, checksummed WHOOP 5.0/MG command frame."""
    if not 0 <= opcode <= 0xFF:
        raise ValueError("opcode must fit in one byte")

    inner = bytes((COMMAND_PACKET_TYPE, next(_command_sequences) & 0xFF, opcode)) + bytes(
        payload
    )
    inner += b"\x00" * (-len(inner) % 4)
    declared_length = len(inner) + CRC32_SIZE
    if declared_length > MAX_DECLARED_LENGTH:
        raise ValueError("command frame exceeds the supported size")

    header_prefix = (
        bytes((SOF, FORMAT_VERSION))
        + declared_length.to_bytes(2, "little")
        + b"\x00\x01"
    )
    header_crc = crc16_modbus(header_prefix)
    payload_crc = crc32(inner)
    return (
        header_prefix
        + header_crc.to_bytes(2, "little")
        + inner
        + payload_crc.to_bytes(4, "little")
    )


def parse_fd4b_frame(data: bytes | bytearray | memoryview) -> FD4BFrame:
    """Parse one complete frame and expose both checksum results."""
    raw = bytes(data)
    if len(raw) < HEADER_SIZE + CRC32_SIZE:
        raise FD4BFrameError("frame is too short")
    if raw[0] != SOF:
        raise FD4BFrameError("invalid start-of-frame marker")
    if raw[1] != FORMAT_VERSION:
        raise FD4BFrameError("unsupported FD4B format version")

    declared_length = int.from_bytes(raw[2:4], "little")
    if declared_length < 8:
        raise FD4BFrameError("declared length is too small")
    if declared_length > MAX_DECLARED_LENGTH:
        raise FD4BFrameError("declared length exceeds the supported size")
    if len(raw) != HEADER_SIZE + declared_length:
        raise FD4BFrameError("frame length does not match its header")

    inner_end = len(raw) - CRC32_SIZE
    inner = raw[HEADER_SIZE:inner_end]
    if len(inner) < 4 or len(inner) % 4:
        raise FD4BFrameError("inner payload is not padded to a four-byte boundary")

    return FD4BFrame(
        raw=raw,
        format_version=raw[1],
        declared_length=declared_length,
        role_a=raw[4],
        role_b=raw[5],
        crc16_expected=int.from_bytes(raw[6:8], "little"),
        crc16_actual=crc16_modbus(raw[:6]),
        packet_type=inner[0],
        sequence=inner[1],
        opcode=inner[2],
        payload=inner[3:],
        crc32_expected=int.from_bytes(raw[inner_end:], "little"),
        crc32_actual=crc32(inner),
    )


class FD4BReassembler:
    """Reassemble complete FD4B frames from a characteristic's byte stream."""

    def __init__(self) -> None:
        self._buffer = bytearray()

    @property
    def has_pending_data(self) -> bool:
        return bool(self._buffer)

    def feed(self, data: bytes | bytearray | memoryview) -> list[bytes]:
        self._buffer.extend(data)
        frames: list[bytes] = []

        while self._buffer:
            try:
                start = self._buffer.index(SOF)
            except ValueError:
                self._buffer.clear()
                break
            if start:
                del self._buffer[:start]
            if len(self._buffer) < HEADER_SIZE:
                break

            header_crc_expected = int.from_bytes(self._buffer[6:8], "little")
            if crc16_modbus(self._buffer[:6]) != header_crc_expected:
                del self._buffer[0]
                continue

            declared_length = int.from_bytes(self._buffer[2:4], "little")
            if declared_length < 8 or declared_length > MAX_DECLARED_LENGTH:
                del self._buffer[0]
                continue

            total_size = HEADER_SIZE + declared_length
            if len(self._buffer) < total_size:
                break
            frames.append(bytes(self._buffer[:total_size]))
            del self._buffer[:total_size]

        return frames
