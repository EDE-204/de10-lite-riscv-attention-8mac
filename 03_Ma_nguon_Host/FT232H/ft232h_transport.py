"""Strict protocol-v2 byte transport over a single FT232H D2XX session.

Importing this module does not load a driver, enumerate or open a USB device.
Only D2XXDevice.open performs physical access. No EEPROM programming, purge,
request retry, sync search, CPU C fallback or implicit first-device selection.
"""
from __future__ import annotations

import ctypes
from dataclasses import dataclass
import math
import os
from pathlib import Path
import sys
import time

ROOT = Path(__file__).resolve().parents[3]
import ft232h_protocol as codec


class D2XXError(OSError):
    pass


def require(condition, message):
    if not condition:
        raise ValueError(message)


class D2XXDevice:
    """Windows D2XX ctypes adapter, opened by an exact nonempty serial only.

    FT_SetBitMode changes volatile operating mode, never EEPROM contents. The
    caller must have independently checked external EEPROM configured as FT245.
    User acknowledgement is recorded, not misrepresented as EEPROM readback.
    """
    DEVICE_232H = 8
    OPEN_BY_SERIAL_NUMBER = 1

    def __init__(self, library, handle, identity):
        self.library, self.handle, self.identity = library, handle, identity
        self.closed = False
        self._timeout_ms = None

    @staticmethod
    def _check(status, operation):
        if int(status) != 0:
            raise D2XXError(f"{operation} returned FT_STATUS={int(status)}; no retry")

    @staticmethod
    def _bind(dll):
        u32, byte, ptr = ctypes.c_uint32, ctypes.c_ubyte, ctypes.c_void_p
        signatures = {
            "FT_OpenEx": [ptr, u32, ctypes.POINTER(ptr)],
            "FT_Close": [ptr],
            "FT_GetDeviceInfo": [ptr, ctypes.POINTER(u32), ctypes.POINTER(u32), ptr, ptr, ptr],
            "FT_SetBitMode": [ptr, byte, byte],
            "FT_SetLatencyTimer": [ptr, byte],
            "FT_SetUSBParameters": [ptr, u32, u32],
            "FT_SetFlowControl": [ptr, ctypes.c_uint16, byte, byte],
            "FT_SetTimeouts": [ptr, u32, u32],
            "FT_GetQueueStatus": [ptr, ctypes.POINTER(u32)],
            "FT_Read": [ptr, ptr, u32, ctypes.POINTER(u32)],
            "FT_Write": [ptr, ptr, u32, ctypes.POINTER(u32)],
        }
        for name, arguments in signatures.items():
            function = getattr(dll, name)
            function.argtypes, function.restype = arguments, u32

    @classmethod
    def open(cls, serial, dll_path, *, eeprom_245_confirmed=False, loader=None, sleep=time.sleep, on_open=None):
        require(isinstance(serial, str) and serial.strip() == serial and serial and "\0" not in serial,
                "Explicit exact device serial is required (no index/default device)")
        serial_bytes = serial.encode("ascii")
        require(len(serial_bytes) <= 15, "FTDI serial must fit its 16-byte terminated field")
        require(eeprom_245_confirmed is True, "External EEPROM FT245 configuration must be confirmed first")
        dll_path = Path(dll_path)
        require(dll_path.is_absolute() and dll_path.is_file(), "Specify an existing absolute FTDI D2XX DLL path")
        if loader is None:
            require(os.name == "nt", "The live ctypes D2XX adapter currently supports Windows only")
            # Absolute path avoids loading a same-named DLL from the working directory.
            loader = lambda p: ctypes.WinDLL(str(p), winmode=0x00001100)
        library = loader(dll_path)
        cls._bind(library)
        handle = ctypes.c_void_p()
        cls._check(library.FT_OpenEx(ctypes.c_char_p(serial_bytes), cls.OPEN_BY_SERIAL_NUMBER,
                                   ctypes.byref(handle)), "FT_OpenEx(serial)")
        device = cls(library, handle, {})
        try:
            # Record successful physical open even when later identity/setup
            # checks raise. The live audit must not call such a run offline.
            if on_open is not None:
                on_open()
            kind, identifier = ctypes.c_uint32(), ctypes.c_uint32()
            actual_serial, description = ctypes.create_string_buffer(16), ctypes.create_string_buffer(64)
            cls._check(library.FT_GetDeviceInfo(handle, ctypes.byref(kind), ctypes.byref(identifier),
                       actual_serial, description, None), "FT_GetDeviceInfo")
            require(kind.value == cls.DEVICE_232H, f"Selected device is not FT232H: type={kind.value}")
            require(actual_serial.value.decode("ascii") == serial, "Selected FTDI serial does not match")
            device.identity = dict(serial=serial, device_type=kind.value, usb_id=identifier.value,
                                   description=description.value.decode("ascii", errors="replace"),
                                   eeprom_245_confirmation="USER_CONFIRMED_NOT_READ_BACK_BY_RUNNER",
                                   transport="FT232H_FT245_SYNCHRONOUS_FIFO_D2XX", clock_hz=60000000)
            device.set_timeouts(50)
            cls._check(library.FT_SetBitMode(handle, 0, 0), "FT_SetBitMode(reset)")
            sleep(0.05)
            cls._check(library.FT_SetBitMode(handle, 0, 0x40), "FT_SetBitMode(sync FIFO)")
            sleep(0.05)
            cls._check(library.FT_SetLatencyTimer(handle, 2), "FT_SetLatencyTimer")
            cls._check(library.FT_SetUSBParameters(handle, 65536, 65536), "FT_SetUSBParameters")
            # D2XX FIFO driver setup recommended by FTDI AN_130 section 4.
            # This does not add UART RTS/CTS wires to the FT245 pin interface.
            cls._check(library.FT_SetFlowControl(handle, 0x0100, 0, 0), "FT_SetFlowControl(RTS_CTS)")
            require(device.in_waiting == 0, "Unexpected initial USB RX bytes; reset hardware, never purge/retry")
            return device
        except BaseException:
            device.close()
            raise

    def _active(self):
        require(not self.closed, "D2XX session is closed")

    def set_timeouts(self, milliseconds):
        self._active()
        require(type(milliseconds) is int and milliseconds >= 1, "Positive integer I/O timeout required")
        # This adapter exclusively owns the handle. Avoid another native driver
        # call for every fragment when the deadline still permits the same cap.
        # A failed update must never enter the cache.
        if milliseconds != self._timeout_ms:
            self._check(self.library.FT_SetTimeouts(self.handle, milliseconds, milliseconds), "FT_SetTimeouts")
            self._timeout_ms = milliseconds

    @property
    def in_waiting(self):
        self._active()
        count = ctypes.c_uint32()
        self._check(self.library.FT_GetQueueStatus(self.handle, ctypes.byref(count)), "FT_GetQueueStatus")
        return count.value

    def write(self, data):
        self._active()
        require(isinstance(data, bytes) and data, "Nonempty bytes required")
        buffer, count = ctypes.create_string_buffer(data), ctypes.c_uint32()
        self._check(self.library.FT_Write(self.handle, buffer, len(data), ctypes.byref(count)), "FT_Write")
        require(count.value <= len(data), "D2XX wrote more bytes than requested")
        return count.value

    def read(self, count):
        self._active()
        require(type(count) is int and 1 <= count <= 65536, "Bounded positive read size required")
        buffer, got = ctypes.create_string_buffer(count), ctypes.c_uint32()
        self._check(self.library.FT_Read(self.handle, buffer, count, ctypes.byref(got)), "FT_Read")
        require(got.value <= count, "D2XX returned more bytes than requested")
        return buffer.raw[:got.value]

    def close(self):
        if not self.closed:
            self.closed = True
            self._check(self.library.FT_Close(self.handle), "FT_Close")

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.close()


