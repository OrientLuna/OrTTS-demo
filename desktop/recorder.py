"""Zero-dependency native microphone WAV capture with graceful fallback."""
from pathlib import Path
import ctypes
from ctypes import c_double, c_int32, c_uint32, c_void_p
import shutil
import struct
import subprocess
import sys
import threading
import time
import wave


class _AudioStreamBasicDescription(ctypes.Structure):
    _fields_ = [
        ("mSampleRate", c_double),
        ("mFormatID", c_uint32),
        ("mFormatFlags", c_uint32),
        ("mBytesPerPacket", c_uint32),
        ("mFramesPerPacket", c_uint32),
        ("mBytesPerFrame", c_uint32),
        ("mChannelsPerFrame", c_uint32),
        ("mBitsPerChannel", c_uint32),
        ("mReserved", c_uint32),
    ]


class _AudioQueueBuffer(ctypes.Structure):
    _fields_ = [
        ("mAudioDataBytesCapacity", c_uint32),
        ("mAudioData", c_void_p),
        ("mAudioDataByteSize", c_uint32),
        ("mUserData", c_void_p),
        ("mPacketDescriptionCapacity", c_uint32),
        ("mPacketDescriptions", c_void_p),
        ("mPacketDescriptionCount", c_uint32),
    ]


_INPUT_CALLBACK = ctypes.CFUNCTYPE(
    None,
    c_void_p,
    c_void_p,
    c_void_p,
    c_void_p,
    c_uint32,
    c_void_p,
)


