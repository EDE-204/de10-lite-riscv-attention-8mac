"""Offline codec for the raw-A/V FT232H AUTO protocol (protocol v2).

This module does not open COM ports or read/write files. It creates requests and
validates actual response bytes; it deliberately has no response generator.
Matrices contain 4096 signed INT8 values each in row-major order. Bytes inputs
already contain the INT8 two's-complement representation; iterable inputs must
contain integers in -128..127. Successful C contains 4096 signed INT32 values.

Request: A5 5A, <BBII version=2, command=2, job_id, payload_length=8196>,
         <I policy>, raw A (4096 bytes), raw V (4096 bytes), <H CRC>.
Response: 5A A5, <BBIII version=2, command=0x82, job_id, status, length>,
          24 <I metadata> + 4096 <i C> on status=0; empty on nonzero status.
CRC-16/CCITT-FALSE covers version through the last payload byte, excluding sync
and the CRC field itself, and is sent low byte first.

Metadata word 17 is reserved_zero, not a measurement. FT232H C RAM-read cycles
are counted separately by the RTL log because metadata freezes before TX.
Synthetic packets belong only in tests and are never measurement evidence.
"""
from __future__ import annotations

import binascii
from dataclasses import dataclass
from enum import IntEnum
import struct
from typing import Iterable


REQUEST_SYNC = b"\xa5\x5a"
RESPONSE_SYNC = b"\x5a\xa5"
PROTOCOL_VERSION = 2
REQUEST_COMMAND = 0x02
RESPONSE_COMMAND = 0x82
MATRIX_DIM = 64
MATRIX_VALUES = MATRIX_DIM * MATRIX_DIM
RAW_MATRIX_BYTES = MATRIX_VALUES
RAW_LOAD_WORDS = RAW_MATRIX_BYTES * 2 // 4
C_WORDS = MATRIX_VALUES
REQUEST_PAYLOAD_BYTES = 4 + RAW_MATRIX_BYTES * 2
REQUEST_HEADER = struct.Struct("<BBII")
RESPONSE_HEADER = struct.Struct("<BBIII")
CRC_FIELD = struct.Struct("<H")
POLICY_FIELD = struct.Struct("<I")
METADATA_FIELDS = (
    "actual_mode", "kernel_cycles", "mac_count", "engine_reads", "engine_writes",
    "nnz_A", "nnz_V", "A_groups", "empty_V_columns", "A_row_max",
    "stats_post_cycles", "decision_cycles", "format_cycles", "prep_cycles",
    "raw_reads", "format_writes", "cpu_control_cycles", "reserved_zero",
    "accepted_loads", "accelerator_launches", "overflow_mask", "engine_error_code",
    "compute_cycles", "stats_ready_flag",
)
METADATA = struct.Struct("<24I")
RESPONSE_PAYLOAD_BYTES = METADATA.size + C_WORDS * 4
REQUEST_FRAME_BYTES = len(REQUEST_SYNC) + REQUEST_HEADER.size + REQUEST_PAYLOAD_BYTES + CRC_FIELD.size
RESPONSE_FRAME_BYTES = len(RESPONSE_SYNC) + RESPONSE_HEADER.size + RESPONSE_PAYLOAD_BYTES + CRC_FIELD.size
ERROR_RESPONSE_FRAME_BYTES = len(RESPONSE_SYNC) + RESPONSE_HEADER.size + CRC_FIELD.size


class Policy(IntEnum):
    DENSE = 0
    SPMM = 1
    SPGEMM = 2
    AUTO = 3


MODE_NAMES = ("Dense", "SpMM", "SpGEMM")


class ProtocolError(ValueError):
    """Wire bytes violate the isolated candidate's protocol."""


class DeviceStatusError(ProtocolError):
    def __init__(self, status: int):
        self.status = status
        super().__init__(f"FT232H device returned nonzero status 0x{status:08x}")


@dataclass(frozen=True)
class Request:
    job_id: int
    policy: Policy
    a_bytes: bytes
    v_bytes: bytes
    raw: bytes

    @property
    def a_values(self) -> tuple[int, ...]:
        return unpack_int8_matrix(self.a_bytes)

    @property
    def v_values(self) -> tuple[int, ...]:
        return unpack_int8_matrix(self.v_bytes)