@dataclass(frozen=True)
class ExchangeResult:
    response: codec.Response
    host_exchange_wall_seconds: float
    request_bytes: int
    response_bytes: int
    write_calls: int
    read_calls: int
    zero_progress_calls: int


class FrameTransport:
    """One request at a time; common TX/RX deadline and terminal failure gate.

    D2XX timeouts cap each native I/O call to <=50 ms and the remaining budget.
    The OS/driver can still overschedule a timeout; this is not a hard real-time
    host guarantee. A post-call deadline check rejects late results. Continuing
    a partial read/write is permitted; resending an accepted byte/job is not.
    """
    # One complete v2 request (8210 bytes) fits one write, while the bounded
    # response body (16482 bytes) fits one read after validating its header.
    # USB/driver fragmentation is handled by the exact-progress loops below.
    IO_CHUNK_BYTES = 65536

    def __init__(self, device, timeout=30.0, clock=time.monotonic, sleep=time.sleep):
        require(math.isfinite(timeout) and timeout > 0, "Finite positive job timeout required")
        self.device, self.timeout, self.clock, self.sleep = device, timeout, clock, sleep
        self.failed = False

    def _remaining(self, deadline):
        remaining = deadline - self.clock()
        if remaining <= 0:
            raise TimeoutError("USB FIFO exchange deadline exceeded; no retry")
        return remaining

    def _io_timeout(self, deadline):
        milliseconds = min(50, int(self._remaining(deadline) * 1000))
        if milliseconds < 1:
            raise TimeoutError("Less than one millisecond of USB FIFO deadline remains")
        self.device.set_timeouts(milliseconds)

    def _read_exact(self, count, deadline, capture, io_calls):
        data = bytearray()
        while len(data) < count:
            self._io_timeout(deadline)
            limit = min(count - len(data), self.IO_CHUNK_BYTES)
            io_calls["read_calls"] += 1
            chunk = self.device.read(limit)
            require(isinstance(chunk, bytes) and len(chunk) <= limit, "Invalid stream read count/type")
            if chunk:
                capture(chunk)  # Journal even malformed or late partial bytes.
                data.extend(chunk)
            self._remaining(deadline)
            if not chunk:
                io_calls["zero_progress_calls"] += 1
                self.sleep(min(0.001, self._remaining(deadline)))
        return bytes(data)

    def exchange(self, request, job_id, policy, capture=lambda chunk: None):
        require(not self.failed, "Transport already failed; start no more jobs in this session")
        started = self.clock()
        deadline = started + self.timeout
        io_calls = dict(write_calls=0, read_calls=0, zero_progress_calls=0)
        try:
            codec.parse_request_frame(request, job_id, policy)
            require(self.device.in_waiting == 0, "Unexpected queued bytes before request; no purge/resync")
            sent = 0
            while sent < len(request):
                self._io_timeout(deadline)
                part = request[sent:sent + self.IO_CHUNK_BYTES]
                io_calls["write_calls"] += 1
                accepted = self.device.write(part)
                require(type(accepted) is int and 0 <= accepted <= len(part), "Invalid stream write count")
                sent += accepted
                self._remaining(deadline)
                if not accepted:
                    io_calls["zero_progress_calls"] += 1
                    self.sleep(min(0.001, self._remaining(deadline)))
            header = self._read_exact(16, deadline, capture, io_calls)
            version, command, actual_id, status, length = codec.RESPONSE_HEADER.unpack(header[2:])
            require(header[:2] == codec.RESPONSE_SYNC and version == 2 and command == 0x82,
                    "Invalid response sync/version/command; no resync")
            require(actual_id == job_id, "Response JobID differs")
            require(length == (0 if status else codec.RESPONSE_PAYLOAD_BYTES),
                    "Invalid response length; rejected before allocating payload")
            raw = header + self._read_exact(length + 2, deadline, capture, io_calls)
            response = codec.parse_response_frame(raw, job_id, policy).require_success()
            require(self.device.in_waiting == 0, "Trailing bytes after response")
            self._remaining(deadline)
            return ExchangeResult(response, self.clock() - started, len(request), len(raw), **io_calls)
        except BaseException:
            self.failed = True
            raise
