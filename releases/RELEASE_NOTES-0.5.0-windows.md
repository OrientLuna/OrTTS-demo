# OrTTS Windows x64 Preview (0.5.0)

首个可在 Windows x64 直接运行的构建：单文件 GUI、原生 CLI 与便携包。均不含模型权重，
首次使用需在应用内下载或导入完整模型目录。

## 发布资产

| 文件 | 大小 | 说明 |
|---|---|---|
| `OrTTS-0.5.0-windows-x64.exe` | 17.4 MB | 单文件 GUI（PyInstaller onefile，窗口模式） |
| `OrTTS-0.5.0-windows-x64-CLI.zip` | 4.5 MB | `ortts-tts.exe` + `ortts.dll`，离线整句合成 CLI |
| `OrTTS-0.5.0-windows-x64-portable.zip` | 21.6 MB | GUI exe + CLI + 说明与许可证 |
| `SHA256SUMS` | — | 以上文件的 SHA256 |

校验：

```powershell
Get-FileHash .\OrTTS-0.5.0-windows-x64.exe -Algorithm SHA256
```

```
2723df0c295c6de16f6f653ed5f3a8933e5bf77df03f1268bd18a37b2d877bba  OrTTS-0.5.0-windows-x64-CLI.zip
91c904be87c226b6be0f3c5b3fa307c5f79aaf27e05d9c3a84943351fa6f8d16  OrTTS-0.5.0-windows-x64-portable.zip
bcbb12baf6d512e9cab843ba460d7e739ad538738c1bed88d254b54b5b54dd0c  OrTTS-0.5.0-windows-x64.exe
```

## 运行

- **GUI**：双击 `OrTTS-Windows-x64.exe`，不需要安装 Python。设置与输出位于
  `%LOCALAPPDATA%\OrTTS Desktop\`。默认模型为 0.6B 均衡版 S15，可在应用内下载（支持断点续传）
  或导入本地完整模型目录。
- **CLI**：`ortts-tts.exe --help`；需要外部模型资产，参数说明见仓库 `windows/README.md`。

本构建为 **x86_64-avx2** 档位，要求 CPU 支持 AVX2/FMA/F16C。不支持 AVX2 的机器请自行用
`--profile x86_64-baseline` 构建。

## 性能

Windows 构建关闭 MinGW OpenMP，改用 ggml 持久线程池（`ORTTS_CPU_POLL` 默认 100）。
在 i7-13700H（6 P-core + 8 E-core）上，0.6B S15、8.24 s 音频、4 线程：

| 构建 | 1 线程 | 4 线程 | 8 线程 |
|---|---|---|---|
| 旧版 MinGW OpenMP | RTF 1.17 | RTF 1.22 | RTF 2.15 |
| 当前 ggml threadpool | RTF 1.18 | **RTF 0.52** | RTF 0.57 |

同机 WSL Linux 构建（OpenMP）4 线程为 RTF 0.55。推荐 Windows 使用 4～6 线程。

## 已验证

- `ortts.dll`：ABI1、`engine_feature_version=3`、协作式取消 v1；仅导入 KERNEL32 / msvcrt / ADVAPI32。
- `ortts-tts.exe`：构建并运行 `--help`；仅导入 KERNEL32 / msvcrt / ortts.dll（MinGW 运行时静态链接）。
- 单文件 GUI：窗口成功创建（`OrTTS · 本地语音`），包内 `native/ortts.dll` 正常加载。
- Windows 下载目录锁：`msvcrt` 字节范围锁替换 POSIX `fcntl`，重复实例被拒绝、退出后释放。
- 真实 S15 权重合成：4 线程 RTF ≈ 0.52（修复前 1.22），中英文短句与长句均通过。

## 未验证 / 已知限制

- 未使用真实权重验证中英文合成、音质、RTF、长文本与实体声卡听感。
- 未做代码签名，Windows SmartScreen 可能提示未知发布者；请核对 SHA256。
- 未提供 MSI/安装器；未验证 ARM64 Windows。
- 「其他语音合成 / 语音识别」标签页与 v0.5.0 桌面版一致，暂未启用（`ORTTS_WITH_SPEECH=0`）。
- 模型目录建议使用纯 ASCII 路径。

## 来源

- OrTTS-demo：`feature/windows-desktop` @ `c4af603`（Windows demo、构建脚本与文档）
- ortts-engine：`feature/windows-x64` @ `95b0062`（Windows 可移植性与静态链接改动）
- 构建：Windows 11 x64，MSYS2 MinGW64 GCC 16.2.0，CMake 4.5.1，Ninja 1.13.2，
  PyInstaller 6.22.3（Python 3.13.13），CPU 档位 `x86_64-avx2`。