@dataclass(frozen=True)
class Response:
    job_id: int
    status: int
    metadata_words: tuple[int, ...]
    c_values: tuple[int, ...]
    raw: bytes

    @property
    def metadata(self) -> dict[str, int]:
        """A fresh named copy; error responses have no metadata."""
        return dict(zip(METADATA_FIELDS, self.metadata_words))

    @property
    def actual_mode(self) -> int | None:
        return self.metadata_words[0] if not self.status else None

    def require_success(self) -> Response:
        """Optionally convert an already validated device status into an error."""
        if self.status:
            raise DeviceStatusError(self.status)
        return self


def _uint32(value: int, name: str) -> int:
    if isinstance(value, bool) or not isinstance(value, int) or not 0 <= value <= 0xFFFFFFFF:
        raise ValueError(f"{name} must be an integer in 0..4294967295")
    return int(value)


def _policy(value: int) -> Policy:
    number = _uint32(value, "policy")
    if number not in (0, 1, 2, 3):
        raise ValueError("policy must be Dense=0, SpMM=1, SpGEMM=2 or AUTO=3")
    return Policy(number)


def _wire_bytes(value: bytes | bytearray | memoryview, name: str) -> bytes:
    if not isinstance(value, (bytes, bytearray, memoryview)):
        raise TypeError(f"{name} must be bytes, bytearray or memoryview")
    return bytes(value)


def crc16_ccitt_false(data: bytes | bytearray | memoryview) -> int:
    """Polynomial=0x1021, init=0xffff, no reflection, xorout=0."""
    return binascii.crc_hqx(_wire_bytes(data, "CRC input"), 0xFFFF)


def pack_int8_matrix(values: bytes | bytearray | memoryview | Iterable[int]) -> bytes:
    if isinstance(values, (bytes, bytearray, memoryview)):
        result = bytes(values)
        if len(result) != RAW_MATRIX_BYTES:
            raise ValueError(f"Raw INT8 matrix must contain exactly {RAW_MATRIX_BYTES} bytes")
        return result
    array = tuple(values)
    if len(array) != MATRIX_VALUES:
        raise ValueError(f"INT8 matrix must contain exactly {MATRIX_VALUES} values")
    if any(isinstance(value, bool) or not isinstance(value, int) or not -128 <= value <= 127 for value in array):
        raise ValueError("Every INT8 matrix value must be an integer in -128..127")
    return struct.pack(f"<{MATRIX_VALUES}b", *array)


def unpack_int8_matrix(raw: bytes | bytearray | memoryview) -> tuple[int, ...]:
    image = pack_int8_matrix(_wire_bytes(raw, "Raw INT8 matrix"))
    return struct.unpack(f"<{MATRIX_VALUES}b", image)


def build_request(job_id: int, policy: int,
                  a_values: bytes | bytearray | memoryview | Iterable[int],
                  v_values: bytes | bytearray | memoryview | Iterable[int]) -> bytes:
    """Build one raw request; no descriptor or preformatted sparse input is sent."""
    job_id = _uint32(job_id, "job_id")
    policy = _policy(policy)
    payload = POLICY_FIELD.pack(policy) + pack_int8_matrix(a_values) + pack_int8_matrix(v_values)
    body = REQUEST_HEADER.pack(PROTOCOL_VERSION, REQUEST_COMMAND, job_id, REQUEST_PAYLOAD_BYTES) + payload
    return REQUEST_SYNC + body + CRC_FIELD.pack(crc16_ccitt_false(body))


def _check_frame_crc(frame: bytes, kind: str) -> None:
    received_crc, = CRC_FIELD.unpack(frame[-CRC_FIELD.size:])
    calculated_crc = crc16_ccitt_false(frame[2:-CRC_FIELD.size])
    if received_crc != calculated_crc:
        raise ProtocolError(f"{kind} CRC mismatch: received {received_crc:04x}, calculated {calculated_crc:04x}")


