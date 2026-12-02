<p align="center"><img src="assets/brand/ortts-icon.png" width="128" alt="OrTTS 三色语音积木" /></p>

<p align="center"><b>简体中文</b> | <a href="README_EN.md">English</a></p>

# OrTTS-demo

**OrTTS 的端侧语音合成与识别 Demo 及可嵌入运行时，所有模型均在设备本地离线运行。**

`v0.5.0` 基于轻量独立的 **`ortts-engine`** 聚焦自研 **OrTTS** 语音合成（`0.6B S15 / G4 / P5` 三档模型及 `1.7B` 兼容档）、零样本音色克隆与 `.f32` 导出、中英双语界面，并支持多句柄并发推理与任务级协作式取消。  
开源第三方 TTS / ASR 模型（Kokoro、PocketTTS、Piper、Kitten、SenseVoice、Moonshine 与 Paraformer 等）已在 [v0.4.4-fix.1](https://github.com/OrientLuna/OrTTS-demo/releases/tag/v0.4.4-fix.1) 中集成可用；`v0.5.0` 架构切换期间默认暂未启用（`ORTTS_WITH_SPEECH=0`），后续将在新底座上以模块化形式逐步恢复，详见[模型与后端支持](#模型与后端支持)。

## 下载与快速开始

**[下载最新发布版本（Latest Release）](https://github.com/OrientLuna/OrTTS-demo/releases/latest)** · [全部版本与预览包](https://github.com/OrientLuna/OrTTS-demo/releases)

| 平台 | 当前 `v0.5.0` 支持与发布产物 | 使用说明 |
|---|---|---|
| Android ARM64 | 自研 OrTTS 流式合成（S15 / G4 / P5）、零样本音色克隆（导入/录音 4 秒与 `.f32` 导出）、模型下载与 ZIP 导入、中英双语界面；提供 `OrTTS-android-arm64.apk` | [Android 快速开始](#android-快速开始) |
| iOS ARM64 | Swift / UIKit Demo（OrTTS 流式播放、导入/录音音色克隆与 `.f32` 导出、模型下载与导入、中英双语界面）；需基于 `ortts-engine-v0.5.0-ios-xcframework` 自行构建签名 | [iOS 使用](apple/README.md) |
| macOS Apple Silicon | 桌面 GUI（统一 iOS 风格主题）、音色克隆与 `.f32` 导出、断点续传下载、实时 RTF 展示与双语界面；提供已签名公证 `OrTTS-macos-arm64.dmg` | [桌面版说明](desktop/README.md) |
| Linux x86_64 | 桌面 GUI（与 macOS 共用主题）、ALSA 边合成边播放、音色克隆与 `.f32` 导出、实时 RTF 展示与双语界面；提供 `OrTTS-linux-x86_64.tar.gz` | [Linux 桌面版](linux/README.md) |
| Windows x64 | 单文件 GUI（PyInstaller）、便携包与离线整句 CLI（`ortts-tts.exe` + 自包含 `ortts.dll`）、WinMM 边合成边播放、ggml 线程池加速与音色克隆；提供 `.exe` / `-portable.zip` / `-CLI.zip` | [Windows 桌面版](windows/README.md) |

### Android 快速开始

1. 从 [Latest Release](https://github.com/OrientLuna/OrTTS-demo/releases/latest) 下载 `OrTTS-android-arm64.apk` 并安装。
2. 在应用内选择模型，通过在线下载或导入本地文件夹 / ZIP 获取权重。
3. 输入文本即可离线流式合成并随时停止；使用 `v0.5.0` 权重时还可通过导入参考音频或录音 4 秒克隆音色并导出 `.f32`（如需体验第三方 TTS / ASR，请使用 [v0.4.4-fix.1](https://github.com/OrientLuna/OrTTS-demo/releases/tag/v0.4.4-fix.1)）。

### macOS / Linux / Windows 快速开始

- **macOS**：从 [Latest Release](https://github.com/OrientLuna/OrTTS-demo/releases/latest) 下载已签名并完成 Apple 公证装订的 `OrTTS-macos-arm64.dmg`，拖入「应用程序」使用（或自行构建 `OrTTS.app`）。默认推荐 **0.6B · 均衡版 S15**（支持 S15 / G4 / P5 三档）、断点续传下载、本地目录导入、零样本音色克隆、RTF 展示与中英双语切换。
- **Linux**：从 [Latest Release](https://github.com/OrientLuna/OrTTS-demo/releases/latest) 下载 `OrTTS-linux-x86_64.tar.gz` 解压运行 `./ortts`（或按 [Linux 桌面版说明](linux/README.md) 构建并通过 `python3 -m linux.app` 启动），支持 ALSA 边合成边播放。
- **Windows x64**：从 [Latest Release](https://github.com/OrientLuna/OrTTS-demo/releases/latest) 下载单文件 GUI `OrTTS-windows-x64.exe`（或便携包 `OrTTS-windows-x64-portable.zip`、CLI 包 `OrTTS-windows-x64-CLI.zip`），需 CPU 支持 AVX2，支持 WinMM 流式播放与 ggml 线程池加速，详见 [Windows 桌面版说明](windows/README.md)。

## 模型与后端支持

### OrTTS 自研模型（`v0.5.0` 三档位）

| 模型包 | 推理版本 | 说明 |
|---|---|---|
| 0.6B · 均衡版 S15 (`v0.5`) | P3 | **默认推荐**：QAT Q4 + 3 层蒸馏 + 重对齐桥，SM8475 加速 4.29×，音质与速度最佳平衡 |
| 0.6B · 极速版 G4 (`v0.5`) | P3 | **4 轮几何分组**（`1/2/4/8`），SM8475 热 RTF `0.308`（7.44× 加速） |
| 0.6B · 高保真版 P5 (`v0.5`) | P5 | 保留原生 5 层残余预测器 + QAT Q4 与重对齐桥，追求最高自然度与音色 |
| 0.6B · Q4 / Q8（`v0.3.1` 兼容） | P3 / P5 | 历史兼容档位 |
| 1.7B · Q8（增强） | P3 / P5 | 移动端可选 |

预置音色随模型包提供（女声 1 / 女声 2 / 男声 1 / 男声 2）；`v0.5.0` 模型包同时内置说话人编码器权重（`speaker_encoder`），支持零样本音色克隆并导出为自定义 `.f32` 音色文件。模型与技术报告主仓库：[0.6B (`v0.5.0`)](https://modelscope.cn/models/OrientLuna/OrTTS-Qwen3-LFM-0.6B) · [1.7B](https://modelscope.cn/models/OrientLuna/OrTTS-Qwen3-LFM-1.7B)，资源准备见[模型资产](docs/MODEL_ASSETS.md)与[模型目录](docs/OWN_MODEL_CATALOG.md)。

> **开源构建说明（预编译私有引擎策略）**：底层 `ortts-engine` 当前暂保持私有；公开构建桌面 CLI、Android APK、iOS App 或 Rust SDK 时，请从 [GitHub Releases](https://github.com/OrientLuna/OrTTS-demo/releases) 下载对应平台（macOS / Android / iOS / Linux）的 `ortts-engine-v0.5.0-*.tar.gz` 预编译开发包，并通过 `-DORTTS_ENGINE_PREFIX=<引擎目录>`（`build.py --engine-dir` / `build_android.py --engine-dir` / Rust `ORTTS_LIB_DIR` & `ORTTS_FRAMEWORK_DIR`）直接链接。**Windows x64 暂未提供独立的 `ortts-engine` CMake SDK 开发包**，当前随 `OrTTS-windows-x64-CLI.zip` 提供运行态自包含 `ortts.dll` 与 `ortts-tts.exe`。

### 其他 TTS / ASR 后端（`v0.4.4-fix.1` 可用，`v0.5.0` 暂未启用）

> **版本过渡说明（`v0.5.0` 架构升级与后续恢复计划）**：在 **`v0.4.4-fix.1` 及更早版本**（基于原 `audio.cpp` + `sherpa-onnx` 一体化运行时）中，下述第三方 TTS 与 ASR 后端均已在应用中直接集成可用；从 **`v0.5.0`** 起，项目底层升级切换为轻量独立的 **`ortts-engine`**（当前发布包默认以 `ORTTS_WITH_SPEECH=0` 编译以聚焦自研引擎与音色克隆，同时移除 `audio.cpp` / `sentencepiece` 等重型依赖），因此 **`v0.5.0` 发布版中「其他语音合成 / 语音识别」标签页暂未启用**。后续会在新底座上通过模块化插件/独立运行时逐步恢复第三方 TTS 与多模型 ASR 支持；如需立即完整体验下列第三方后端，可暂时下载 [v0.4.4-fix.1 Release](https://github.com/OrientLuna/OrTTS-demo/releases/tag/v0.4.4-fix.1)。

| 用途 | 后端 | `v0.4.4-fix.1` 接入平台 |
|---|---|---|
| 语音合成 | Kokoro、PocketTTS、Piper、Kitten | Android / iOS / 桌面端（macOS、Linux） |
| 语音合成 | MOSS-TTS-Nano | Android |
| 语音合成 | ZipVoice | C / Rust SDK |
| 语音识别 | SenseVoice（中/英离线及内建分段流式） | Android / iOS / 桌面端 |
| 语音识别 | Moonshine（英语流式增量） | Android / iOS / 桌面端 |
| 语音识别 | Paraformer（中/英流式实验档，Sherpa） | Android / iOS / 桌面端 |

## 开发计划

- [x] Android / iOS 本地语音 Demo、模型下载与导入、多模型 TTS / ASR 接入（`v0.4.x`）。
- [x] `v0.5.0` 全平台零样本音色克隆与 `.f32` 导出、S15 / G4 / P5 三档模型接入、中英双语界面与桌面端 RTF 实时展示。
- [x] macOS / Linux / Windows 共享桌面端 UI（统一 iOS 风格主题）、断点续传下载与本地模型复用。
- [x] 任务级协作式取消，以及 ggml 域内 / Sherpa 跨域并发推理。
- [x] SDK 增量运行时能力：单引擎热切说话人（文件/内存向量）、请求级 `speed` 语速调节、结构化能力自描述与 `runtime.json` 契约、SenseVoice 内建分段流式、`ORTTS_EMBED_DEV_RPATH=1` 开发开关。
- [x] macOS `Developer ID` 正式签名与 Apple 公证装订 DMG 发布。
- [x] Windows x64 原生运行库（自包含 `ortts.dll`）、ggml 线程池优化、离线 CLI（`ortts-tts.exe`）、PyInstaller 单文件 GUI（`OrTTS-windows-x64.exe`）与便携包发布。
- [ ] 基于新版独立 `ortts-engine` 模块化架构逐步恢复第三方 TTS（Kokoro / PocketTTS / Piper / Kitten / MOSS-TTS-Nano / ZipVoice）与多模型 ASR（SenseVoice / Moonshine / Paraformer）支持。
- [ ] Windows 代码签名、MSI 安装器、独立 `ortts-engine` CMake SDK 开发包与 Windows ARM64 构建。
- [ ] Linux 发行版通用打包（AppImage / `.deb`）。
- [ ] Apple Core ML / Metal、高通 QNN 等硬件加速路线。

## 文档导航

- [构建与开发环境](docs/BUILD.md)
- [桌面端说明（macOS / Linux）](desktop/README.md) · [Linux 专属说明](linux/README.md) · [Windows 桌面版](windows/README.md)
- [Apple（iOS / macOS CLI）说明](apple/README.md) · [多模型 Demo 使用指南](docs/MOBILE_SPEECH_DEMO.md)
- [C ABI 集成](runtime/README.md) · [Rust SDK](runtime/rust/README.md) · [多模型语音 SDK](runtime/SPEECH.md) · [SDK 增量实现记录](docs/development/sdk-incremental-requirements-2026-11-27.md)
- [模型准备](docs/MODEL_ASSETS.md) · [CPU 构建档位](docs/CPU_PROFILES.md) · [完整文档索引](docs/README.md)

## 致谢与许可

扩展 Demo（`v0.4.x` / 第三方多模型构建）随附 eSpeak NG G2P，组件归属与开源许可详见 [NOTICE.md](NOTICE.md) 与 [手机 G2P 与发行](docs/MOBILE_G2P.md)。
`v0.5.0` 核心推理基于独立 `ortts-engine` 与 [ggml](https://github.com/ggml-org/ggml)，第三方语音后端与历史一体化运行时基于 [audio.cpp](https://github.com/0xShug0/audio.cpp) 与 [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx)，感谢 Qwen3-TTS、Liquid AI、speech.cpp 与 Vocos 等开源项目。
