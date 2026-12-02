# OrTTS Windows Desktop Demo

Shares the three-tab UI and theme with the macOS / Linux desktop builds. On Windows x64 the
self-developed OrTTS model synthesizes locally and streams PCM through WinMM `waveOut`; whole-WAV
replay uses the system `winsound` module, so no extra audio runtime is installed. Model weights are
not bundled.

## Prerequisites

- Windows 10 / 11 x64.
- Python 3.10+ with Tkinter (the python.org installer includes Tcl/Tk).
- To build the native runtime: MinGW-w64 GCC 16, CMake 3.22+ and Ninja. The simplest setup is the
  MSYS2 `mingw64` environment:

```sh
pacman -S --needed mingw-w64-x86_64-gcc mingw-w64-x86_64-cmake mingw-w64-x86_64-ninja
```

Building and packaging need neither administrator rights nor downloaded SDKs/models.

## Build the runtime (ortts.dll)

From the repository root, in an MSYS2 **MinGW64** shell:

```sh
python tools/build_engine.py --target windows-x86_64 --profile x86_64-avx2 \
  --engine-source /d/path/to/OrTTS-engine \
  --out build/pc-engine-windows --jobs 8
```

The artifact is `build/pc-engine-windows/install/lib/ortts.dll`; `runtime.json` next to it records the
ABI and capability contract. A prebuilt Windows engine can be inherited instead:

```sh
python tools/build_engine.py --target windows-x86_64 --profile x86_64-avx2 \
  --engine-dir /path/to/ortts-engine/build/windows-x86_64-x86_64-avx2 \
  --out build/pc-engine-windows --jobs 8
```

`x86_64-baseline` targets CPUs without AVX2; `x86_64-avx2` requires AVX2/FMA/F16C.


## Build the CLI (ortts-tts.exe)

```sh
python tools/build.py --platform windows-x86_64 --profile x86_64-avx2   --engine-dir build/pc-engine-windows   --engine-source /d/path/to/OrTTS-engine   --out build/windows-cli --jobs 8
```

The result is `build/windows-cli/ortts-tts.exe`; `ortts.dll` is copied next to it after the
build. Run `ortts-tts.exe --help` for the offline whole-sentence options (model assets are still
supplied externally).

## Run

**Source checkout**

```bat
python -m windows.app --library build\pc-engine-windows\install\lib\ortts.dll
```

**Folder bundle**

```bat
python -m windows.build --library build\pc-engine-windows\install\lib\ortts.dll --output D:\OrTTS-Windows
D:\OrTTS-Windows\ortts.bat
```

The bundle contains the launcher, Python sources, brand art and `native\ortts.dll`; it relies on the
system Python 3.10+ with Tkinter. The output directory must not exist. `BUILD.json` records the DLL's
PE machine, ABI version, imports and per-file SHA256.

## Notes

1. The default package is **0.6B Balanced S15**; download it in-app or import a complete model
   directory. Interrupted downloads resume when the same directory is selected again. ASCII-only
   model paths are the safest choice.
2. The own model streams while synthesizing and stops at a cooperative checkpoint; the loaded model
   stays resident for the next request.
3. Use `--audio-device N` to select a WinMM `waveOut` device index (system mapper by default). Audio
   failures never block saving the WAV.
4. Settings and generated audio live under `%LOCALAPPDATA%\OrTTS Desktop\` (`outputs\` holds WAVs);
   override with `--state-dir`.
5. CPU threads default to 4. Windows builds use ggml's persistent threadpool instead of MinGW
   OpenMP; S15 on an i7-13700H measures RTF ~0.52, on par with the Linux build on the same machine.
   If it is much slower, make sure the loaded `ortts.dll` is the current build.
6. The engine is built with `ORTTS_WITH_SPEECH=0`, matching the v0.5.0 macOS / Linux builds, so the
   third-party TTS / ASR tabs stay hidden for now.

See the [developer notes](AGENT_README.md) for build, acceptance and validation boundaries.

## Troubleshooting

- **Missing `libstdc++-6.dll` / `libgcc_s_seh-1.dll`**: the engine or CLI was built with the
  dynamic MinGW runtime. Rebuild `ortts.dll` and `ortts-tts.exe` with the commands above (the CMake
  configuration links libgcc / libstdc++ / libgomp statically), or temporarily add
  `C:\msys64\mingw64\bin` to `PATH`. Builds from 2026-12-02 import only KERNEL32 / msvcrt and
  other system DLLs.