def parse_request_frame(frame: bytes | bytearray | memoryview,
                        expected_job_id: int | None = None,
                        expected_policy: int | None = None) -> Request:
    """Strictly parse exactly one request (no sync search or trailing bytes)."""
    if expected_job_id is not None:
        expected_job_id = _uint32(expected_job_id, "expected_job_id")
    if expected_policy is not None:
        expected_policy = _policy(expected_policy)
    raw = _wire_bytes(frame, "request frame")
    if len(raw) != REQUEST_FRAME_BYTES:
        raise ProtocolError(f"Request frame length {len(raw)} does not match required {REQUEST_FRAME_BYTES}")
    if raw[:2] != REQUEST_SYNC:
        raise ProtocolError("Invalid request sync (expected A5 5A)")
    version, command, job_id, payload_length = REQUEST_HEADER.unpack(raw[2:12])
    if version != PROTOCOL_VERSION or command != REQUEST_COMMAND:
        raise ProtocolError(f"Unsupported request version/command: {version:#x}/{command:#x}")
    if payload_length != REQUEST_PAYLOAD_BYTES:
        raise ProtocolError(f"Request payload length {payload_length} does not match required {REQUEST_PAYLOAD_BYTES}")
    if expected_job_id is not None and job_id != expected_job_id:
        raise ProtocolError(f"Request job ID {job_id} does not match expected {expected_job_id}")
    _check_frame_crc(raw, "Request")
    policy_word, = POLICY_FIELD.unpack(raw[12:16])
    try:
        policy = _policy(policy_word)
    except ValueError as exc:
        raise ProtocolError(str(exc)) from exc
    if expected_policy is not None and policy != expected_policy:
        raise ProtocolError(f"Request policy {policy} does not match expected {expected_policy}")
    return Request(job_id, policy, raw[16:16 + RAW_MATRIX_BYTES], raw[16 + RAW_MATRIX_BYTES:-2], raw)


def _validate_metadata(words: tuple[int, ...], expected_policy: Policy) -> None:
    values = dict(zip(METADATA_FIELDS, words))
    mode = values["actual_mode"]
    if mode not in (0, 1, 2):
        raise ProtocolError(f"Response actual_mode must be 0/1/2, got {mode}")
    if expected_policy != Policy.AUTO and mode != expected_policy:
        raise ProtocolError(f"Response actual_mode {mode} does not match forced policy {int(expected_policy)}")
    for name, maximum in (("nnz_A", 4096), ("nnz_V", 4096), ("A_groups", 1024),
                          ("empty_V_columns", 64), ("A_row_max", 64)):
        if values[name] > maximum:
            raise ProtocolError(f"Response {name} exceeds its 64x64 bound {maximum}")
    for name, required in (("reserved_zero", 0), ("accepted_loads", RAW_LOAD_WORDS),
                           ("accelerator_launches", 1), ("overflow_mask", 0),
                           ("engine_error_code", 0), ("engine_writes", C_WORDS),
                           ("stats_ready_flag", 1), ("stats_post_cycles", 17),
                           ("decision_cycles", 1)):
        if values[name] != required:
            raise ProtocolError(f"Successful response {name} must equal {required}, got {values[name]}")
    if values["mac_count"] > MATRIX_DIM ** 3:
        raise ProtocolError("Response mac_count exceeds the 64x64x64 bound 262144")


def parse_response_frame(frame: bytes | bytearray | memoryview,
                         expected_job_id: int, expected_policy: int) -> Response:
    """Parse an actual success/error frame and verify forced-mode consistency.

    Any nonzero uint32 status is syntactically valid only with an empty payload;
    callers check the expected error status (for example bad-CRC status 1).
    CRC and complete length are validated before returning an error response.
    """
    expected_job_id = _uint32(expected_job_id, "expected_job_id")
    expected_policy = _policy(expected_policy)
    raw = _wire_bytes(frame, "response frame")
    if len(raw) < ERROR_RESPONSE_FRAME_BYTES:
        raise ProtocolError(f"Truncated response: {len(raw)} bytes, minimum is {ERROR_RESPONSE_FRAME_BYTES}")
    if raw[:2] != RESPONSE_SYNC:
        raise ProtocolError("Invalid response sync (expected 5A A5)")
    version, command, job_id, status, payload_length = RESPONSE_HEADER.unpack(raw[2:16])
    if version != PROTOCOL_VERSION or command != RESPONSE_COMMAND:
        raise ProtocolError(f"Unsupported response version/command: {version:#x}/{command:#x}")
    if job_id != expected_job_id:
        raise ProtocolError(f"Response job ID {job_id} does not match requested {expected_job_id}")
    required_payload = 0 if status else RESPONSE_PAYLOAD_BYTES
    if payload_length != required_payload:
        raise ProtocolError(f"Response payload length {payload_length} does not match required {required_payload}")
    required_frame = ERROR_RESPONSE_FRAME_BYTES + required_payload
    if len(raw) != required_frame:
        raise ProtocolError(f"Response frame length {len(raw)} does not match required {required_frame}")
    _check_frame_crc(raw, "Response")
    if status:
        return Response(job_id, status, (), (), raw)
    words = METADATA.unpack(raw[16:16 + METADATA.size])
    _validate_metadata(words, expected_policy)
    c_values = struct.unpack(f"<{C_WORDS}i", raw[16 + METADATA.size:-2])
    return Response(job_id, status, words, c_values, raw)
