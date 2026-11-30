# 发行记录

- **v0.5.0**（2026-12-01）：全面升级为私有 `ortts-engine` 预编译分发架构，接入 ModelScope `v0.5.0` 归并三档模型（均衡版 `v0.5-s15`、极速版 `v0.5-g4`、高保真版 `v0.5-p5`），完善 iOS `OrTTS.framework` 与 Rust SDK（`0.5.0`）预编译兼容；Linux x86_64 与 Android `arm64-auto` 预编译包及 APK 已就绪，Apple / iOS XCFramework 可在 macOS 上通过 `tools/build_engine.py` + `tools/package_apple_engine.py` 直接生成。
- **v0.4.4**（2026-11-17）：首个正式版发布，提供已签名公证的 macOS ARM64 DMG 与 Android ARM64 APK，见 [GitHub Releases](https://github.com/OrientLuna/OrTTS-demo/releases/tag/v0.4.4)。
- [0.4.0 候选：多模型手机 Demo](RELEASE_NOTES-0.4.0.md)（历史候选记录）。
- [0.3.1-preview](RELEASE_NOTES-0.3.1-preview.md)，既有 Android 预览版。

## OrTTS Android Demo 0.2.3-preview（历史）

本地语音合成，支持 P3／P5 与 female／male 两个音色。

- 默认边生成边播放，根据生成速度调整初始缓冲。
- 按所选模型下载，共享文件只下载一次；支持本地权重 ZIP。
- 无需额外存储权限，正常卸载会清理应用内模型与音频。

需要 Android 9+、支持 DotProd／I8MM／FP16 的 ARM64 CPU。本版 APK 已在荣耀90 Pro 验证；OPPO Find N5 已完成原生 CPU 性能测试，APK 验证待补。

安装包不包含权重：P5约2.0GB，P3约2.2GB。首次加载较慢；长句的缓冲时间因设备而异。

模型：https://modelscope.cn/models/OrientLuna/OrTTS-Qwen3-LFM-0.6B
