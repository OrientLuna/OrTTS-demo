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
b757e5f096eb58e578dcf78cfd19df81e6005d5e41e954dddfb8ef5263517cde  OrTTS-0.5.0-windows-x64-CLI.zip
2277f8756cc6be19c18dabbcc48fa3bbf72ec508a374ebb82696e0cb64b590d5  OrTTS-0.5.0-windows-x64-portable.zip
470aa3e51a24225623b0453f480bda5f86e9637aa43a6a39b37ca5b3061f3c16  OrTTS-0.5.0-windows-x64.exe
```

## 运行

- **GUI**：双击 `OrTTS-Windows-x64.exe`，不需要安装 Python。设置与输出位于
  `%LOCALAPPDATA%\OrTTS Desktop\`。默认模型为 0.6B 均衡版 S15，可在应用内下载（支持断点续传）
  或导入本地完整模型目录。
- **CLI**：`ortts-tts.exe --help`；需要外部模型资产，参数说明见仓库 `windows/README.md`。

本构建为 **x86_64-avx2** 档位，要求 CPU 支持 AVX2/FMA/F16C。不支持 AVX2 的机器请自行用
`--profile x86_64-baseline` 构建。

## 已验证

- `ortts.dll`：ABI1、`engine_feature_version=3`、协作式取消 v1；仅导入 KERNEL32 / msvcrt / ADVAPI32。
- `ortts-tts.exe`：构建并运行 `--help`；仅导入 KERNEL32 / msvcrt / ortts.dll（MinGW 运行时静态链接）。
- 单文件 GUI：窗口成功创建（`OrTTS · 本地语音`），包内 `native/ortts.dll` 正常加载。
- Windows 下载目录锁：`msvcrt` 字节范围锁替换 POSIX `fcntl`，重复实例被拒绝、退出后释放。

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
