# 模型资产

Android、iOS 与桌面端均内置 ModelScope `v0.5.0` 归并三档清单（仓库总清单 `MANIFEST.json`，`schema: ortts-repo-manifest-v2`；默认推荐 `v0.5-s15` 均衡版，同时完整保留 `v0.3.1` / `v0.2.0` 旧版清单向后兼容）：

- [仓库总清单 `MANIFEST.json` (`v0.5.0`)](https://modelscope.cn/models/OrientLuna/OrTTS-Qwen3-LFM-0.6B/resolve/v0.5.0/MANIFEST.json)
- [0.6B v0.5.0 · 均衡版 S15（推荐默认，`P3 / serial`，SHA256: `86291b6f...`）](https://modelscope.cn/models/OrientLuna/OrTTS-Qwen3-LFM-0.6B/resolve/v0.5.0/variants/v0.5-s15/DOWNLOAD_MANIFEST.json)
- [0.6B v0.5.0 · 极速版 G4（4 轮几何分组，`P3 / four_round`，需 `ortts-engine >= v0.5.0`，SHA256: `46d8330a...`）](https://modelscope.cn/models/OrientLuna/OrTTS-Qwen3-LFM-0.6B/resolve/v0.5.0/variants/v0.5-g4/DOWNLOAD_MANIFEST.json)
- [0.6B v0.5.0 · 高保真版 P5（`P5 / serial`，SHA256: `75f2b0fd...`）](https://modelscope.cn/models/OrientLuna/OrTTS-Qwen3-LFM-0.6B/resolve/v0.5.0/variants/v0.5-p5/DOWNLOAD_MANIFEST.json)
- [0.6B v0.3.1-preview（历史兼容 Q8）](https://modelscope.cn/models/OrientLuna/OrTTS-Qwen3-LFM-0.6B/resolve/v0.3.1-preview/DOWNLOAD_MANIFEST.json)
- [0.6B v0.3.1-ptq-q4（历史兼容 PTQ Q4）](https://modelscope.cn/models/OrientLuna/OrTTS-Qwen3-LFM-0.6B/resolve/v0.3.1-ptq-q4/variants/ptq-q4/DOWNLOAD_MANIFEST.json)
- [0.6B v0.2.0-preview（历史兼容 LFM）](https://modelscope.cn/models/OrientLuna/OrTTS-Qwen3-LFM-0.6B/resolve/v0.2.0-preview/DOWNLOAD_MANIFEST.json)
- [1.7B v0.3.1-preview](https://modelscope.cn/models/OrientLuna/OrTTS-Qwen3-LFM-1.7B/resolve/v0.3.1-preview/DOWNLOAD_MANIFEST.json)

技术报告（中/英文全文 PDF）同步托管于主仓库 [`docs/`](https://modelscope.cn/models/OrientLuna/OrTTS-Qwen3-LFM-0.6B/files)。

下载器读取包内 `model.json` / `DOWNLOAD_MANIFEST.json` 的 `runtime.predictor.schedule`（如 `v0.5-g4` 为 `four_round`，`v0.5-s15` / `v0.5-p5` 为 `serial`）与 `selection_rules` 选择文件，校验清单和文件 SHA；若旧版本引擎加载 `four_round` 模型将明确提示升级 `ortts-engine >= v0.5.0`。四个默认音色（`female`、`female_2`、`male`、`male_2`）来自各模型自身的说话人向量：0.6B 为 1024 维，1.7B 为 2048 维，不混用。

P3 需要 `P3/predictor/{predictor.gguf,config.json,talker_config.json}`，P5 使用基座内的原生预测器。新版声学端由清单自动选择 LiquidCodec；旧 LFM 包继续支持。详细格式见[模型包合同](model-pack-runtime.md)。

ZIP 导入使用 `model.json` 清单，包含其中登记的全部文件；不需要另外复制一份 Python 浮点预测器。模型权重不放入 GitHub 源码仓库。

## iOS 与 macOS

iOS 自研 Demo 默认选用 `v0.5.0` 均衡版 `v0.5-s15`（同时内置 `v0.5-g4`、`v0.5-p5`，并保留 `v0.3.1-preview`、`v0.3.1-ptq-q4` 与 `v0.2.0-preview` LFM 兼容入口，存放在独立目录）。各自校验内置清单 SHA256，再逐文件校验大小、SHA256，并在目录内写入 `model.json` 以便引擎自动解析 `runtime.predictor.schedule`。原生模型文件夹导入必须包含匹配的固定清单，逐文件校验后复制，已有相同文件复用，内容冲突明确报错；不支持 Android ZIP 或自定义下载源。LiquidCodec 使用清单绑定的 `native/dequant/MANIFEST.json` 身份，不能传旧 bridge SHA。

macOS CLI / C ABI 不负责下载；需在调用前准备并验证原生模型目录（推荐 `--pack-root` 直接指向验证后的模型目录，默认按包内 `model.json` 自动识别 `default_variant` 与 `runtime.predictor.schedule`）：

```text
MODEL_ROOT/
  model.json
  native/
    model.gguf
    dequant/MANIFEST.json
    lc/runtime.json
    lc/liquidcodec-MIXED_Q8_0.gguf
  voices/{female,female_2,male,male_2}.f32
  P3/predictor/{predictor.gguf,config.json,talker_config.json}   # P3 变体携带
```

完整文件列表以可信下载清单为准，不能只下载上述几个 GGUF。P3 需要额外 predictor 文件。传给引擎的 `bridge_manifest_sha256` 应来自已验证模型清单，不能把任意本地文件计算出的SHA当成信任来源。当前 v0.2.0-preview 值为 `a4202fc2d5ba0352cd847b02e83fd7382b0a2ba54e3e3aefdc4c82c7aa068228`，其他版本应重新核对。

新模型包可声明声学解码器，由运行时自动选择；格式与兼容构建见 [解码器支持](DECODERS.md)。当前发布 APK 的能力以其发行说明为准。

## 音色目录元数据与预编译契约

- `models/qwen3-lfm-0.6b/voices.json` 与 `tools/make_asset_manifest.py` 支持可选音色扩展字段：`description`（人设/风格说明）、`persona`、`languages`（适用语种列表）与 `preview_audio`（包内相对路径静态试听样本，便于宿主零冷启动播放试听）。
- 使用 `tools/build_engine.py` 安装预编译原生库时，会在 `<install>/runtime.json` 生成契约清单（`schema: "ortts-prebuilt-runtime-v1"`），记录 `abi_version`、`engine_feature_version`、`speech_abi_version`、`asr_stream_abi_version`、`parallel_inference_version`、`supported_families`、`recommended_bilingual_asr` 与各家族 `capabilities`，并写入 `ENGINE_BUILD_RECEIPT.json` 校验清单。
