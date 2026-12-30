"""Reusable primitives for decoding captured WHOOP BLE packets."""

from .checksums import crc8, crc16_modbus, crc32
from .fd4b import (
    FD4BFrame,
    FD4BFrameError,
    FD4BReassembler,
    GET_HELLO_HARVARD,
    HISTORY_COMPLETE,
    HISTORY_END,
    HISTORY_START,
    HISTORICAL_DATA_RESULT,
    HistoricalSensorRecord,
    SEND_HISTORICAL_DATA,
    TOGGLE_REALTIME_HR,
    build_fd4b_command,
    decode_historical_record,
    decode_history_marker,
    parse_fd4b_frame,
)
from .framing import FrameError, extract_length_prefixed_frames

__all__ = [
    "FD4BFrame",
    "FD4BFrameError",
    "FD4BReassembler",
    "FrameError",
    "GET_HELLO_HARVARD",
    "HISTORY_COMPLETE",
    "HISTORY_END",
    "HISTORY_START",
    "HISTORICAL_DATA_RESULT",
    "HistoricalSensorRecord",
    "SEND_HISTORICAL_DATA",
    "TOGGLE_REALTIME_HR",
    "build_fd4b_command",
    "crc8",
    "crc16_modbus",
    "crc32",
    "decode_historical_record",
    "decode_history_marker",
    "extract_length_prefixed_frames",
    "parse_fd4b_frame",
]
