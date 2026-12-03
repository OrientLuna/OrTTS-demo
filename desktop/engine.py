"""Explicit ctypes ABI1 binding. Create/use/close on one worker thread."""
import ctypes as C
from dataclasses import dataclass
import json
from pathlib import Path
import os
import sys
import threading

from desktop.models import Cancelled, PACKAGES
from desktop.text_chunk import CHUNK_PAUSE_SAMPLES, split_text_chunks

DEFAULT_SYNTH_SEEDS = (42, 42 + 1009, 42 + 2029)
NON_EOS_ERROR_MARKERS = (
    "LC requires real EOS",
    "LC refuses synthetic EOF",
    "LoopStop/max_tokens",
    "max_tokens/LoopStop",
)
NON_EOS_USER_MESSAGE = "该句语音生成未正常结束（可能因句子过长或模型偶发重复），建议微调标点或拆短后重试。"
STOP_REASON_NAMES = {
    0: "unknown",
    1: "eos",
    2: "max_tokens",
    3: "loop_stop",
}


def is_non_eos_error(exc_or_msg):
    msg = str(exc_or_msg)
    return any(marker in msg for marker in NON_EOS_ERROR_MARKERS)


class Config(C.Structure):
    _fields_ = [("struct_size", C.c_uint32), ("asset_root", C.c_char_p),
                ("variant", C.c_char_p), ("speaker_f32", C.c_char_p),
                ("bridge_manifest_sha256", C.c_char_p), ("threads", C.c_int32),
                ("streaming", C.c_int32)]


class Request(C.Structure):
    _fields_ = [("struct_size", C.c_uint32), ("text", C.c_char_p),
                ("seed", C.c_uint64), ("max_tokens", C.c_int32)]


class Metrics(C.Structure):
    _fields_ = [("api_ms", C.c_double), ("callback_ms", C.c_double),
                ("generation_ms", C.c_double), ("first_pcm_ms", C.c_double),
                ("chunks", C.c_size_t)]


Callback = C.CFUNCTYPE(C.c_int, C.c_void_p, C.POINTER(C.c_float), C.c_size_t, C.c_int32)


def default_library():
    if sys.platform == "win32":
        name = "ortts.dll"
    elif sys.platform == "darwin":
        name = "libortts.dylib"
    else:
        name = "libortts.so"
    if getattr(sys, "frozen", False):
        return Path(sys._MEIPASS) / "native" / name
    root = Path(__file__).resolve().parents[1]
    packaged = root / "native" / name
    if packaged.is_file():
        return packaged
    platform = "macos" if sys.platform == "darwin" else "windows" if sys.platform == "win32" else "linux"
    return root / f"build/pc-engine-{platform}/install/lib" / name


