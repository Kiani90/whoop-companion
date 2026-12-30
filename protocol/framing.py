"""Generic length-prefixed framing; wire-specific layouts belong in decoders."""


class FrameError(ValueError):
    """Raised when a length prefix is invalid or exceeds configured limits."""


def extract_length_prefixed_frames(
    data: bytes | bytearray | memoryview,
    *,
    length_size: int = 2,
    byte_order: str = "little",
    length_includes_header: bool = False,
    max_frame_size: int = 65535,
) -> tuple[list[bytes], bytes]:
    """Extract complete length-prefixed frames and return any incomplete tail.

    This is a generic framing primitive, not an assertion about the WHOOP wire
    format. The length field counts payload bytes unless
    ``length_includes_header`` is true, in which case it counts the length
    field and payload together.
    """
    if length_size not in (1, 2, 4):
        raise ValueError("length_size must be 1, 2, or 4")
    if byte_order not in ("little", "big"):
        raise ValueError("byte_order must be 'little' or 'big'")
    if max_frame_size < length_size:
        raise ValueError("max_frame_size must fit the length prefix")

    view = memoryview(data)
    frames: list[bytes] = []
    cursor = 0
    while len(view) - cursor >= length_size:
        declared_length = int.from_bytes(
            view[cursor : cursor + length_size], byte_order, signed=False
        )
        frame_size = declared_length if length_includes_header else length_size + declared_length
        if length_includes_header and declared_length < length_size:
            raise FrameError("declared frame length is smaller than its header")
        if frame_size > max_frame_size:
            raise FrameError("declared frame length exceeds max_frame_size")
        if len(view) - cursor < frame_size:
            break
        frames.append(bytes(view[cursor : cursor + frame_size]))
        cursor += frame_size

    return frames, bytes(view[cursor:])
