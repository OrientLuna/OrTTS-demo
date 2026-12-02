<p align="center"><img src="assets/brand/ortts-icon.png" width="128" alt="OrTTS 三色语音积木" /></p>

<p align="center"><b>简体中文</b> | <a href="README_EN.md">English</a></p>

# OrTTS-demo

**OrTTS 的端侧语音合成与识别 Demo 及可嵌入运行时，所有模型均在设备本地离线运行。**

除自研 **OrTTS** 语音合成模型外，项目还集成了 Kokoro、PocketTTS、Piper、Kitten、SenseVoice、Moonshine 与 Paraformer（实验）等开源 TTS / ASR 模型，支持在同一个应用中切换体验，并支持不同任务/句柄并发推理与任务级取消。

## 下载与快速开始

**[下载最新发布版本（Latest Release）](https://github.com/OrientLuna/OrTTS-demo/releases/latest)** · [全部版本与预览包](https://github.com/OrientLuna/OrTTS-demo/releases)

| 平台 | 当前支持 | 使用说明 |
|---|---|---|
| Android ARM64 | 3 标签页 APK（OrTTS 合成 / 其他语音合成 / 语音识别）、模型下载与 ZIP 导入、流式播放 | [Android 快速开始](#android-快速开始) |
| iOS ARM64 | UIKit 3 标签页 Demo（流式播放、录音与文件识别、模型下载与导入）；需自行构建签名 | [iOS 使用](apple/README.md) |
| macOS Apple Silicon | 3 标签页桌面 GUI（统一 iOS 风格主题）、模型下载与导入、`.app` / DMG 打包 | [桌面版说明](desktop/README.md) |
| Linux | 3 标签页桌面 GUI（与 macOS 共用主题）、ALSA 边合成边播放、文件夹包构建 | [Linux 桌面版](linux/README.md) |
| Windows x64 | 3 标签页桌面 GUI（与 macOS / Linux 共用主题）、WinMM 边合成边播放、文件夹包构建 | [Windows 桌面版](windows/README.md) |

### Android 快速开始

1. 从 [Latest Release](https://github.com/OrientLuna/OrTTS-demo/releases/latest) 下载 APK 并安装。
2. 在应用内选择模型，通过在线下载或导入本地文件夹 / ZIP 获取权重。
3. 输入文本或导入/录制音频，即可离线合成或识别（自研模型支持边生成边播放与随时停止）。

### macOS / Linux 快速开始

- **macOS**：从 [Latest Release](https://github.com/OrientLuna/OrTTS-demo/releases/latest) 下载已签名公证的 DMG 并拖入“应用程序”（或自行构建 `OrTTS.app`）。应用采用 **OrTTS 合成 / 其他语音合成 / 语音识别** 三标签页设计，默认 **0.6B Q4 / P3**，支持断点续传下载与本地模型目录导入。
- **Linux**：按 [Linux 桌面版说明](linux/README.md) 组装文件夹包并运行 `./ortts`，或通过 `python3 -m linux.app` 启动，支持 ALSA 边合成边播放。

## 模型与后端支持

### OrTTS 自研模型（`v0.5.0` 三档位）

| 模型包 | 推理版本 | 说明 |
|---|---|---|
| 0.6B · 均衡版 S15 (`v0.5`) | P3 | **默认推荐**：QAT Q4 + 3 层蒸馏 + 重对齐桥，SM8475 加速 4.29×，音质与速度最佳平衡 |
| 0.6B · 极速版 G4 (`v0.5`) | P3 | **4 轮几何分组**（`1/2/4/8`），SM8475 热 RTF `0.308`（7.44× 加速） |
| 0.6B · 高保真版 P5 (`v0.5`) | P5 | 保留原生 5 层残余预测器 + QAT Q4 与重对齐桥，追求最高自然度与音色 |
| 0.6B · Q4 / Q8（`v0.3.1` 兼容） | P3 / P5 | 历史兼容档位 |
| 1.7B · Q8（增强） | P3 / P5 | 移动端可选 |

音色随模型包提供（女声 1 / 女声 2 / 男声 1 / 男声 2）。模型与技术报告主仓库：[0.6B (`v0.5.0`)](https://modelscope.cn/models/OrientLuna/OrTTS-Qwen3-LFM-0.6B) · [1.7B](https://modelscope.cn/models/OrientLuna/OrTTS-Qwen3-LFM-1.7B)，资源准备见[模型资产](docs/MODEL_ASSETS.md)与[模型目录](docs/OWN_MODEL_CATALOG.md)。

> **开源构建说明（预编译私有引擎策略）**：底层 `ortts-engine` 当前暂保持私有；公开构建桌面 CLI、Android APK、iOS App 或 Rust SDK 时，请从 [GitHub Releases](https://github.com/OrientLuna/OrTTS-demo/releases) 下载对应平台的预编译引擎包，并通过 `-DORTTS_ENGINE_PREFIX=<引擎目录>`（`build.py --engine-dir` / `build_android.py --engine-dir` / Rust `ORTTS_LIB_DIR` & `ORTTS_FRAMEWORK_DIR`）直接链接。

### 其他 TTS / ASR 后端

> **版本过渡说明（`v0.5.0` 架构升级与后续恢复计划）**：在 **`v0.4.4-fix.1` 及更早版本**（基于原 `audio.cpp` + `sherpa-onnx` 一体化运行时）中，下述第三方 TTS 与 ASR 后端均已在应用中直接集成可用；从 **`v0.5.0`** 起，项目底层升级切换为轻量独立的 **`ortts-engine`**（当前发布包默认以 `ORTTS_WITH_SPEECH=0` 编译以聚焦自研引擎与音色克隆，同时移除 `audio.cpp` / `sentencepiece` 等重型依赖），因此 **`v0.5.0` 发布版中「其他语音合成 / 语音识别」标签页暂未启用**。后续会在新底座上通过模块化插件/独立运行时逐步恢复第三方 TTS 与多模型 ASR 支持；如需立即完整体验下列第三方后端，可暂时下载 [v0.4.4-fix.1 Release](https://github.com/OrientLuna/OrTTS-demo/releases/tag/v0.4.4-fix.1)。

| 用途 | 后端 | 接入平台 |
|---|---|---|
| 语音合成 | Kokoro、PocketTTS、Piper、Kitten | Android / iOS / 桌面端（macOS、Linux） |
| 语音合成 | MOSS-TTS-Nano | Android |
| 语音合成 | ZipVoice | C / Rust SDK |
| 语音识别 | SenseVoice（中/英离线及内建分段流式） | Android / iOS / 桌面端 |
| 语音识别 | Moonshine（英语流式增量） | Android / iOS / 桌面端 |
| 语音识别 | Paraformer（中/英流式实验档，Sherpa） | Android / iOS / 桌面端 |

## 开发计划

- [x] Android / iOS 本地语音 Demo、模型下载与导入、多模型 TTS / ASR 接入。
- [x] macOS / Linux 共享三标签页桌面端（统一 iOS 风格主题）、断点续传下载与本地模型复用。
- [x] 任务级协作式取消，以及 ggml 域内 / Sherpa 跨域并发推理。
- [x] SDK 增量运行时能力：单引擎热切说话人（文件/内存向量）、请求级 `speed` 语速调节、结构化能力自描述与 `runtime.json` 契约、SenseVoice 内建分段流式、`ORTTS_EMBED_DEV_RPATH=1` 开发开关。
- [x] macOS Developer ID 正式签名与公证 DMG 发布。
- [ ] 基于新版独立 `ortts-engine` 模块化架构逐步恢复第三方 TTS（Kokoro / PocketTTS / Piper / Kitten / MOSS-TTS-Nano / ZipVoice）与多模型 ASR（SenseVoice / Moonshine / Paraformer）支持。
- [x] Windows x64 原生运行库（`ortts.dll`）、CLI（`ortts-tts.exe`）与桌面客户端文件夹包（共享 UI、WinMM 流式播放）。
- [ ] Windows 独立 GUI 可执行文件 / 安装器（PyInstaller / MSI）与 ARM64 构建。
- [ ] Linux 发行版通用打包（AppImage / `.deb`）。
- [ ] Apple Core ML / Metal、高通 QNN 等硬件加速路线。

## 文档导航

- [构建与开发环境](docs/BUILD.md)
- [桌面端说明（macOS / Linux）](desktop/README.md) · [Linux 专属说明](linux/README.md) · [Windows 桌面版](windows/README.md)
- [Apple（iOS / macOS CLI）说明](apple/README.md) · [多模型 Demo 使用指南](docs/MOBILE_SPEECH_DEMO.md)
- [C ABI 集成](runtime/README.md) · [Rust SDK](runtime/rust/README.md) · [多模型语音 SDK](runtime/SPEECH.md) · [SDK 增量实现记录](docs/development/sdk-incremental-requirements-2026-11-27.md)
- [模型准备](docs/MODEL_ASSETS.md) · [CPU 构建档位](docs/CPU_PROFILES.md) · [完整文档索引](docs/README.md)

## 致谢与许可

扩展 Demo 随附 eSpeak NG G2P，组件归属与开源许可详见 [NOTICE.md](NOTICE.md) 与 [手机 G2P 与发行](docs/MOBILE_G2P.md)。
运行时基于 [audio.cpp](https://github.com/0xShug0/audio.cpp)、[ggml](https://github.com/ggml-org/ggml) 与 [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx)，感谢 Qwen3-TTS、Liquid AI、speech.cpp 与 Vocos 等开源项目。
