"""Bounded PCM queue played through WinMM waveOut; whole-file replay via winsound.

The native PCM callback only copies into a bounded queue. A dedicated thread
converts F32 blocks to PCM16 and writes them to a waveOut device, so Python
never runs model inference on the audio path.
"""
from array import array
import ctypes as C
from ctypes import wintypes
import math
import queue
import sys
import threading
import time

from desktop.audio import Player

WAVE_MAPPER = 0xFFFFFFFF
WAVE_FORMAT_PCM = 1
WHDR_DONE = 0x00000001
CALLBACK_NULL = 0
MAX_INFLIGHT = 8


class WAVEFORMATEX(C.Structure):
    _fields_ = [
        ("wFormatTag", wintypes.WORD),
        ("nChannels", wintypes.WORD),
        ("nSamplesPerSec", wintypes.DWORD),
        ("nAvgBytesPerSec", wintypes.DWORD),
        ("nBlockAlign", wintypes.WORD),
        ("wBitsPerSample", wintypes.WORD),
        ("cbSize", wintypes.WORD),
    ]


class WAVEHDR(C.Structure):
    _fields_ = [
        ("lpData", C.c_void_p),
        ("dwBufferLength", wintypes.DWORD),
        ("dwBytesRecorded", wintypes.DWORD),
        ("dwUser", C.c_size_t),
        ("dwFlags", wintypes.DWORD),
        ("dwLoops", wintypes.DWORD),
        ("lpNext", C.c_void_p),
        ("reserved", C.c_size_t),
    ]


def _load_winmm():
    if sys.platform != "win32":
        raise RuntimeError("WinMM 音频后端仅支持 Windows")
    winmm = C.WinDLL("winmm", use_last_error=True)
    winmm.waveOutOpen.argtypes = [C.POINTER(C.c_void_p), wintypes.UINT, C.POINTER(WAVEFORMATEX),
                                  C.c_size_t, C.c_size_t, wintypes.DWORD]
    winmm.waveOutOpen.restype = wintypes.UINT
    winmm.waveOutPrepareHeader.argtypes = [C.c_void_p, C.POINTER(WAVEHDR), wintypes.UINT]
    winmm.waveOutPrepareHeader.restype = wintypes.UINT
    winmm.waveOutUnprepareHeader.argtypes = [C.c_void_p, C.POINTER(WAVEHDR), wintypes.UINT]
    winmm.waveOutUnprepareHeader.restype = wintypes.UINT
    winmm.waveOutWrite.argtypes = [C.c_void_p, C.POINTER(WAVEHDR), wintypes.UINT]
    winmm.waveOutWrite.restype = wintypes.UINT
    winmm.waveOutReset.argtypes = [C.c_void_p]
    winmm.waveOutReset.restype = wintypes.UINT
    winmm.waveOutClose.argtypes = [C.c_void_p]
    winmm.waveOutClose.restype = wintypes.UINT
    return winmm


def _to_pcm16(block):
    floats = array("f")
    floats.frombytes(block)
    if not all(math.isfinite(v) for v in floats):
        raise ValueError("播放数据包含 NaN/Inf")
    pcm = array("h", (round(max(-1.0, min(1.0, v)) * 32767) for v in floats))
    if sys.byteorder != "little":
        pcm.byteswap()
    return pcm.tobytes()


