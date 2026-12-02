<p align="center"><img src="assets/brand/ortts-icon.png" width="128" alt="OrTTS Three-Color Speech Blocks" /></p>

<p align="center"><a href="README.md">简体中文</a> | <b>English</b></p>

# OrTTS-demo

**On-device speech synthesis and recognition demo with an embeddable runtime for OrTTS — all models run completely offline on-device.**

`v0.5.0` runs on the lightweight standalone **`ortts-engine`**, focusing on first-party **OrTTS** speech synthesis (`0.6B S15 / G4 / P5` tiers plus `1.7B` compatibility), zero-shot voice cloning with `.f32` export, bilingual CN/EN UI, concurrent multi-handle inference, and task-level cooperative cancellation.  
Open-source third-party TTS / ASR models (Kokoro, PocketTTS, Piper, Kitten, SenseVoice, Moonshine, and Paraformer) were integrated and available in [v0.4.4-fix.1](https://github.com/OrientLuna/OrTTS-demo/releases/tag/v0.4.4-fix.1); they are temporarily disabled in `v0.5.0` (`ORTTS_WITH_SPEECH=0`) during the `ortts-engine` migration and will be restored incrementally as modular plugins (see [Supported Models & Backends](#supported-models--backends)).

## Downloads & Quick Start

**[Download Latest Release](https://github.com/OrientLuna/OrTTS-demo/releases/latest)** · [All Releases & Previews](https://github.com/OrientLuna/OrTTS-demo/releases)

| Platform | Current `v0.5.0` Support & Release Assets | Guide |
|---|---|---|
| Android ARM64 | First-party OrTTS streaming synthesis (`S15 / G4 / P5`), zero-shot voice cloning (audio import or 4s recording + `.f32` export), model download & ZIP import, bilingual CN/EN UI; ships `OrTTS-android-arm64.apk` | [Android Quick Start](#android-quick-start) |
| iOS ARM64 | Swift / UIKit Demo (OrTTS streaming playback, voice cloning via import/recording + `.f32` export, model download & folder import, bilingual CN/EN UI); build & sign with `ortts-engine-v0.5.0-ios-xcframework` | [iOS Guide](apple/README.md) |
| macOS Apple Silicon | Desktop GUI (unified iOS-style theme), voice cloning & `.f32` export, resumable downloads, live RTF display, bilingual CN/EN UI; ships signed & notarized `OrTTS-macos-arm64.dmg` | [Desktop Guide](desktop/README.md) |
| Linux x86_64 | Desktop GUI (shared macOS theme), ALSA streaming playback, voice cloning & `.f32` export, live RTF display, bilingual CN/EN UI; ships `OrTTS-linux-x86_64.tar.gz` | [Linux Desktop](linux/README.md) |
| Windows x64 | Standalone one-file GUI (PyInstaller), portable bundle & offline CLI (`ortts-tts.exe` + self-contained `ortts.dll`), WinMM streaming playback, ggml threadpool acceleration & voice cloning; ships `.exe` / `-portable.zip` / `-CLI.zip` | [Windows Desktop](windows/README_EN.md) |

### Android Quick Start

1. Download and install `OrTTS-android-arm64.apk` from [Latest Release](https://github.com/OrientLuna/OrTTS-demo/releases/latest).
2. Choose a model inside the app and obtain weights via online download or local folder / ZIP import.
3. Enter text to synthesize with streaming playback and instant stop; with `v0.5.0` weights, you can also import reference audio or record 4s to clone a voice to `.f32` (for third-party TTS / ASR models, use [v0.4.4-fix.1](https://github.com/OrientLuna/OrTTS-demo/releases/tag/v0.4.4-fix.1)).

### macOS / Linux / Windows Quick Start

- **macOS**: Download the signed and Apple-notarized `OrTTS-macos-arm64.dmg` from [Latest Release](https://github.com/OrientLuna/OrTTS-demo/releases/latest) and drag `OrTTS.app` to Applications (or build locally). Recommended default is **0.6B · Balanced S15** (`S15 / G4 / P5`), with resumable downloads, local folder import, zero-shot voice cloning, live RTF display, and CN/EN toggle.
- **Linux**: Download `OrTTS-linux-x86_64.tar.gz` from [Latest Release](https://github.com/OrientLuna/OrTTS-demo/releases/latest) and run `./ortts` (or build per the [Linux Desktop Guide](linux/README.md) and run `python3 -m linux.app`) with ALSA streaming playback.
- **Windows x64**: Download `OrTTS-windows-x64.exe` (standalone GUI), `OrTTS-windows-x64-portable.zip`, or `OrTTS-windows-x64-CLI.zip` from [Latest Release](https://github.com/OrientLuna/OrTTS-demo/releases/latest); requires an AVX2 CPU, uses WinMM streaming playback and ggml persistent threadpool (see [Windows Desktop Guide](windows/README_EN.md)).

## Supported Models & Backends

### OrTTS First-Party Models (`v0.5.0` Three Tiers)

| Package | Variant | Notes |
|---|---|---|
| 0.6B · Balanced S15 (`v0.5`) | P3 | **Recommended Default**: QAT Q4 + 3-layer distillation + realigned bridge; 4.29× speedup on SM8475 with optimal quality/speed balance |
| 0.6B · Fast G4 (`v0.5`) | P3 | **4-round geometric grouping** (`1/2/4/8`); SM8475 warm RTF `0.308` (7.44× speedup); requires `ortts-engine >= v0.5.0` |
| 0.6B · High-Fidelity P5 (`v0.5`) | P5 | Retains native 5-layer residual predictor + QAT Q4 & realigned bridge for maximum naturalness and timbre fidelity |
| 0.6B · Q4 / Q8 (`v0.3.1` compat) | P3 / P5 | Legacy compatibility tiers |
| 1.7B · Q8 (Enhanced) | P3 / P5 | Optional mobile tier |

Preset voices (`Female 1` / `Female 2` / `Male 1` / `Male 2`) ship inside each model pack, and `v0.5.0` packs also include speaker encoder weights for zero-shot voice cloning (`speaker_encoder` x-vector extraction to custom `.f32` speaker files). Model weights and technical reports: [0.6B (`v0.5.0`)](https://modelscope.cn/models/OrientLuna/OrTTS-Qwen3-LFM-0.6B) · [1.7B](https://modelscope.cn/models/OrientLuna/OrTTS-Qwen3-LFM-1.7B). See [Model Assets](docs/MODEL_ASSETS.md) and [Own Model Catalog](docs/OWN_MODEL_CATALOG.md) for preparation details.

> **Open-Source Build Note (Prebuilt Engine Policy)**: The underlying `ortts-engine` source is currently kept private. When building the desktop CLI, Android APK, iOS App, or Rust SDK from public source on macOS / Android / iOS / Linux, download the matching `ortts-engine-v0.5.0-*.tar.gz` package from [GitHub Releases](https://github.com/OrientLuna/OrTTS-demo/releases) and link via `-DORTTS_ENGINE_PREFIX=<engine-dir>` (`build.py --engine-dir` / `build_android.py --engine-dir` / Rust `ORTTS_LIB_DIR` & `ORTTS_FRAMEWORK_DIR`). **A standalone `ortts-engine` CMake SDK package is not yet published for Windows x64**; Windows currently ships runtime `ortts.dll` and `ortts-tts.exe` inside `OrTTS-windows-x64-CLI.zip`.

### Other TTS / ASR Backends (Available in `v0.4.4-fix.1`, Disabled in `v0.5.0`)

> **Architecture Transition Note (`v0.5.0` & Planned Restoration)**: All third-party TTS and ASR backends listed below were integrated and available in **`v0.4.4-fix.1` and earlier releases** (built on the legacy monolithic `audio.cpp` + `sherpa-onnx` runtime). Starting in **`v0.5.0`**, the core runtime migrated to the standalone lightweight **`ortts-engine`** (`ORTTS_WITH_SPEECH=0` by default to focus on first-party OrTTS synthesis & voice cloning while removing heavy `audio.cpp` / `sentencepiece` dependencies). As a result, the "Other TTS / ASR" tabs are temporarily disabled in `v0.5.0` release builds and will be restored incrementally as modular plugins on top of the new engine. If you need those third-party backends immediately, use [v0.4.4-fix.1 Release](https://github.com/OrientLuna/OrTTS-demo/releases/tag/v0.4.4-fix.1).

| Task | Backends | Platforms (`v0.4.4-fix.1`) |
|---|---|---|
| TTS | Kokoro, PocketTTS, Piper, Kitten | Android / iOS / Desktop (macOS, Linux) |
| TTS | MOSS-TTS-Nano | Android |
| TTS | ZipVoice | C / Rust SDK |
| ASR | SenseVoice (ZH/EN offline & built-in segmented streaming) | Android / iOS / Desktop |
| ASR | Moonshine (EN incremental streaming) | Android / iOS / Desktop |
| ASR | Paraformer (ZH/EN experimental streaming, Sherpa) | Android / iOS / Desktop |

## Roadmap

- [x] Android / iOS local speech demo, model download & import, multi-model TTS / ASR integration (`v0.4.x`).
- [x] `v0.5.0` cross-platform zero-shot voice cloning & `.f32` export, `S15 / G4 / P5` model tiers, bilingual CN/EN UI, and live desktop RTF readout.
- [x] Shared macOS / Linux / Windows desktop UI (iOS-aligned theme), resumable downloads, and local model asset reuse.
- [x] Task-level cooperative cancellation and concurrent inference across `ggml` / Sherpa runtimes.
- [x] Incremental SDK runtime capabilities: hot speaker switching (file path / in-memory vector), request-level `speed`, structured capability discovery & `runtime.json` contract, SenseVoice segmented streaming, `ORTTS_EMBED_DEV_RPATH=1`, and high-level voice cloning + `.f32` export APIs.
- [x] macOS `Developer ID` signed, notarized, and stapled DMG release.
- [x] Windows x64 native runtime (self-contained `ortts.dll`), ggml threadpool optimization, offline CLI (`ortts-tts.exe`), standalone PyInstaller GUI (`OrTTS-windows-x64.exe`), and portable bundle.
- [ ] Incrementally restore third-party TTS (Kokoro / PocketTTS / Piper / Kitten / MOSS-TTS-Nano / ZipVoice) and multi-model ASR (SenseVoice / Moonshine / Paraformer) as modular plugins on the standalone `ortts-engine`.
- [ ] Windows Authenticode signing, MSI installer, standalone Windows `ortts-engine` CMake SDK package, and Windows ARM64 builds.
- [ ] Universal Linux distribution packages (AppImage / `.deb`).
- [ ] Apple Core ML / Metal, Qualcomm QNN hardware acceleration roadmap.

## Documentation

- [Build & Dev Setup](docs/BUILD.md)
- [Desktop Guide (macOS / Linux)](desktop/README.md) · [Linux Guide](linux/README.md) · [Windows Guide](windows/README_EN.md)
- [Apple (iOS / macOS CLI) Guide](apple/README.md) · [Mobile Speech Demo](docs/MOBILE_SPEECH_DEMO.md)
- [C ABI Integration](runtime/README.md) · [Rust SDK](runtime/rust/README.md) · [Speech SDK](runtime/SPEECH.md) · [Incremental SDK Notes](docs/development/sdk-incremental-requirements-2026-11-27.md)
- [Model Assets](docs/MODEL_ASSETS.md) · [CPU Profiles](docs/CPU_PROFILES.md) · [Full Docs Index](docs/README.md)

## Acknowledgements & License

Extended demos (`v0.4.x` / third-party speech builds) bundle eSpeak NG G2P; see [NOTICE.md](NOTICE.md) and [Mobile G2P & Distribution](docs/MOBILE_G2P.md) for component attributions and licenses.
`v0.5.0` core inference runs on standalone `ortts-engine` and [ggml](https://github.com/ggml-org/ggml), while third-party speech backends and legacy unified builds are based on [audio.cpp](https://github.com/0xShug0/audio.cpp) and [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx), with gratitude to Qwen3-TTS, Liquid AI, speech.cpp, Vocos, and the wider open-source community.
