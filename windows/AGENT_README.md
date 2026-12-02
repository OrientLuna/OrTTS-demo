# Windows 桌面：开发与代理说明

用户操作见 [README](README.md)。共享 UI、模型导入/下载安全规则、worker 生命周期见
[desktop/AGENT_README.md](../desktop/AGENT_README.md)，不要在两处维护重复规则。

## 架构

- `app.py` 使用共享 `desktop.app.App`，注入 `windows/audio.py` 的 `StreamPlayer`。
- 原生 PCM 回调仅复制至有界队列；专用线程把 F32 块转换为 PCM16，通过 WinMM `waveOut`
  写入设备；Python 不执行模型推理。队列满时停止流式播放但不丢弃已生成 WAV。
- 整段 WAV 重播走 `winsound.PlaySound(SND_ASYNC)`；`stop()` 使用 `SND_PURGE`。
  首 PCM 就绪不等于扬声器发声；自动检查不能替代听感验收。
- 运行时按 `AUDIOCPP_BUILD_DLL` 导出 C ABI；`ortts_engine.h` / `ortts_capi.h` 使用
  `__declspec(dllexport)`，MinGW 产出 `ortts.dll`（`PREFIX ""`）。
- Windows 固定 `GGML_OPENMP=OFF`，使用 ggml 持久 threadpool（`ORTTS_CPU_POLL` 默认 100）。
  MinGW libgomp 会为每个 token 图重新启动/回收 OpenMP 线程组，实测使 4 线程 RTF 从
  0.52 退化到 1.22；8 线程更差（2.15）。不要用 OpenMP 构建 Windows 引擎。
- `desktop/engine.py` 在 `win32` 下默认加载 `build/pc-engine-windows/install/lib/ortts.dll`。
- MinGW 构建把 libgcc / libstdc++ / libgomp 静态链入 DLL；`objdump -p` 应只显示
  ADVAPI32 / KERNEL32 / msvcrt 等系统 DLL。
- 用户目录为 `%LOCALAPPDATA%\OrTTS Desktop\`；不自动安装或升级系统组件。

## 构建与兼容

原生引擎由 `tools/build_engine.py --target windows-x86_64` 从 `--engine-source` 或
`--engine-dir` 获取；`windows.build` 只接收已验证的同 ABI x64 DLL，不编译引擎、
不下载模型、不打包 Python。

```sh
python -m windows.build --library /path/to/ortts.dll --output /new/path/OrTTS-Windows
python -m unittest tests.test_windows_desktop -v
```

输出目录必须不存在；包含 `ortts.bat` 启动器、源码、品牌图及 `native/ortts.dll`。
`BUILD.json` 记录 PE machine、ABI / feature / cooperative-cancel 版本、导入 DLL、
源码基座与未提交状态和文件 SHA。依赖系统 Python 3.10+、Tk 8.6+ 与 WinMM。

Windows 产物与 Linux `.so`、macOS `.dylib`、Android `.so` 不能互换；ARM64 Windows
需要单独工具链与独立验收。当前只记录 x86_64 结果。

## 自动化验收

无权重时可先做库/ABI 检查：

```sh
python -m windows.smoke --library build\pc-engine-windows\install\lib\ortts.dll \
  --output local\windows-smoke
```

提供完整模型目录时额外执行中英文合成、句柄复用、换音色重载、跨线程取消与取消后恢复：

```sh
python -m windows.smoke --library build\pc-engine-windows\install\lib\ortts.dll \
  --model D:\models\s15 --package S15 --output local\windows-smoke-model \
  --report local\windows-smoke-model\report.json
```

本脚本不下载模型、不驱动 GUI、不把未播放的 WAV 标为实体声卡/听感通过。
真实窗口交互、在线下载大包、弱网与不同声卡需要单独人工验证。

## 当前验证边界（2026-12-02）

- Windows 11 x64 / MSYS2 MinGW64 GCC 16.2.0 / CMake 4.5.1 / Ninja 1.13：`ortts.dll` 源码构建、
  ABI1 加载、`engine_feature_version=3`、协作式取消 v1、C ABI `create` 错误路径、
  `ortts-tts.exe` CLI 构建与 `--help`（CLI 与 DLL 均静态链接 libgcc/libstdc++）、WinMM 静音流式播放、GUI 实例化与文件夹包启动器通过。
- `objdump -p` 确认 DLL 只导入 ADVAPI32 / KERNEL32 / msvcrt，MinGW 运行时已静态链接。
- 使用真实 S15 权重验证中英文合成：i7-13700H 4 线程 RTF 0.52（旧 MinGW OpenMP 构建 1.22），
  同机 WSL Linux 为 0.55；音质/听感、长文本与完整 GB 级下载仍未做人工验收。
- 未验证 ARM64 Windows、安装器/MSI、第三方 TTS/ASR 页面。

