# 文档索引

从 [项目首页](../README.md) 了解平台状态，再按任务选择文档。

| 任务 | 文档 | 范围 |
|---|---|---|
| Android 安装和使用 | [首页 Android](../README.md#android-快速开始) | APK、设备要求、下载及导入 |
| macOS / Linux 桌面版 | [桌面版说明](../desktop/README.md) · [Linux 说明](../linux/README.md) | 三标签页桌面 GUI、下载/导入、运行与打包 |
| Windows 桌面版 | [Windows 说明](../windows/README.md) | 三标签页桌面 GUI、WinMM 流式播放、文件夹包 |
| 手机 G2P 与源码发行 | [MOBILE_G2P](MOBILE_G2P.md) | eSpeak 构建、路径、采样率及 GPL 对应源码 |
| 多模型 TTS/ASR 切换 | [手机语音 Demo](MOBILE_SPEECH_DEMO.md) | 菜单模型、固定下载、导入、录音和验证范围 |
| iOS / macOS 使用 | [Apple Demo](../apple/README.md) | 应用功能、产物、安装边界及验证范围 |
| 从源码构建 | [BUILD](BUILD.md) | 环境、准备源码、平台构建命令 |
| TestFlight 归档上传 | [TESTFLIGHT](TESTFLIGHT.md) | 可复现项目、签名与上传状态 |
| 选择 CPU 优化参数 | [CPU_PROFILES](CPU_PROFILES.md) | 指令集、兼容性、优化构建示例 |
| 选择解码器与新模型接入 | [DECODERS](DECODERS.md) | 自动选择、兼容清单与可选构建 |
| 准备模型 | [MODEL_ASSETS](MODEL_ASSETS.md) | 清单、目录、平台导入方式 |
| iPhone 热 RTF 与缓存 | [验证记录](development/tts-warm-cache-2026-11-08.md) | 多模型中英文长短句、生命周期与播放器回归 |
| P3 新旧 codec 为什么不同 | [性能归因](development/p3-codec-performance-2026-11-08.md) | 同音色、baseline/I8MM、固定codes的codec隔离 |
| 查看性能证据 | [BENCHMARKS](BENCHMARKS.md) | RTF、测试条件、原始数据及局限 |
| 嵌入其他应用 | [运行时](../runtime/README.md) | C ABI、Rust、PCM及取消、并发约束 |
| SDK 增量能力需求与验证 | [SDK 增量需求 (2026-11-27)](development/sdk-incremental-requirements-2026-11-27.md) | 热切说话人、语速参数、能力自描述、流式ASR统一、dev rpath与runtime.json |
| ggml 流式 ASR 与 FunASR | [增量验证](development/ggml-streaming-asr-2026-11-07.md) | 本机原型、数值筛查、中文在线模型与移植边界 |
| 许可与历史发行 | [NOTICE](../NOTICE.md)、[发行记录](../releases/RELEASE_NOTES.md) | 依赖许可、已有 Android 发行历史 |

`benchmarks/` 保存原始数据，`models/` 保存模型示例配置；模型权重和本机构建目录不纳入源码。各目录 README 解释相应模块；通用构建、模型和优化规则统一放在本目录。

- [Model pack loading](model-pack-runtime.md)
