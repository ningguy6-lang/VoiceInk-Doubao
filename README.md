<div align="center">
  <img src="VoiceInk/Assets.xcassets/AppIcon.appiconset/256-mac.png" width="160" height="160" />
  <h1>VoiceInk (Community Modified Edition)</h1>
  <p>基于 <a href="https://github.com/Beingpax/VoiceInk">Beingpax/VoiceInk</a> 开发的 macOS 语音转文字社区修改版：原生接入豆包语音识别（Doubao Seed ASR 2.0）、DeepSeek 云端动态模型，并面向本地自编译做了隐私与凭证优化。</p>

  [![License: GPL v3](https://img.shields.io/badge/License-GPL%20v3-blue.svg)](LICENSE)
  ![Platform](https://img.shields.io/badge/platform-macOS%2015.0%2B-brightgreen)
</div>

---

> [!IMPORTANT]
> **GPL-3.0 修改与归属声明（GNU GPL v3.0 §5(a)–(c)）**
>
> - 本项目是基于开源项目 **[Beingpax/VoiceInk](https://github.com/Beingpax/VoiceInk)**（原作者：Pax，基线提交 `7c87d2f5`）的**修改衍生版本**。
> - 本项目与原项目官方（`tryvoiceink.com`）无任何隶属、合作或官方背书关系。如需支持原作者或获取官方签名版本，请访问原项目仓库 [Beingpax/VoiceInk](https://github.com/Beingpax/VoiceInk)。
> - **修改日期**：`2026-11-28`
> - **开源协议**：本衍生作品整体继续遵循 **GNU General Public License v3.0（GPL-3.0）** 发布，完整协议见 [LICENSE](LICENSE)。

## 相对上游的主要修改（Modifications from Upstream）

1. **原生接入豆包语音识别（Doubao ASR）**
   - 新增 [DoubaoProvider.swift](VoiceInk/Infrastructure/Providers/Transcription/Cloud/DoubaoProvider.swift)，支持火山引擎大模型录音文件识别 **Doubao Seed ASR 2.0**（`volc.seedasr.auc`，Base64 提交 + 轮询查询）与 **Doubao BigASR Flash**（`volc.bigasr.auc_turbo`）。
   - 支持纯 `X-Api-Key` 鉴权、自动清洗前后空白/不可见字符/引号及误贴前缀，正确识别 `45000092` 鉴权通过响应并拦截 `45000000`/`45000010`/`45000030` 鉴权错误。
   - 在 Doubao 供应商详情面板提供可随时开关的 **识别选项**（均默认开启）：文本规范化（`enable_itn`）、自动标点（`enable_punc`）、语义顺滑（`enable_ddc`，自动去除“呃、嗯”等口头禅与口吃重复）。
   - **不含任何内置或硬编码 API Key**，所有密钥均由用户在界面中自行填写。
2. **原生接入 DeepSeek 云端润色（动态拉取模型）**
   - 在云端 AI 润色供应商中新增 **DeepSeek**，接口自动调用 `GET https://api.deepseek.com/models` 从云端动态获取可用模型列表（不写死模型名称），聊天补全走 `https://api.deepseek.com/v1/chat/completions`。
3. **云端供应商「测试连接」功能**
   - 在云端供应商详情面板中，保存密钥后提供 **测试连接** 按钮，可随时实测当前已保存密钥的连通性、耗时（ms）与接口报错详情。
4. **隐私与纯本地化精简**
   - 移除上游远程公告轮询（`AnnouncementsService` / `announcements.json`）、Sparkle 自动更新（`UpdaterViewModel` / `appcast.xml`）、GitHub CLI Star 引导、Polar 授权校验流程（`LicenseManager` / `PolarService`）、CloudKit 词典同步及 iCloud 钥匙串同步。
   - 保留所有本地核心功能与现有 OpenRouter 配置迁移逻辑（仅在用户配置了 OpenRouter 密钥时触发）。
5. **本地自编译（`LOCAL_BUILD`）免反复弹钥匙串密码优化**
   - 无 Apple 开发者证书使用临时签名（ad-hoc）本地编译时，macOS 旧版“登录”钥匙串会在每次读取/重编时反复弹出密码授权框。
   - 本分支在 `#if LOCAL_BUILD` 下将 API Key 存于本机当前用户独享权限（目录 `0700`、文件 `0600`）的 `~/Library/Application Support/com.prakashjoshipax.VoiceInk/local-credentials.json` 并配合内存缓存，彻底避免重复弹窗（正式签名的非 `LOCAL_BUILD` 构建仍使用本机 Data Protection Keychain，不经过 iCloud）。

## 核心功能

- 🎙️ **云端 & 本地多引擎转写**：支持豆包 Seed ASR 2.0、OpenAI、Groq、Deepgram、Gemini、Mistral 等云端服务，也保留了 Whisper / Parakeet (FluidAudio) / TranscribeCpp / Apple Speech 本地引擎。
- ✨ **可选云端/本地 AI 润色**：支持 DeepSeek（云端动态模型）、OpenAI、Anthropic、Gemini、OpenRouter、Ollama、本地 CLI 等。
- 🎯 **全局快捷键**：支持按住说话（Push to Talk）或点击切换录音，转写完成后自动粘贴到当前光标位置。
- ⚡ **模式与词典**：支持按应用/场景配置不同模式、自定义词汇与替换规则、历史记录管理与音频文件转写。

## 环境要求

- macOS 15.0 或更高版本
- Xcode（Swift 6.2+）与 Command Line Tools
- Git、CMake（首次构建 `whisper.xcframework` 时需要，可通过 `brew install cmake` 安装）

## 本地构建与使用

详细编译步骤请查看 [BUILDING.md](BUILDING.md)：

```bash
git clone https://github.com/ningguy6-lang/VoiceInk-Doubao.git
cd VoiceInk-Doubao
make local
open ~/Downloads/VoiceInk.app
```

### 配置豆包语音识别（Doubao）
1. 在火山引擎语音控制台开通 **录音文件识别大模型 2.0**（资源 ID：`volc.seedasr.auc`）并获取 `X-Api-Key`。
2. 打开 VoiceInk → **AI Models（AI 模型）→ Cloud → Doubao**，粘贴纯 `X-Api-Key` 字符串并点击 **Verify（验证）**。
3. 在 **Modes（模式）** 中选择 **Doubao Seed ASR 2.0**，并在 **设置 → 快捷键** 中配置你的录音快捷键。
4. 如需使用 **DeepSeek** 云端润色，同样在 **AI Models → Cloud → DeepSeek** 填入 DeepSeek API Key，验证通过后会自动拉取云端模型列表。

> **关于本地签名与辅助功能权限的说明**：无 Apple Developer 证书时，`make local` 默认会退回临时签名（ad-hoc），每次重新编译都会改变二进制哈希，需重新勾选辅助功能权限。**推荐在 macOS「钥匙串访问」里创建一个名为 `VoiceInk Local Signing` 的本地自签名“代码签名”证书**（详见 [BUILDING.md](BUILDING.md)），`make local` 会自动优先使用它签名，此后无论重编多少次都不需要再重新授权辅助功能。

## License

This project is licensed under the **GNU General Public License v3.0 (GPL-3.0)** — see the [LICENSE](LICENSE) file for the complete license text.

## Acknowledgments

This fork is built upon [Beingpax/VoiceInk](https://github.com/Beingpax/VoiceInk) created by **Pax**. All original upstream copyrights and acknowledgments remain intact:

### Upstream Core Technologies & Dependencies
- [VoiceInk](https://github.com/Beingpax/VoiceInk) by Pax — Original macOS voice-to-text application (GPL-3.0)
- [whisper.cpp](https://github.com/ggerganov/whisper.cpp) — High-performance inference of OpenAI's Whisper model
- [FluidAudio](https://github.com/FluidInference/FluidAudio) — Parakeet model implementation
- [TranscribeCpp for Swift](https://github.com/Beingpax/Transcribe-cpp-swift) — SwiftPM distribution of [transcribe.cpp](https://github.com/handy-computer/transcribe.cpp)
- [SenseVoice Small](https://huggingface.co/FunAudioLLM/SenseVoiceSmall) by FunAudioLLM / Alibaba — Available under the [FunASR Model Open Source License Agreement](https://github.com/modelscope/FunASR/blob/main/MODEL_LICENSE)
- [KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts) — User-customizable global keyboard shortcuts
- [LaunchAtLogin](https://github.com/sindresorhus/LaunchAtLogin) — Launch at login functionality
- [MediaRemoteAdapter](https://github.com/ejbills/mediaremote-adapter) — Media playback control during recording
- [ZIPFoundation](https://github.com/weichsel/ZIPFoundation) — Archive compression and extraction
- [Swift Atomics](https://github.com/apple/swift-atomics) — Low-level atomic operations for Swift
