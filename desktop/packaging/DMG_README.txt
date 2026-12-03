OrTTS 本地语音合成 Demo — macOS Apple Silicon

安装：将 OrTTS.app 拖到 Applications（应用程序），然后推出此磁盘映像。
首次打开后，选择与本地模型一致的版本，再选择完整模型目录进行校验。
默认版本：0.6B · 均衡版 S15 (v0.5) / P3。安装包不包含模型，不自动下载。

模型目录应包含 DOWNLOAD_MANIFEST.json 或 download-manifest.json、native、voices，
以及 P3/P5 推理所需的对应子目录。导入本地模型时请确保下拉框所选版本与目录一致。
请勿在运行时移动或修改模型文件。

程序数据和合成音频默认写入：
~/Library/Application Support/OrTTS Desktop/

停止推理或退出时，离线计算可能需等待当前计算返回，程序会安全释放模型。

运行环境：Apple Silicon / arm64，最低声明 macOS 13.3。
正式发布版 DMG 经 Developer ID 签名并完成 Apple 公证；本地开发源码打包版仅含 ad-hoc 签名。
不要全局关闭 Gatekeeper。

运行时与随包依赖许可：OrTTS.app/Contents/Resources/licenses/
模型权重另有独立许可，请保留模型目录内的 LICENSE/NOTICE/licenses 文件。