def _write_mono_pcm16_wav(path: Path, sample_rate: int, raw_pcm: bytes) -> None:
    usable = (len(raw_pcm) // 2) * 2
    if usable <= 0:
        raise RuntimeError("未采集到任何音频样本")
    payload = raw_pcm[:usable]
    with wave.open(str(path), "wb") as wf:
        wf.setnchannels(1)
        wf.setsampwidth(2)
        wf.setframerate(sample_rate)
        wf.writeframes(payload)
    samples = struct.unpack(f"<{usable // 2}h", payload)
    if max((abs(s) for s in samples), default=0) == 0:
        raise RuntimeError(
            "录音全部为静音（请前往「系统设置 -> 隐私与安全性 -> 麦克风」允许 OrTTS 访问麦克风）"
        )


def _record_macos_audioqueue(output_path: Path, duration_s: float, sample_rate: int) -> None:
    aq = ctypes.CDLL("/System/Library/Frameworks/AudioToolbox.framework/AudioToolbox")
    aq.AudioQueueNewInput.argtypes = [
        ctypes.POINTER(_AudioStreamBasicDescription),
        _INPUT_CALLBACK,
        c_void_p,
        c_void_p,
        c_void_p,
        c_uint32,
        ctypes.POINTER(c_void_p),
    ]
    aq.AudioQueueNewInput.restype = c_int32
    aq.AudioQueueAllocateBuffer.argtypes = [c_void_p, c_uint32, ctypes.POINTER(c_void_p)]
    aq.AudioQueueAllocateBuffer.restype = c_int32
    aq.AudioQueueEnqueueBuffer.argtypes = [c_void_p, c_void_p, c_uint32, c_void_p]
    aq.AudioQueueEnqueueBuffer.restype = c_int32
    aq.AudioQueueStart.argtypes = [c_void_p, c_void_p]
    aq.AudioQueueStart.restype = c_int32
    aq.AudioQueueStop.argtypes = [c_void_p, ctypes.c_uint8]
    aq.AudioQueueStop.restype = c_int32
    aq.AudioQueueDispose.argtypes = [c_void_p, ctypes.c_uint8]
    aq.AudioQueueDispose.restype = c_int32

    fmt = _AudioStreamBasicDescription(
        float(sample_rate),
        0x6C70636D,  # 'lpcm'
        12,          # kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked
        2, 1, 2, 1, 16, 0,
    )

    chunks: list[bytes] = []
    captured = 0
    target_bytes = int(sample_rate * duration_s) * 2
    stop_flag = False
    lock = threading.Lock()
    done = threading.Event()

    def _on_input(_user, in_aq, in_buf, _start, _num_pkts, _pkt_descs):
        nonlocal captured
        if not in_buf:
            return
        buf = ctypes.cast(in_buf, ctypes.POINTER(_AudioQueueBuffer)).contents
        nbytes = int(buf.mAudioDataByteSize)
        if nbytes > 0 and buf.mAudioData:
            data = ctypes.string_at(buf.mAudioData, nbytes)
            with lock:
                if not stop_flag:
                    chunks.append(data)
                    captured += len(data)
                    if captured >= target_bytes:
                        done.set()
        with lock:
            should_requeue = not stop_flag
        if should_requeue:
            aq.AudioQueueEnqueueBuffer(in_aq, in_buf, 0, None)

    cb = _INPUT_CALLBACK(_on_input)
    queue_ref = c_void_p()
    buffers: list[c_void_p] = []

    err = aq.AudioQueueNewInput(ctypes.byref(fmt), cb, None, None, None, 0, ctypes.byref(queue_ref))
    if err != 0 or not queue_ref.value:
        raise RuntimeError(f"AudioQueueNewInput failed (OSStatus {err})")
    try:
        for _ in range(3):
            b = c_void_p()
            err = aq.AudioQueueAllocateBuffer(queue_ref, 16384, ctypes.byref(b))
            if err != 0 or not b.value:
                raise RuntimeError(f"AudioQueueAllocateBuffer failed (OSStatus {err})")
            buffers.append(b)
            err = aq.AudioQueueEnqueueBuffer(queue_ref, b, 0, None)
            if err != 0:
                raise RuntimeError(f"AudioQueueEnqueueBuffer failed (OSStatus {err})")
        err = aq.AudioQueueStart(queue_ref, None)
        if err != 0:
            raise RuntimeError(f"AudioQueueStart failed (OSStatus {err})")
        done.wait(timeout=duration_s + 3.0)
    finally:
        with lock:
            stop_flag = True
        aq.AudioQueueStop(queue_ref, 1)
        aq.AudioQueueDispose(queue_ref, 1)

    _write_mono_pcm16_wav(output_path, sample_rate, b"".join(chunks)[:target_bytes])


def _record_windows_winmm(output_path: Path, duration_s: float, sample_rate: int) -> None:
    winmm = ctypes.windll.winmm
    alias = f"ortts_rec_{int(time.monotonic() * 1000)}"

    def mci(command: str) -> None:
        buf = ctypes.create_unicode_buffer(256)
        rc = winmm.mciSendStringW(command, buf, 255, 0)
        if rc != 0:
            err = ctypes.create_unicode_buffer(256)
            winmm.mciGetErrorStringW(rc, err, 255)
            raise RuntimeError(f"WinMM MCI error {rc}: {err.value}")

    mci(f"open new Type waveaudio Alias {alias}")
    try:
        mci(f"set {alias} bitspersample 16 channels 1 samplespersec {sample_rate} alignment 2 bytespersec {sample_rate * 2}")
        mci(f"record {alias}")
        time.sleep(duration_s)
        mci(f"stop {alias}")
        mci(f'save {alias} "{str(output_path)}"')
    finally:
        try:
            winmm.mciSendStringW(f"close {alias}", None, 0, 0)
        except Exception:
            pass
    with wave.open(str(output_path), "rb") as wf:
        raw = wf.readframes(wf.getnframes())
    _write_mono_pcm16_wav(output_path, sample_rate, raw)


def _find_ffmpeg() -> str | None:
    found = shutil.which("ffmpeg")
    if found:
        return found
    for candidate in ("/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/usr/bin/ffmpeg"):
        if Path(candidate).is_file():
            return candidate
    return None


def record_wav(output_path: Path, duration_s: float = 6.0, sample_rate: int = 48000) -> None:
    """Capture mono 16-bit WAV audio natively without requiring third-party Python audio packages."""
    output_path = Path(output_path)
    last_exc: Exception | None = None

    if sys.platform == "darwin":
        for rate in (sample_rate, 24000):
            try:
                _record_macos_audioqueue(output_path, duration_s, rate)
                return
            except Exception as exc:
                last_exc = exc
                if "静音" in str(exc):
                    raise
    elif sys.platform == "win32":
        for rate in (sample_rate, 24000):
            try:
                _record_windows_winmm(output_path, duration_s, rate)
                return
            except Exception as exc:
                last_exc = exc

    try:
        import sounddevice as sd
        for rate in (sample_rate, 24000):
            try:
                frames = int(rate * duration_s)
                buf = sd.rec(frames, samplerate=rate, channels=1, dtype="int16")
                sd.wait()
                _write_mono_pcm16_wav(output_path, rate, buf.tobytes())
                return
            except Exception as exc:
                last_exc = exc
    except Exception as exc:
        if last_exc is None:
            last_exc = exc

    if sys.platform.startswith("linux") and shutil.which("arecord"):
        cmd = [
            "arecord", "-q", "-f", "S16_LE", "-c", "1", "-r", str(sample_rate),
            "-d", str(max(1, int(round(duration_s)))), str(output_path),
        ]
        proc = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        if proc.returncode == 0 and output_path.is_file() and output_path.stat().st_size > 44:
            return

    ffmpeg = _find_ffmpeg()
    if ffmpeg:
        if sys.platform == "darwin":
            src_args = ["-f", "avfoundation", "-i", ":0"]
        elif sys.platform == "win32":
            src_args = ["-f", "dshow", "-i", "audio=default"]
        else:
            src_args = ["-f", "alsa", "-i", "default"]
        cmd = [ffmpeg, "-y", *src_args, "-t", f"{duration_s:g}", "-ac", "1", "-ar", str(sample_rate), str(output_path)]
        proc = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        if proc.returncode == 0 and output_path.is_file() and output_path.stat().st_size > 44:
            return

    if last_exc is not None:
        raise RuntimeError(f"麦克风录音失败，请检查系统麦克风权限（{last_exc}）") from last_exc
    raise RuntimeError("未找到可用的录音设备或权限被拒绝，请检查系统麦克风权限。")
