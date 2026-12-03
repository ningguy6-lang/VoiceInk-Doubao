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
   - **Doubao Seed ASR 2.0** 支持录音时通过 WebSocket 实时转写，也支持录音结束后提交文件（`volc.seedasr.auc`）。**Doubao BigASR Flash** 提供文件识别（`volc.bigasr.auc_turbo`）。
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

6. **WebDAV 完整备份与恢复**
   - 在「设置 → 备份」的「完整备份」一行点「备份与恢复…」，保存位置可选 WebDAV 或「这台 Mac」。WebDAV 提供目录连接测试。两种位置都支持本机加密的 `.vibak` 和普通 ZIP。普通 ZIP 中的服务商密钥、转写文本和录音可直接读取。
   - 上传前会在这台 Mac 上暂存打好的文件。断线或取消后，重新打开备份窗口可重传同一份文件，也可把它另存到本机。遇到同名远端文件时，软件会逐字节核对，再决定是否标记上传成功。
   - 备份包含 VoiceInk 的设置、模式、快捷键、词典与替换规则、两套豆包密钥及其他服务商凭据、历史、统计、录音、自定义提示音和应用管理的本地模型。在「恢复」或新 Mac 的首次设置页面选中备份，点「校验并预览」查看记录、录音和凭据数量。确认后退出并重新打开应用即可恢复。
   - 加密使用 libsodium 的 Argon2id 和 XChaCha20-Poly1305 secretstream。请另行保管备份密码。文件头记录了格式版本和加密方案，后续更换写入方案时可保留旧备份的读取器。新 Mac 上的麦克风、辅助功能权限由 macOS 单独管理。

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
1. 在火山引擎语音控制台开通需要的文件或流式识别服务，获取对应项目的 `X-Api-Key`。
2. 打开 **模型目录 → 云端 → Doubao**，分别在 **文件识别密钥** 和 **流式识别密钥** 中验证并保存对应的密钥。已有密钥会继续用于文件识别。流式密钥留空时会共用文件密钥，可点击 **测试共用密钥** 确认流式权限。若开通了并发版，请在 **流式资源 ID** 中选择对应版本。
3. 在同一窗口顶部的 **录音识别方式** 选择 **文件识别** 或 **实时流式**。设置作用于显示的当前模式，从下次录音生效。选择流式会使用 Seed ASR 2.0，流式失败时可用已保存的文件密钥重试。
4. 如需使用 **DeepSeek** 云端润色，同样在 **AI Models → Cloud → DeepSeek** 填入 DeepSeek API Key，验证通过后会自动拉取云端模型列表。

> **本地签名与辅助功能权限**　首次运行 `make local` 或 `make local-build` 会选定代码签名证书，并在这台 Mac 上保存其指纹。后续构建沿用该证书，证书或私钥缺失时会停止。使用同一证书更新，一般可以沿用已有的辅助功能授权。从临时签名或其他证书切换时，macOS 可能要求再次确认。[本地证书的创建和选择方法](BUILDING.md)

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
