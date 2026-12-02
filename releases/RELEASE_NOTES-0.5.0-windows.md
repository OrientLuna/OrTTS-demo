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
b1288a03ea9c0f19f2e47b3eb46eb94e9d3814148d8d81dbf7df3ea588c557ae  OrTTS-0.5.0-windows-x64-CLI.zip
eab0da569bb921a83b61a240dd609c3ac11a6f1ef90b2d279df055389dc05055  OrTTS-0.5.0-windows-x64-portable.zip
cf916fd659602e26b7b68e70c1c64d3734ff6aab51d81812e11025c2b61672c1  OrTTS-0.5.0-windows-x64.exe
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

- OrTTS-demo HEAD：`9743f4f502d40831bad675315b370150dcbfeb29`（含未提交 Windows 改动）
- ortts-engine HEAD：`39b30585b3e30c6050bde8592b8c6966fd520814`（含未提交 Windows 可移植性改动）
- 构建：Windows 11 x64，MSYS2 MinGW64 GCC 16.2.0，CMake 4.5.1，Ninja 1.13.2，
  PyInstaller 6.22.3（Python 3.13.13），CPU 档位 `x86_64-avx2`。
