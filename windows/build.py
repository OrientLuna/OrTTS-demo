"""Assemble a local Windows folder bundle; does not rebuild or download the engine."""
import argparse
import ctypes
import hashlib
import json
from pathlib import Path
import platform
import shutil
import struct
import subprocess

PE_MACHINES = {0x8664: "x86_64", 0xAA64: "arm64", 0x14C: "x86"}


def pe_machine(path):
    """Return the PE machine name without requiring dumpbin/objdump."""
    data = Path(path).read_bytes()[:4096]
    if data[:2] != b"MZ":
        raise RuntimeError("不是有效的 PE 文件")
    offset = struct.unpack_from("<I", data, 0x3C)[0]
    if data[offset:offset + 4] != b"PE\0\0":
        raise RuntimeError("缺少 PE 头")
    machine = struct.unpack_from("<H", data, offset + 4)[0]
    return PE_MACHINES.get(machine, f"unknown(0x{machine:04x})")


def imported_dlls(library):
    tool = shutil.which("objdump")
    if not tool:
        for candidate in (r"C:\msys64\mingw64\bin\objdump.exe",
                          r"C:\msys64\ucrt64\bin\objdump.exe"):
            if Path(candidate).is_file():
                tool = candidate
                break
    if not tool:
        return None, "objdump 不可用；未记录 PE 导入表"
    try:
        output = subprocess.check_output([tool, "-p", str(library)], text=True, errors="replace")
    except (OSError, subprocess.CalledProcessError) as exc:
        return None, f"objdump 失败：{exc}"
    names = sorted({line.split()[-1] for line in output.splitlines() if "DLL Name:" in line})
    return names, None


def verify_abi(library):
    lib = ctypes.CDLL(str(library))
    lib.ortts_abi_version.argtypes, lib.ortts_abi_version.restype = [], ctypes.c_uint32
    abi = lib.ortts_abi_version()
    if abi != 1:
        raise RuntimeError(f"不支持的 OrTTS ABI：{abi}（需要 ABI1）")
    feature = None
    if hasattr(lib, "ortts_engine_feature_version"):
        lib.ortts_engine_feature_version.argtypes, lib.ortts_engine_feature_version.restype = [], ctypes.c_uint32
        feature = lib.ortts_engine_feature_version()
    cancel = None
    if hasattr(lib, "ortts_cooperative_cancel_version"):
        lib.ortts_cooperative_cancel_version.argtypes, lib.ortts_cooperative_cancel_version.restype = [], ctypes.c_uint32
        cancel = lib.ortts_cooperative_cancel_version()
    return {"abi_version": abi, "engine_feature_version": feature,
            "cooperative_cancel_version": cancel}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--library", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True, help="new directory, never overwritten")
    args = parser.parse_args()
    source = Path(__file__).resolve().parents[1]
    library = args.library.resolve(strict=True)
    # Collect all evidence before creating the output directory.
    abi = verify_abi(library)
    machine = pe_machine(library)
    if machine != "x86_64":
        raise RuntimeError(f"当前打包脚本按 x64 客户端验证，收到 {machine} DLL")
    dlls, dll_note = imported_dlls(library)
    # A dynamically linked MinGW engine still works when its runtime DLLs ship
    # beside it; refuse to silently produce a bundle that cannot start.
    mingw_runtime = {"libgcc_s_seh-1.dll", "libgcc_s_dw2-1.dll", "libstdc++-6.dll",
                     "libwinpthread-1.dll", "libgomp-1.dll"}
    runtime_sources = {}
    for name in dlls or []:
        if name.lower() not in mingw_runtime:
            continue
        candidate = library.parent / name
        found = candidate if candidate.is_file() else shutil.which(name)
        if not found:
            raise RuntimeError(
                f"引擎 DLL 依赖 {name}，但找不到该文件；请把 MinGW 运行时目录加入 PATH，"
                "或按 docs/BUILD.md 用静态运行时重新构建引擎")
        runtime_sources[name] = Path(found)
    def git(*argv):
        # `-c safe.directory` keeps packaging working on file systems without
        # POSIX ownership metadata (e.g. exFAT/NTFS shares).
        return subprocess.check_output(
            ["git", "-c", f"safe.directory={source}", *argv],
            cwd=source, text=True, stderr=subprocess.DEVNULL).strip()
    try:
        head = git("rev-parse", "HEAD")
        dirty = git("status", "--porcelain")
    except (OSError, subprocess.CalledProcessError):
        head, dirty = None, None
    args.output.mkdir(parents=True, exist_ok=False)
    for package in ("windows", "desktop"):
        target = args.output / package
        target.mkdir()
        # No caches, build products, weights or other platform launchers.
        for path in (source / package).glob("*.py"):
            shutil.copy2(path, target / path.name)
    brand = args.output / "assets/brand"
    brand.mkdir(parents=True)
    shutil.copy2(source / "assets/brand/ortts-icon.png", brand)
    native = args.output / "native"
    native.mkdir()
    shutil.copy2(library, native / "ortts.dll")
    for name, path in runtime_sources.items():
        shutil.copy2(path, native / name)
    for manifest in (library.parent / "runtime.json", library.parent.parent / "runtime.json"):
        if manifest.is_file():
            shutil.copy2(manifest, native / "runtime.json")
            break
    shutil.copy2(source / "windows/README.md", args.output / "README.md")
    for path in (source / "LICENSE", source / "NOTICE.md"):
        if path.is_file():
            shutil.copy2(path, args.output / path.name)
    launcher = args.output / "ortts.bat"
    launcher.write_text(
        "@echo off\r\n"
        "setlocal\r\n"
        "cd /d \"%~dp0\"\r\n"
        "set PYTHONDONTWRITEBYTECODE=1\r\n"
        "python -m windows.app --library \"%~dp0native\\ortts.dll\" %*\r\n"
    )
    report = {
        "source_head": head,
        "uncommitted_source": None if dirty is None else bool(dirty),
        "source_state": "unavailable" if head is None else ("dirty" if dirty else "clean"),
        "platform": platform.platform(),
        "architecture": platform.machine(),
        "native_abi": abi,
        "native_pe_machine": machine,
        "native_imports": dlls,
        "native_imports_note": dll_note,
        "bundled_runtime_dlls": sorted(runtime_sources),
        "python_required": ">=3.10 with tkinter",
        "audio_required": "WinMM waveOut (system); no extra runtime installed",
        "isa": "inherited from supplied engine; this script does not change CPU features",
        "files": {str(p.relative_to(args.output)): hashlib.sha256(p.read_bytes()).hexdigest()
                  for p in args.output.rglob("*") if p.is_file()},
    }
    (args.output / "BUILD.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
    print(args.output / "ortts.bat")


if __name__ == "__main__":
    main()
