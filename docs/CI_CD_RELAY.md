# 双仓库接力 CI/CD 构建与发布指南

本项目采用 **`OrientLuna/OrTTS-engine`（Private） → `OrientLuna/OrTTS-demo`（Public）** 的双仓库接力流水线：

- 私有仓库只负责编译各平台核心引擎库并发布到私有 Release；
- 公开仓库不拉取私有子模块源码，也不在 PR 上暴露任何 Secrets，而是由受保护的 `release` 环境下载已编好的预编译引擎，完成全端包装、正式签名、Apple 公证并创建 **Draft GitHub Release**，待本地真机听感验收无误后手动点击 Publish。

## 1. 流水线架构

```mermaid
flowchart LR
    E["OrTTS-engine (Private)<br/>tag v* / workflow_dispatch"] --> EB["5-Platform Engine Matrix<br/>Linux / Android / Windows / macOS / iOS XCFramework"]
    EB --> ER["OrTTS-engine Release + ENGINE_SHA256SUMS"]
    ER -->|"repository_dispatch<br/>engine-release-ready"| DR["OrTTS-demo (Public, environment: release)<br/>release-demo.yml"]
    DR --> DL["Downstream Packaging + Signing + Notarization<br/>Linux / Android APK / Windows EXE+CLI / macOS DMG"]
    DL --> DF["OrTTS-demo Draft Release<br/>(11 packages + unified SHA256SUMS)"]
    DF --> QA["真机录音克隆 / 外放音频验收后手动 Publish"]

    PR["OrTTS-demo PR / main push"] --> CI["ci.yml (Zero Secrets)<br/>Python unittest / Android Java / iOS ObjC syntax"]
```

## 2. GitHub Secrets 与 Environment 配置

### A. `OrientLuna/OrTTS-engine`（Private 仓库）

| Secret 名称 | 用途 | 权限要求 |
|---|---|---|
| `DEMO_RELAY_TOKEN` | 引擎构建完成后触发 `OrientLuna/OrTTS-demo` 的 `repository_dispatch` | Fine-grained PAT，仅授权 `OrientLuna/OrTTS-demo` 的 `Contents: Read and write`（用于触发 dispatch） |

### B. `OrientLuna/OrTTS-demo`（Public 仓库）

建议在 **Settings → Environments** 新建名为 `release` 的环境，并配置 **Required reviewers**（仅仓库管理员），防止误触发发布流程。以下 Secrets 可直接配置在 `release` Environment 下（`ENGINE_RELEASE_READ_TOKEN` 也可配在 Environment 下）：

| Secret 名称 | 用途 | 本地导出参考命令 |
|---|---|---|
| `ENGINE_RELEASE_READ_TOKEN` | 从私有 `OrTTS-engine` Release 下载预编译引擎包 | Fine-grained PAT，仅授权 `OrientLuna/OrTTS-engine` 的 `Contents: Read` |
| `ANDROID_KEYSTORE_B64` | Android 正式包签名（`com.orient.ortts`） | `base64 -i local/private-signing/ortts-release.p12 \| tr -d '\n'` |
| `ANDROID_KEYSTORE_PASSWORD` | Android `.p12` 密码 | 对应 `local/private-signing/keystore.pass` 内容 |
| `APPLE_DEV_ID_P12_B64` | macOS `Developer ID Application` 证书（`.p12` Base64） | 从钥匙串导出带私钥 `.p12` 后 `base64 -i devid.p12 \| tr -d '\n'` |
| `APPLE_DEV_ID_P12_PASS` | 导出 `.p12` 时设置的密码 | — |
| `APPLE_NOTARY_API_KEY_B64` | **推荐** Apple 公证 API Key（Developer 职能 `.p8` Base64） | `base64 -i AuthKey_<KEY_ID>.p8 \| tr -d '\r\n'` |
| `APPLE_NOTARY_API_KEY_ID` | **推荐** App Store Connect API Key ID（10 位） | 与 `AuthKey_<KEY_ID>.p8` 文件名一致 |
| `APPLE_NOTARY_API_ISSUER_ID` | **推荐** App Store Connect Issuer ID（UUID） | App Store Connect 密钥页顶部 |
| `APPLE_NOTARY_APPLE_ID` | *备选* Apple ID 邮箱（仅未配置 `.p8` 时回退使用） | `<your-apple-id>` |
| `APPLE_NOTARY_TEAM_ID` | *备选* Apple Developer Team ID | `<your-team-id>` |
| `APPLE_NOTARY_APP_PASSWORD` | *备选* Apple ID App 专用密码 | 苹果开发者账户安全页生成 |

> 说明：公开日常 CI [`.github/workflows/ci.yml`](../.github/workflows/ci.yml) 不使用任何 Secret，任何 PR 与 `main` 推送都会自动执行；而 [`.github/workflows/release-demo.yml`](../.github/workflows/release-demo.yml) 不监听 `pull_request` / `pull_request_target`，外部 PR 无法触及上述凭证。

## 3. 日常触发与发版流程

1. **自动接力发布（推荐）**：
   - 在 `OrTTS-engine` 推送标签（例如 `v0.5.1`）或在 Actions 页面手动运行 `Build & Release Engine`（输入 `version=v0.5.1`，保持 `publish_demo_relay=true`）。
   - `OrTTS-engine` 完成 5 端编译并上传 Engine Release 后，自动向 `OrTTS-demo` 发送 `engine-release-ready` 事件，拉起 Linux / Android / Windows / macOS 构建与签名公证，最终产出 **Draft Release**。
2. **仅重打包 Demo（不重编引擎）**：
   - 在 `OrTTS-demo` 的 Actions 页面手动运行 `Relay Build & Draft Release`，指定已有的 `engine_tag`（如 `v0.5.0` 或 `v0.5.1`）与目标 `release_tag`；临时验证也可将 `require_signing` 设为 `false`。
3. **真机验收后上线**：
   - 从 Draft Release 下载目标端安装包，在物理机上完成麦克风录音克隆、语音合成听感与性能核验，确认无误后在 GitHub Release 页面点击 **Publish release**。
