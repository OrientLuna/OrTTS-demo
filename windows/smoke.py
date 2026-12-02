"""Opt-in real runtime acceptance for Windows. Real weights come from --model only."""
import argparse
import ctypes
import hashlib
import json
from pathlib import Path
import platform
import threading

from desktop.engine import Engine, default_library
from desktop.models import Cancelled, PACKAGES, verify_pack
from desktop.audio import write_wav


def sha256_file(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def save_report(args, report):
    text = json.dumps(report, ensure_ascii=False, indent=2, default=str) + "\n"
    if args.report:
        args.report.parent.mkdir(parents=True, exist_ok=True)
        args.report.write_text(text, encoding="utf-8")
    print(text, flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--library", type=Path)
    parser.add_argument("--model", type=Path, help="完整模型目录；省略时只做库/ABI 检查")
    parser.add_argument("--package", choices=PACKAGES, default="Q4")
    parser.add_argument("--output", type=Path, required=True, help="new or empty directory")
    parser.add_argument("--report", type=Path)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    library = (args.library or default_library()).resolve(strict=True)
    report = {
        "status": "running",
        "platform": platform.platform(),
        "machine": platform.machine(),
        "library": str(library),
        "library_sha256": sha256_file(library),
        "audible_test": "not performed",
        "checks": [],
    }
    engine = None
    try:
        lib = ctypes.CDLL(str(library))
        lib.ortts_abi_version.argtypes, lib.ortts_abi_version.restype = [], ctypes.c_uint32
        assert lib.ortts_abi_version() == 1, "需要 OrTTS ABI1"
        report["checks"].append("abi1_library_loads")
        if hasattr(lib, "ortts_engine_feature_version"):
            lib.ortts_engine_feature_version.argtypes = []
            lib.ortts_engine_feature_version.restype = ctypes.c_uint32
            report["engine_feature_version"] = lib.ortts_engine_feature_version()

        if args.model:
            pack = verify_pack(args.model, args.package)
            report.update(model_revision=PACKAGES[args.package][1], model_sha256=pack.manifest_sha256,
                          bridge_sha256=pack.bridge_sha256, voices=pack.voices)
            report["checks"].append("full_manifest_and_file_verification")
            engine = Engine(library)
            cancel = threading.Event()
            engine.load(pack)
            for name, text in [("zh", "你好，欢迎使用本地语音合成。"),
                               ("en", "Hello, welcome to local speech synthesis.")]:
                audio = engine.synthesize(text, cancel)
                path = args.output / f"{name}.wav"
                write_wav(audio, path)
                assert audio.sample_rate == 24000 and len(audio.f32) > 0
                report[name] = {"path": str(path), "frames": len(audio.f32) // 4,
                                "sample_rate": audio.sample_rate}
            report["checks"].append("zh_en_f32_pcm16_wav")
            assert engine.loads == 1
            engine.close()
            engine.load(pack, voice=pack.voices[-1])
            assert engine.loads == 2
            write_wav(engine.synthesize("模型已重新加载。", cancel), args.output / "reload.wav")
            report["checks"].append("release_reload_other_voice")
            timer = threading.Timer(0.2, lambda: (cancel.set(), engine.cancel()))
            timer.start()
            try:
                try:
                    engine.synthesize("这是一段用于验证安全停止的测试文字。", cancel)
                    raise AssertionError("Cancellation did not discard the result")
                except Cancelled:
                    report["checks"].append("cross_thread_offline_cancel")
            finally:
                timer.join()
            cancel.clear()
            write_wav(engine.synthesize("停止后可以继续合成。", cancel),
                      args.output / "after-cancel.wav")
            report["checks"].append("synthesis_after_cancel")
        report["status"] = "passed"
    except Exception as exc:
        report.update(status="failed", error=str(exc))
        raise
    finally:
        if engine:
            engine.close()
        save_report(args, report)


if __name__ == "__main__":
    main()
