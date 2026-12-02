<p align="center"><img src="assets/brand/ortts-icon.png" width="128" alt="OrTTS Three-Color Speech Blocks" /></p>

<p align="center"><a href="README.md">简体中文</a> | <b>English</b></p>

# OrTTS-demo

**On-device speech synthesis and recognition demo with an embeddable runtime for OrTTS — all models run completely offline on-device.**

In addition to the first-party **OrTTS** speech synthesis models, the project integrates open-source TTS / ASR models including Kokoro, PocketTTS, Piper, Kitten, SenseVoice, Moonshine, and Paraformer (experimental), supporting switching inside the same app, concurrent multi-task/multi-handle inference, and task-level cancellation.

## Downloads & Quick Start

**[Download Latest Release](https://github.com/OrientLuna/OrTTS-demo/releases/latest)** · [All Releases & Previews](https://github.com/OrientLuna/OrTTS-demo/releases)

| Platform | Current Support | Guide |
|---|---|---|
| Android ARM64 | 3-tab APK (OrTTS / Other TTS / ASR), model download & ZIP import, zero-shot voice cloning & `.f32` export, streaming playback, bilingual CN/EN UI | [Android Quick Start](#android-quick-start) |
| iOS ARM64 | UIKit 3-tab Demo (streaming playback, voice cloning via audio import or recording + `.f32` export, ASR recording & file transcription, model download & folder import, bilingual CN/EN UI); self-build & signing required | [iOS Guide](apple/README.md) |
| macOS Apple Silicon | 3-tab desktop GUI (unified iOS-style theme), voice cloning & `.f32` export, bilingual CN/EN UI, resumable downloads & `.app` / DMG packaging | [Desktop Guide](desktop/README.md) |
| Linux | 3-tab desktop GUI (shared theme with macOS), ALSA streaming playback, folder bundle build | [Linux Desktop](linux/README.md) |
| Windows x64 | 3-tab desktop GUI (shared macOS/Linux theme), WinMM stream playback, folder bundle | [Windows desktop](windows/README_EN.md) |

### Android Quick Start

1. Download and install the APK from [Latest Release](https://github.com/OrientLuna/OrTTS-demo/releases/latest).
2. Choose a model inside the app and obtain weights via online download or local folder / ZIP import.
3. Enter text or import/record reference audio to synthesize or transcribe offline (first-party OrTTS models support streaming playback, voice cloning to `.f32`, and instant stop).

### macOS / Linux Quick Start

- **macOS**: Download the signed and notarized DMG from [Latest Release](https://github.com/OrientLuna/OrTTS-demo/releases/latest) and drag it to Applications (or build `OrTTS.app` locally). The app uses a 3-tab layout (**OrTTS / Other TTS / ASR**) with **0.6B S15 / G4 / P5**, resumable downloads, local folder import, and zero-shot voice cloning.
- **Linux**: Assemble the bundle per the [Linux Desktop Guide](linux/README.md) and launch `./ortts` or `python3 -m linux.app` with ALSA streaming playback.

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

> **Open-Source Build Note (Prebuilt Engine Policy)**: The underlying `ortts-engine` source is currently kept private. When building the desktop CLI, Android APK, iOS App, or Rust SDK from public source, download the matching prebuilt engine package from [GitHub Releases](https://github.com/OrientLuna/OrTTS-demo/releases) and link via `-DORTTS_ENGINE_PREFIX=<engine-dir>` (`build.py --engine-dir` / `build_android.py --engine-dir` / Rust `ORTTS_LIB_DIR` & `ORTTS_FRAMEWORK_DIR`).

### Other TTS / ASR Backends

> **Architecture Transition Note (`v0.5.0` & Planned Restoration)**: All third-party TTS and ASR backends listed below were integrated and available in **`v0.4.4-fix.1` and earlier releases** (built on the legacy monolithic `audio.cpp` + `sherpa-onnx` runtime). Starting in **`v0.5.0`**, the core runtime migrated to the standalone lightweight **`ortts-engine`** (`ORTTS_WITH_SPEECH=0` by default to focus on first-party OrTTS synthesis & voice cloning while removing heavy `audio.cpp` / `sentencepiece` dependencies). As a result, the "Other TTS / ASR" tabs are temporarily disabled in `v0.5.0` release builds and will be restored incrementally as modular plugins on top of the new engine. If you need those third-party backends immediately, use [v0.4.4-fix.1 Release](https://github.com/OrientLuna/OrTTS-demo/releases/tag/v0.4.4-fix.1).

| Task | Backends | Platforms |
|---|---|---|
| TTS | Kokoro, PocketTTS, Piper, Kitten | Android / iOS / Desktop (macOS, Linux) |
| TTS | MOSS-TTS-Nano | Android |
| TTS | ZipVoice | C / Rust SDK |
| ASR | SenseVoice (ZH/EN offline & built-in segmented streaming) | Android / iOS / Desktop |
| ASR | Moonshine (EN incremental streaming) | Android / iOS / Desktop |
| ASR | Paraformer (ZH/EN experimental streaming, Sherpa) | Android / iOS / Desktop |

## Roadmap

- [x] Android / iOS local speech demo, model download & import, multi-model TTS / ASR integration.
- [x] Shared macOS / Linux 3-tab desktop UI (iOS-aligned theme), resumable downloads, and local model asset reuse.
- [x] Task-level cooperative cancellation and concurrent inference across `ggml` / Sherpa runtimes.
- [x] Incremental SDK runtime capabilities: hot speaker switching (file path / in-memory vector), request-level `speed`, structured capability discovery & `runtime.json` contract, SenseVoice segmented streaming, `ORTTS_EMBED_DEV_RPATH=1`, and high-level voice cloning + `.f32` export APIs.
- [x] macOS Developer ID signed & notarized DMG release.
- [ ] Incrementally restore third-party TTS (Kokoro / PocketTTS / Piper / Kitten / MOSS-TTS-Nano / ZipVoice) and multi-model ASR (SenseVoice / Moonshine / Paraformer) as modular plugins on the standalone `ortts-engine`.
- [x] Windows x64 native runtime (`ortts.dll`), CLI (`ortts-tts.exe`) and desktop folder bundle (shared UI, WinMM stream playback).
- [ ] Windows standalone GUI executable / installer (PyInstaller / MSI) and ARM64 builds.
- [ ] Universal Linux distribution packages (AppImage / `.deb`).
- [ ] Apple Core ML / Metal, Qualcomm QNN hardware acceleration roadmap.

## Documentation

- [Build & Dev Setup](docs/BUILD.md)
- [Desktop Guide (macOS / Linux)](desktop/README.md) · [Linux Guide](linux/README.md) · [Windows Guide](windows/README_EN.md)
- [Apple (iOS / macOS CLI) Guide](apple/README.md) · [Mobile Speech Demo](docs/MOBILE_SPEECH_DEMO.md)
- [C ABI Integration](runtime/README.md) · [Rust SDK](runtime/rust/README.md) · [Speech SDK](runtime/SPEECH.md) · [Incremental SDK Notes](docs/development/sdk-incremental-requirements-2026-11-27.md)
- [Model Assets](docs/MODEL_ASSETS.md) · [CPU Profiles](docs/CPU_PROFILES.md) · [Full Docs Index](docs/README.md)

## Acknowledgements & License

Extended demos bundle eSpeak NG G2P; see [NOTICE.md](NOTICE.md) and [Mobile G2P & Distribution](docs/MOBILE_G2P.md) for component attributions and licenses.
The runtime is built upon [audio.cpp](https://github.com/0xShug0/audio.cpp), [ggml](https://github.com/ggml-org/ggml), and [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx), with gratitude to Qwen3-TTS, Liquid AI, speech.cpp, Vocos, and the wider open-source community.
