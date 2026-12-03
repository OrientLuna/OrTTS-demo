#!/usr/bin/env python3
"""Build an onedir .app on Apple Silicon. No model weights are bundled."""
from pathlib import Path
import argparse
from datetime import datetime, timezone
import hashlib
import json
import importlib.metadata
import os
import platform
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]


def git_metadata(root):
    """Report actual repository state, including untracked but not ignored files."""
    def git(*args):
        return subprocess.check_output(["git", *args], cwd=root)

    def count_paths(*args):
        return len([p for p in git(*args).split(b"\0") if p])

    staged = count_paths("diff", "--cached", "--name-only", "-z", "--no-renames")
    unstaged = count_paths("diff", "--name-only", "-z", "--no-renames")
    untracked = count_paths("ls-files", "--others", "--exclude-standard", "-z")
    return {"git_head": git("rev-parse", "HEAD").decode().strip(),
            "working_tree": {"dirty": bool(staged or unstaged or untracked),
                             "staged_files": staged, "unstaged_files": unstaged,
                             "untracked_files": untracked,
                             "scope": "repository-wide; ignored files excluded"}}


def host_licenses():
    """Collect actual interpreter dependency licenses from local package receipts."""
    destination = ROOT / "local/desktop-host-licenses"
    destination.mkdir(parents=True, exist_ok=True)
    wanted = {"python", "tk", "libffi", "libzlib", "bzip2", "xz", "openssl", "libexpat"}
    found = {}
    for path in (Path(sys.base_prefix) / "conda-meta").glob("*.json"):
        record = json.loads(path.read_text())
        name = record["name"]
        if name not in wanted:
            continue
        source = Path(record["link"]["source"]) / "info/licenses"
        if not source.is_dir() or not any(p.is_file() for p in source.rglob("*")):
            raise SystemExit(f"Missing host component license: {source}")
        shutil.copytree(source, destination / name, dirs_exist_ok=True)
        found[name] = record["version"]
    if set(found) != wanted:
        override = os.environ.get("ORTTS_HOST_LICENSES")
        if not override or not Path(override).is_dir():
            raise SystemExit("Non-Conda interpreter: set ORTTS_HOST_LICENSES to its Python/Tcl/Tk and native dependency license directory")
        shutil.copytree(override, destination / "interpreter", dirs_exist_ok=True)
    dist = importlib.metadata.distribution("pyinstaller")
    for item in dist.files or []:
        if "/licenses/" in str(item) and dist.locate_file(item).is_file():
            target = destination / "pyinstaller" / Path(str(item).split("/licenses/", 1)[1])
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(dist.locate_file(item), target)
    return destination, found


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--engine-build", type=Path, default=ROOT / "build/pc-engine-macos")
    parser.add_argument("--dist-dir", type=Path, default=ROOT / "dist/macos-arm64")
    parser.add_argument("--espeak-prefix", type=Path, default=Path("/opt/homebrew"))
    args = parser.parse_args()
    if sys.platform != "darwin" or platform.machine() != "arm64":
        raise SystemExit("This recipe must run on an Apple Silicon Mac")
    source_state = git_metadata(ROOT)
    engine_build = args.engine_build.resolve()
    dist_dir = args.dist_dir.resolve()
    library = engine_build / "install/lib/libortts.dylib"
    receipt = json.loads((engine_build / "ENGINE_BUILD_RECEIPT.json").read_text())
    if receipt["target"] != "macos-arm64" or receipt["cpu_profile"] not in ("arm64-baseline", "arm64-dotprod", "arm64-i8mm") or receipt["status"] not in ("BUILT_NOT_TARGET_TESTED", "TARGET_TESTED"):
        raise SystemExit("Build the macos-arm64 runtime first")
    native_libraries = [library]
    if receipt.get("sherpa_asr"):
        native_libraries += [library.parent / name for name in ("libsherpa-onnx-c-api.dylib", "libonnxruntime.dylib")]
    allowed = {"@rpath/" + p.name for p in native_libraries}
    deps = subprocess.check_output(["otool", "-L", str(library)], text=True)
    for line in deps.splitlines()[1:]:
        path = line.strip().split(" (", 1)[0]
        if not path.startswith(("/usr/lib/", "/System/Library/")) and path not in allowed:
            raise SystemExit(f"Unbundled native dependency: {path}")
    license_dir, host_components = host_licenses()
    speech_enabled = bool(receipt.get("speech", True))
    espeak = args.espeak_prefix / "lib/libespeak-ng.dylib"
    espeak_data = args.espeak_prefix / "share/espeak-ng-data"
    has_espeak = espeak.is_file() and espeak_data.is_dir()
    if speech_enabled and not has_espeak:
        raise SystemExit("Provide local eSpeak NG library/data using --espeak-prefix")
    pcaudio = args.espeak_prefix / "opt/pcaudiolib/COPYING"
    if has_espeak and pcaudio.exists():
        shutil.copyfile(pcaudio, license_dir / "pcaudiolib-COPYING")
    binary_args = []
    for binary in [*native_libraries, *([espeak] if has_espeak else [])]:
        binary_args += ["--add-binary", f"{binary}:native"]
    data_args = [
        "--add-data", f"{ROOT / 'runtime/models'}:runtime/models",
        "--add-data", f"{ROOT / 'assets/brand/ortts-icon.png'}:assets/brand",
        "--add-data", f"{ROOT / 'LICENSE'}:licenses",
        "--add-data", f"{ROOT / 'NOTICE.md'}:licenses",
        "--add-data", f"{ROOT / 'licenses'}:licenses/components",
        "--add-data", f"{license_dir}:licenses/desktop-host",
    ]
    if has_espeak:
        data_args += ["--add-data", f"{espeak_data}:espeak-ng-data"]
    subprocess.run([sys.executable, "-m", "PyInstaller", "--noconfirm", "--onedir", "--windowed",
                    "--name", "OrTTS", "--osx-bundle-identifier", "com.orient.ortts.desktop",
                    "--target-architecture", "arm64", "--icon", str(ROOT / "assets/brand/ortts.icns"),
                    "--paths", str(ROOT), *binary_args, *data_args,
                    "--distpath", str(dist_dir),
                    "--workpath", str(ROOT / "build/desktop-pyinstaller"),
                    "--specpath", str(ROOT / "local"), str(ROOT / "desktop/app.py")], check=True)
    app = dist_dir / "OrTTS.app"
    import plistlib
    plist_path = app / "Contents/Info.plist"
    with plist_path.open("rb") as f:
        plist = plistlib.load(f)
    plist.update(LSMinimumSystemVersion="13.3", CFBundleShortVersionString="0.5.1", CFBundleVersion="2026120302",
                 NSHighResolutionCapable=True,
                 NSMicrophoneUsageDescription="OrTTS 需要访问麦克风以录制参考音频用于本地音色克隆。")
    with plist_path.open("wb") as f:
        plistlib.dump(plist, f)
    # PyInstaller already collects @rpath dependencies into Contents/Frameworks/;
    # drop duplicate copies from Contents/Frameworks/native/ before signing.
    frameworks_dir = app / "Contents/Frameworks"
    native_dir = frameworks_dir / "native"
    for extra in native_libraries[1:]:
        dup = native_dir / extra.name
        if dup.is_file() and (frameworks_dir / extra.name).is_file():
            dup.unlink()
    # Only ad-hoc signing: no developer certificate or notarization is implied.
    subprocess.run(["codesign", "--force", "--deep", "--sign", "-", str(app)], check=True)
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app)], check=True)
    native = app / "Contents/Frameworks/native/libortts.dylib"
    # Scan every bundled Mach-O, not just OrTTS: Python/Tcl/Tk must also be portable.
    macho_count = 0
    for path in app.rglob("*"):
        if not path.is_file() or path.is_symlink():
            continue
        with path.open("rb") as f:
            magic = f.read(4)
        if magic not in (b"\xcf\xfa\xed\xfe", b"\xca\xfe\xba\xbe"):
            continue
        macho_count += 1
        output = subprocess.check_output(["otool", "-L", str(path)], text=True)
        for line in output.splitlines()[1:]:
            dependency = line.strip().split(" (", 1)[0]
            if dependency.startswith("/") and not dependency.startswith(("/usr/lib/", "/System/Library/")):
                raise SystemExit(f"Nonportable dependency in {path}: {dependency}")
    info = {"schema_version": 1, "generated_at_utc": datetime.now(timezone.utc).isoformat(),
            "app": str(app.relative_to(ROOT)) if app.is_relative_to(ROOT) else str(app), "architecture": "arm64", "cpu_profile": "arm64-baseline",
            **source_state,
            "python_version": platform.python_version(),
            "pyinstaller_version": importlib.metadata.version("pyinstaller"),
            "runtime_sha256": hashlib.sha256(library.read_bytes()).hexdigest(),
            "bundled_runtime_sha256": hashlib.sha256(native.read_bytes()).hexdigest(),
            "desktop_source_sha256": {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest()
                                       for p in sorted((ROOT / "desktop").rglob("*")) if p.is_file() and p.suffix in (".py", ".txt", ".md")},
            "dependency_audit_macho_files": macho_count,
            "host_components": host_components,
            "native_build_receipt": receipt, "models_included": False,
            "signing": "ad-hoc; not notarized", "build_host": platform.platform(),
            "app_bytes": sum(p.stat().st_size for p in app.rglob("*") if p.is_file() and not p.is_symlink())}
    (app.parent / "BUILD_INFO.json").write_text(json.dumps(info, indent=2) + "\n")
    print(app)


if __name__ == "__main__":
    main()