def supports_four_round(library=None):
    override = os.environ.get("ORTTS_ENABLE_P3_FOUR_ROUND")
    if override == "1":
        return True
    if override == "0":
        return False
    path = Path(library) if library else default_library()
    for manifest in (path.parent.parent / "runtime.json", path.parent / "runtime.json"):
        try:
            doc = json.loads(manifest.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            continue
        if isinstance(doc, dict) and isinstance(doc.get("p3_four_round"), bool):
            return bool(doc["p3_four_round"])
    try:
        lib = C.CDLL(str(path.resolve()))
        if hasattr(lib, "ortts_engine_feature_version"):
            fn = lib.ortts_engine_feature_version
            fn.argtypes, fn.restype = [], C.c_uint32
            if fn() >= 2:
                return True
    except OSError:
        pass
    try:
        return PACKAGES["FourRound"][2].encode("ascii") in path.read_bytes()
    except OSError:
        return False


@dataclass
class Audio:
    f32: bytes
    sample_rate: int
    api_ms: float
    first_pcm_ms: float = -1
    chunks: int = 0
    generation_ms: float = -1
    stop_reason: str = "eos"
    reached_eos: bool = True


class Engine:
    def __init__(self, library=None):
        self.owner = threading.get_ident()
        self.lock = threading.Lock()
        self.handle = C.c_void_p()
        self.loading_token = C.c_void_p()
        self.key = None
        self.loads = 0
        self.lib = C.CDLL(str(Path(library or default_library()).resolve()))
        signatures = {
            "ortts_abi_version": ([], C.c_uint32),
            "ortts_last_error": ([], C.c_char_p),
            "ortts_engine_create": ([C.POINTER(Config), C.POINTER(C.c_void_p)], C.c_int),
            "ortts_engine_synthesize": ([C.c_void_p, C.POINTER(Request), Callback, C.c_void_p, C.POINTER(C.c_void_p)], C.c_int),
            "ortts_engine_cancel": ([C.c_void_p], None),
            "ortts_engine_free": ([C.c_void_p], None),
            "ortts_audio_samples": ([C.c_void_p], C.POINTER(C.c_float)),
            "ortts_audio_sample_count": ([C.c_void_p], C.c_size_t),
            "ortts_audio_sample_rate": ([C.c_void_p], C.c_int32),
            "ortts_audio_metrics": ([C.c_void_p, C.POINTER(Metrics)], C.c_int),
            "ortts_audio_free": ([C.c_void_p], None),
        }
        for name, (args, result) in signatures.items():
            fn = getattr(self.lib, name)
            fn.argtypes, fn.restype = args, result
        if self.lib.ortts_abi_version() != 1:
            raise RuntimeError("不支持的 OrTTS ABI（需要 ABI1）")
        self.four_round_supported = supports_four_round(library)
        self.cooperative_cancel = False
        self.cancellable_create = False
        if hasattr(self.lib, "ortts_cooperative_cancel_version"):
            fn = self.lib.ortts_cooperative_cancel_version
            fn.argtypes, fn.restype = [], C.c_uint32
            self.cooperative_cancel = fn() == 1
        token_signatures = {
            "ortts_cancel_token_create": ([], C.c_void_p),
            "ortts_cancel_token_request": ([C.c_void_p], None),
            "ortts_cancel_token_free": ([C.c_void_p], None),
            "ortts_engine_create_cancellable": ([C.POINTER(Config), C.c_void_p, C.POINTER(C.c_void_p)], C.c_int),
        }
        if all(hasattr(self.lib, name) for name in token_signatures):
            for name, (args, result) in token_signatures.items():
                fn = getattr(self.lib, name)
                fn.argtypes, fn.restype = args, result
            self.cancellable_create = True
        self.has_set_speaker = hasattr(self.lib, "ortts_engine_set_speaker")
        if self.has_set_speaker:
            self.lib.ortts_engine_set_speaker.argtypes = [C.c_void_p, C.c_char_p]
            self.lib.ortts_engine_set_speaker.restype = C.c_int
        optional_clone = {
            "ortts_engine_speaker_dimension": ([C.c_void_p], C.c_size_t),
            "ortts_engine_clone_speaker": ([C.c_void_p, C.POINTER(C.c_float), C.c_size_t, C.c_int32, C.c_int32, C.c_char_p, C.c_int32], C.c_int),
            "ortts_engine_clone_speaker_wav": ([C.c_void_p, C.c_char_p, C.c_char_p, C.c_int32], C.c_int),
        }
        self.supports_clone = all(hasattr(self.lib, name) for name in optional_clone)
        if self.supports_clone:
            for name, (args, result) in optional_clone.items():
                fn = getattr(self.lib, name)
                fn.argtypes, fn.restype = args, result
        self.has_stop_reason = hasattr(self.lib, "ortts_audio_stop_reason")
        if self.has_stop_reason:
            self.lib.ortts_audio_stop_reason.argtypes = [C.c_void_p]
            self.lib.ortts_audio_stop_reason.restype = C.c_int
        self.has_reached_eos = hasattr(self.lib, "ortts_audio_reached_eos")
        if self.has_reached_eos:
            self.lib.ortts_audio_reached_eos.argtypes = [C.c_void_p]
            self.lib.ortts_audio_reached_eos.restype = C.c_int32

    def _owner(self):
        if threading.get_ident() != self.owner:
            raise RuntimeError("引擎操作必须在固定 worker 线程")

    def _check(self, status):
        if status:
            message = (self.lib.ortts_last_error() or b"Unknown runtime error").decode("utf-8", "replace")
            if status == 4:
                raise Cancelled(message)
            raise RuntimeError(f"OrTTS ({status}): {message}")

    def load(self, pack, variant="P3", voice="female", threads=4, streaming=False, cancel=None):
        self._owner()
        voice_str = str(voice)
        if voice_str.lower().endswith(".f32"):
            speaker_file = Path(voice_str).resolve()
            if not speaker_file.is_file():
                raise FileNotFoundError(f"找不到自定义音色文件：{speaker_file}")
            voice_key = str(speaker_file)
            if variant not in pack.variants or not 1 <= threads <= 8:
                raise ValueError("当前模型不支持所选变体或线程数")
        else:
            if variant not in pack.variants or voice_str not in pack.voices or not 1 <= threads <= 8:
                raise ValueError("当前模型不支持所选变体、音色或线程数")
            speaker_file = pack.root / "voices" / f"{voice_str}.f32"
            voice_key = voice_str
        if variant == "P3" and getattr(pack, "predictor_schedule", "serial") == "four_round" and not self.four_round_supported:
            raise RuntimeError("极速版 v0.5-g4（schedule=four_round）需要 ortts-engine >= v0.5.0，请升级 v0.5.0 引擎")
        key = (pack.root, pack.manifest_sha256, variant, voice_key, threads, streaming)
        if self.key == key:
            return
        if (
            self.handle
            and self.key is not None
            and (self.key[0], self.key[1], self.key[2], self.key[4], self.key[5]) == (pack.root, pack.manifest_sha256, variant, threads, streaming)
            and getattr(self, "has_set_speaker", False)
            and (cancel is None or not cancel.is_set())
        ):
            self._check(self.lib.ortts_engine_set_speaker(self.handle, os.fsencode(speaker_file)))
            with self.lock:
                self.key = key
            return
        self.close()
        # Config owns its bytes through the synchronous create call.
        cfg = Config(C.sizeof(Config), os.fsencode(pack.root), variant.encode(),
                     os.fsencode(speaker_file),
                      pack.bridge_sha256.encode(), threads, int(streaming))
        handle = C.c_void_p()
        if cancel is not None and cancel.is_set():
            raise Cancelled("已取消加载")
        try:
            if self.cancellable_create:
                with self.lock:
                    self.loading_token = C.c_void_p(self.lib.ortts_cancel_token_create())
                    if not self.loading_token:
                        raise MemoryError("无法创建加载取消令牌")
                    if cancel is not None and cancel.is_set():
                        self.lib.ortts_cancel_token_request(self.loading_token)
                self._check(self.lib.ortts_engine_create_cancellable(C.byref(cfg), self.loading_token, C.byref(handle)))
            else:
                self._check(self.lib.ortts_engine_create(C.byref(cfg), C.byref(handle)))
        finally:
            with self.lock:
                if self.loading_token:
                    self.lib.ortts_cancel_token_free(self.loading_token)
                    self.loading_token = C.c_void_p()
        if cancel is not None and cancel.is_set():
            if handle:
                self.lib.ortts_engine_free(handle)
            raise Cancelled("已取消加载")
        with self.lock:
            self.handle, self.key = handle, key
        self.loads += 1

    def _synthesize_once(self, text, cancel, max_tokens=513, pcm_sink=None, seed=42):
        self._owner()
        if not self.handle or not text.strip() or not 1 <= max_tokens <= 513:
            raise ValueError("请先加载模型并输入文字")
        if cancel.is_set():
            raise Cancelled("已停止")
        req = Request(C.sizeof(Request), text.encode("utf-8"), seed, max_tokens)
        result = C.c_void_p()
        callback_errors = []

        def on_pcm(user, pcm, count, rate):
            try:
                if cancel.is_set():
                    return 1
                if rate != 24000 or not pcm or not 0 < count <= 24000 * 600:
                    raise RuntimeError("运行时返回无效 PCM 块")
                pcm_sink(C.string_at(pcm, count * C.sizeof(C.c_float)), rate)
                return int(cancel.is_set())
            except Exception as exc:
                callback_errors.append(exc)
                return 1

        callback = Callback(on_pcm) if pcm_sink is not None else Callback()
        try:
            status = self.lib.ortts_engine_synthesize(self.handle, C.byref(req), callback, None, C.byref(result))
            if callback_errors:
                raise RuntimeError(f"PCM 回调失败：{callback_errors[0]}") from callback_errors[0]
            self._check(status)
            if cancel.is_set():
                raise Cancelled("已停止，丢弃本次结果")
            count = self.lib.ortts_audio_sample_count(result)
            rate = self.lib.ortts_audio_sample_rate(result)
            ptr = self.lib.ortts_audio_samples(result)
            if not ptr or not 0 < count <= 24000 * 600 or rate != 24000:
                raise RuntimeError("运行时返回无效音频")
            metrics = Metrics()
            self._check(self.lib.ortts_audio_metrics(result, C.byref(metrics)))
            stop_reason = "eos"
            if getattr(self, "has_stop_reason", False):
                stop_reason = STOP_REASON_NAMES.get(int(self.lib.ortts_audio_stop_reason(result)), "unknown")
            reached_eos = (
                bool(self.lib.ortts_audio_reached_eos(result))
                if getattr(self, "has_reached_eos", False)
                else (stop_reason == "eos")
            )
            return Audio(C.string_at(ptr, count * C.sizeof(C.c_float)), rate, metrics.api_ms,
                         metrics.first_pcm_ms, metrics.chunks, metrics.generation_ms,
                         stop_reason, reached_eos)
        finally:
            if result:
                self.lib.ortts_audio_free(result)

    def _merge_chunks(self, items, synth_fn, cancel, pcm_sink=None):
        pause_bytes = b"\x00" * (CHUNK_PAUSE_SAMPLES * C.sizeof(C.c_float))
        pcm_parts, gen_times, parts = [], [], []
        total_api_ms, total_chunks, first_pcm_ms = 0.0, 0, -1.0
        for idx, item in enumerate(items):
            if cancel.is_set():
                raise Cancelled("已停止")
            if idx > 0:
                pcm_parts.append(pause_bytes)
                if pcm_sink is not None:
                    pcm_sink(pause_bytes, 24000)
            part = synth_fn(item)
            parts.append(part)
            pcm_parts.append(part.f32)
            total_api_ms += part.api_ms
            total_chunks += part.chunks
            if idx == 0:
                first_pcm_ms = part.first_pcm_ms
            gen_times.append(part.generation_ms)
        total_gen_ms = sum(gen_times) if all(g >= 0 for g in gen_times) else -1.0
        reached_eos = all(getattr(part, "reached_eos", True) for part in parts)
        stop_reason = "eos" if reached_eos else next(
            (getattr(part, "stop_reason", "unknown") for part in parts if not getattr(part, "reached_eos", True)),
            "unknown",
        )
        return Audio(b"".join(pcm_parts), 24000, total_api_ms, first_pcm_ms, total_chunks, total_gen_ms,
                     stop_reason, reached_eos)

    def _synthesize_chunk_with_recovery(self, chunk, cancel, max_tokens=513, pcm_sink=None, allow_split=True):
        seeds = DEFAULT_SYNTH_SEEDS if allow_split else DEFAULT_SYNTH_SEEDS[:2]
        last_non_eos = None
        best_lenient = None
        for seed in seeds:
            if cancel.is_set():
                raise Cancelled("已停止")
            try:
                audio = self._synthesize_once(chunk, cancel, max_tokens=max_tokens, pcm_sink=pcm_sink, seed=seed)
            except Exception as exc:
                if cancel.is_set() or isinstance(exc, Cancelled) or not is_non_eos_error(exc):
                    raise
                last_non_eos = exc
                continue
            if getattr(audio, "reached_eos", True) or pcm_sink is not None:
                return audio
            if best_lenient is None:
                best_lenient = audio
        if allow_split and len(chunk) > 30:
            sub_chunks = split_text_chunks(chunk, max(20, len(chunk) // 2))
            if len(sub_chunks) >= 2:
                try:
                    sub_audio = self._merge_chunks(
                        sub_chunks,
                        lambda sub: self._synthesize_chunk_with_recovery(
                            sub, cancel, max_tokens=max_tokens, pcm_sink=pcm_sink, allow_split=False
                        ),
                        cancel,
                        pcm_sink=pcm_sink,
                    )
                    if getattr(sub_audio, "reached_eos", True) or best_lenient is None:
                        return sub_audio
                    return best_lenient
                except Exception as exc:
                    if cancel.is_set() or isinstance(exc, Cancelled) or not is_non_eos_error(exc):
                        raise
                    last_non_eos = exc
        if best_lenient is not None:
            return best_lenient
        raise RuntimeError(NON_EOS_USER_MESSAGE) from last_non_eos

    def synthesize(self, text, cancel, max_tokens=513, pcm_sink=None):
        self._owner()
        if not self.handle or not text.strip() or not 1 <= max_tokens <= 513:
            raise ValueError("请先加载模型并输入文字")
        chunks = split_text_chunks(text)
        if len(chunks) <= 1:
            return self._synthesize_chunk_with_recovery(chunks[0], cancel, max_tokens=max_tokens, pcm_sink=pcm_sink)
        return self._merge_chunks(
            chunks,
            lambda chunk: self._synthesize_chunk_with_recovery(chunk, cancel, max_tokens=max_tokens, pcm_sink=pcm_sink),
            cancel,
            pcm_sink=pcm_sink,
        )

    def speaker_dimension(self):
        self._owner()
        if not self.handle or not getattr(self, "supports_clone", False):
            raise RuntimeError("当前运行时不支持音色克隆，请更新 ortts-engine >= v0.5.0")
        dim = self.lib.ortts_engine_speaker_dimension(self.handle)
        if dim not in (1024, 2048):
            raise RuntimeError(f"异常音色维度：{dim}")
        return int(dim)

    def clone_speaker_wav(self, wav_path, output_f32=None, activate=True):
        self._owner()
        if not self.handle or not getattr(self, "supports_clone", False):
            raise RuntimeError("当前运行时不支持音色克隆，请更新 ortts-engine >= v0.5.0")
        wav_bytes = os.fsencode(Path(wav_path).resolve())
        out_path = Path(output_f32).resolve() if output_f32 else None
        out_bytes = os.fsencode(out_path) if out_path else None
        self._check(self.lib.ortts_engine_clone_speaker_wav(self.handle, wav_bytes, out_bytes, int(bool(activate))))
        if activate and self.key is not None:
            voice_key = str(out_path) if out_path else "__cloned_memory__"
            with self.lock:
                self.key = (self.key[0], self.key[1], self.key[2], voice_key, self.key[4], self.key[5])

    def clone_speaker_pcm(self, pcm_f32_bytes, sample_rate, channels=1, output_f32=None, activate=True):
        self._owner()
        if not self.handle or not getattr(self, "supports_clone", False):
            raise RuntimeError("当前运行时不支持音色克隆，请更新 ortts-engine >= v0.5.0")
        if channels not in (1, 2) or not pcm_f32_bytes or len(pcm_f32_bytes) % (4 * channels) != 0:
            raise ValueError("参考 PCM 数据必须是 1 或 2 声道的 F32 数组")
        frames = len(pcm_f32_bytes) // (4 * channels)
        buf = (C.c_float * (frames * channels)).from_buffer_copy(pcm_f32_bytes)
        out_path = Path(output_f32).resolve() if output_f32 else None
        out_bytes = os.fsencode(out_path) if out_path else None
        self._check(self.lib.ortts_engine_clone_speaker(self.handle, buf, frames, int(sample_rate), int(channels), out_bytes, int(bool(activate))))
        if activate and self.key is not None:
            voice_key = str(out_path) if out_path else "__cloned_memory__"
            with self.lock:
                self.key = (self.key[0], self.key[1], self.key[2], voice_key, self.key[4], self.key[5])

    def cancel(self):
        # Only cross-thread operation; lock excludes free/replacement, not inference.
        with self.lock:
            if self.loading_token:
                self.lib.ortts_cancel_token_request(self.loading_token)
            if self.handle:
                self.lib.ortts_engine_cancel(self.handle)

    def close(self):
        self._owner()
        with self.lock:
            if self.handle:
                self.lib.ortts_engine_free(self.handle)
                self.handle = C.c_void_p()
            self.key = None
