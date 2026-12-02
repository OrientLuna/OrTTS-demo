# OrTTS Windows 桌面 Demo

与 macOS / Linux 共用三标签页界面与统一主题，在 Windows x64 上本地离线合成语音。自研 OrTTS 通过 WinMM `waveOut` 边合成边播放，整段 WAV 重播使用系统 `winsound`，不需要安装额外音频运行时。安装包不含模型权重。

## 环境准备

- Windows 10 / 11 x64。
- Python 3.10+，需包含 Tkinter（python.org 官方安装器默认包含 Tcl/Tk）。
- 构建运行时需要 MinGW-w64 GCC 16、CMake 3.22+ 与 Ninja。最简单的方式是使用 MSYS2 的 `mingw64` 环境：

```sh
pacman -S --needed mingw-w64-x86_64-gcc mingw-w64-x86_64-cmake mingw-w64-x86_64-ninja
```

编译与打包不需要管理员权限，也不下载 SDK 或模型。

## 构建运行时（ortts.dll）

在 MSYS2 **MinGW64** 终端中，于仓库根目录执行（`--engine-source` 指向 `ortts-engine` 源码或子模块）：

```sh
python tools/build_engine.py --target windows-x86_64 --profile x86_64-avx2 \
  --engine-source /d/path/to/OrTTS-engine \
  --out build/pc-engine-windows --jobs 8
```

产物为 `build/pc-engine-windows/install/lib/ortts.dll`，同目录的 `runtime.json` 记录 ABI 与能力自描述。

也可直接继承外部 `ortts-engine` 的 Windows 构建产物：

```sh
python tools/build_engine.py --target windows-x86_64 --profile x86_64-avx2 \
  --engine-dir /path/to/ortts-engine/build/windows-x86_64-x86_64-avx2 \
  --out build/pc-engine-windows --jobs 8
```

`x86_64-baseline` 兼容不支持 AVX2 的 CPU；`x86_64-avx2` 要求 AVX2/FMA/F16C。


## 构建 CLI（ortts-tts.exe）

```sh
python tools/build.py --platform windows-x86_64 --profile x86_64-avx2   --engine-dir build/pc-engine-windows   --engine-source /d/path/to/OrTTS-engine   --out build/windows-cli --jobs 8
```

产物为 `build/windows-cli/ortts-tts.exe`，构建后会自动复制 `ortts.dll` 到同目录；
`ortts-tts.exe --help` 查看离线整句合成的参数（模型资产仍需外部提供）。

## 启动

**方式一：从仓库根目录以源码方式启动**

```bat
python -m windows.app --library build\pc-engine-windows\install\lib\ortts.dll
```

**方式二：组装可移动文件夹包并运行**

```bat
python -m windows.build --library build\pc-engine-windows\install\lib\ortts.dll --output D:\OrTTS-Windows
D:\OrTTS-Windows\ortts.bat
```

文件夹包包含启动器、Python 源码、品牌图与 `native\ortts.dll`，依赖系统 Python 3.10+（含 Tkinter）。输出目录必须不存在；`BUILD.json` 记录 DLL 的 PE 架构、ABI 版本、导入表和逐文件 SHA256。

## 使用提示

1. 默认选择 **0.6B 均衡版 S15**，可在线下载或导入本地完整模型目录；下载中断后选择同一目录可断点续传。模型权重放在纯 ASCII 路径下最稳妥。
2. 自研模型支持边生成边播放与随时停止；停止后已加载模型保留，无需重新加载即可继续合成。
3. 音频设备异常时可用 `--audio-device N` 指定 WinMM `waveOut` 设备索引，默认使用系统映射器；音频不可用不影响 WAV 保存。
4. 用户设置与输出音频默认保存在 `%LOCALAPPDATA%\OrTTS Desktop\`（`outputs\` 为 WAV），也可用 `--state-dir PATH` 自定义。
5. CPU 线程默认 4。Windows 构建使用 ggml 持久线程池（不使用 MinGW OpenMP）；在 i7-13700H 上
   0.6B S15 实测 RTF ≈ 0.52，与同机 Linux 构建相当。若明显更慢，请确认使用的是当前构建的
   `ortts.dll`，而不是旧的 OpenMP 版本。
6. 当前引擎按 `ORTTS_WITH_SPEECH=0` 构建，「其他语音合成 / 语音识别」标签页与 v0.5.0 的 macOS / Linux 版一致，暂不展示第三方后端。

构建、验收与验证边界见[开发与代理说明](AGENT_README.md)。

## 常见问题

- **提示缺少 `libstdc++-6.dll` / `libgcc_s_seh-1.dll`**：这是未静态链接的旧引擎或旧 CLI 构建。
  按本文命令重新构建 `ortts.dll` 与 `ortts-tts.exe`（当前 CMake 会把 libgcc / libstdc++ / libgomp
  静态链入），或临时把 `C:\msys64\mingw64\bin` 加入 `PATH`。自 2026-12-02 的构建起，
  `ortts.dll` 与 `ortts-tts.exe` 只依赖 KERNEL32 / msvcrt 等系统 DLL。