class StreamPlayer(Player):
    def __init__(self, device=None):
        super().__init__()
        self.device = int(device) if device is not None else WAVE_MAPPER
        self.winmm = _load_winmm()
        self.thread = None
        self.pending = None
        self.handle = None
        self.inflight = []
        self.lock = threading.Lock()
        self.aborted = threading.Event()
        self.errors = queue.Queue()
        self.finished = queue.Queue()
        self.active = False

    def start_stream(self):
        self.stop()
        self.aborted.clear()
        self.pending = queue.Queue(maxsize=128)
        self.inflight = []
        self._clear_events()
        self.active = True
        self.thread = threading.Thread(target=self._play_stream, name="ortts-playback", daemon=False)
        self.thread.start()

    def play(self, path):
        self.stop()
        super().play(path)

    def feed(self, pcm, rate):
        if rate != 24000:
            raise ValueError("只支持 24 kHz PCM")
        if self.active and not self.aborted.is_set():
            try:
                self.pending.put_nowait(pcm)
            except queue.Full:
                # Never block the native callback or grow memory without bounds.
                self.errors.put("播放队列已满，本次流式播放停止；合成结果仍可保存。")
                self.aborted.set()

    def finish(self):
        if self.active and not self.aborted.is_set():
            try:
                self.pending.put_nowait(None)
            except queue.Full:
                self.errors.put("播放队列已满，停止播放；完整 WAV 仍可保存。")
                self.aborted.set()

    def _open(self):
        fmt = WAVEFORMATEX(WAVE_FORMAT_PCM, 1, 24000, 24000 * 2, 2, 16, 0)
        handle = C.c_void_p()
        code = self.winmm.waveOutOpen(C.byref(handle), self.device, C.byref(fmt),
                                      CALLBACK_NULL, 0, 0)
        if code:
            raise RuntimeError(f"音频设备不可用 (waveOutOpen {code})；仍可保存 WAV")
        with self.lock:
            self.handle = handle
        return handle

    def _write(self, handle, block):
        pcm = _to_pcm16(block)
        if not pcm:
            return
        buf = C.create_string_buffer(pcm, len(pcm))
        header = WAVEHDR(C.cast(buf, C.c_void_p), len(pcm))
        code = self.winmm.waveOutPrepareHeader(handle, C.byref(header), C.sizeof(WAVEHDR))
        if code:
            raise RuntimeError(f"waveOutPrepareHeader 失败 ({code})")
        code = self.winmm.waveOutWrite(handle, C.byref(header), C.sizeof(WAVEHDR))
        if code:
            self.winmm.waveOutUnprepareHeader(handle, C.byref(header), C.sizeof(WAVEHDR))
            raise RuntimeError(f"waveOutWrite 失败 ({code})")
        self.inflight.append((header, buf))

    def _reap(self, handle, wait, until_empty=False, deadline=None):
        while self.inflight and (until_empty or len(self.inflight) >= MAX_INFLIGHT):
            if deadline is not None and time.monotonic() > deadline:
                return
            header, _buf = self.inflight[0]
            if header.dwFlags & WHDR_DONE:
                self.winmm.waveOutUnprepareHeader(handle, C.byref(header), C.sizeof(WAVEHDR))
                self.inflight.pop(0)
                continue
            if not wait or self.aborted.is_set():
                return
            time.sleep(0.005)

    def _play_stream(self):
        handle = None
        try:
            handle = self._open()
            while not self.aborted.is_set():
                try:
                    block = self.pending.get(timeout=0.1)
                except queue.Empty:
                    self._reap(handle, wait=False)
                    continue
                if block is None:
                    break
                self._write(handle, block)
                self._reap(handle, wait=True)
            # Let queued audio drain before closing, unless the user stopped.
            if not self.aborted.is_set():
                self._reap(handle, wait=True, until_empty=True,
                           deadline=time.monotonic() + 15)
                if self.inflight:
                    raise RuntimeError("音频缓冲区未在预期时间内播放完成")
                self.finished.put(True)
        except Exception as exc:
            if not self.aborted.is_set():
                self.errors.put(f"流式播放失败：{exc}；仍可保存 WAV")
        finally:
            if handle is not None:
                self.winmm.waveOutReset(handle)
                self._reap(handle, wait=False, until_empty=True)
                with self.lock:
                    if self.inflight:
                        for header, _buf in self.inflight:
                            self.winmm.waveOutUnprepareHeader(handle, C.byref(header), C.sizeof(WAVEHDR))
                        self.inflight = []
                    self.winmm.waveOutClose(handle)
                    self.handle = None
            self.active = False

    def poll(self):
        try:
            raise RuntimeError(self.errors.get_nowait())
        except queue.Empty:
            pass
        if self.thread is not None:
            if self.thread.is_alive():
                return None
            self.thread.join()
            self.thread = None
            try:
                return self.finished.get_nowait()
            except queue.Empty:
                return None
        return super().poll()

    def stop(self):
        if self.thread is not None:
            self.aborted.set()
            with self.lock:
                if self.handle is not None:
                    self.winmm.waveOutReset(self.handle)
            self.thread.join(timeout=3)
            if self.thread.is_alive():
                raise RuntimeError("播放线程未能安全退出")
            self.thread = None
        self.active = False
        self.pending = None
        self.inflight = []
        self._clear_events()
        super().stop()

    def _clear_events(self):
        for events in (self.errors, self.finished):
            while True:
                try:
                    events.get_nowait()
                except queue.Empty:
                    break
