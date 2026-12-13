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
> - **修改日期**：`2026-11-28`，最近一次选择性合并于 `2026-12-12`
> - **开源协议**：本衍生作品整体继续遵循 **GNU General Public License v3.0（GPL-3.0）** 发布，完整协议见 [LICENSE](LICENSE)。

## 2026-12-13 工作台

在「工作台」顶部选择要编辑的模式。左侧设置启动方式，右侧选择识别模型和输出方式。切换编辑对象不会改变当前使用的模式。要切换当前模式，请点「设为当前」。

| 想做的事 | 操作位置 |
| --- | --- |
| 给模式起名 | 点标题旁的「改名」，输入名称后按回车。自定义名称会保留，想跟随处理方式变化时再点「改名 → 恢复自动命名」。 |
| 一个录音键调用多个动作 | 选「新建模式 → 智能动作」，导入脚本或快捷指令，按录音键直接说出一件事。 |
| 用一句话添加提醒 | 选「新建模式 → 语音提醒」，选择通用 AI 模型，绑定专属录音键，点「创建并启用」。 |
| 让 AI 填写脚本参数 | 在「智能动作」里导入能接收 JSON 的脚本。AI 自动填写数据，无需配置字段。 |
| 更换模式图标 | 点标题左侧的图标，选择符号或表情。之后可在同一处「恢复自动图标」。 |
| 直接启动某个模式 | 在「专属录音键」绑定按键。按键会跳过应用和网站匹配。 |
| 单独调整一个模式的按法 | 在专属键下方选择手势。改动只影响这个模式，点「恢复跟随」可重新使用默认手势。 |
| 根据应用或网站选模式 | 在「自动匹配」添加规则。用通用录音键启动，未匹配时优先使用默认模式。 |
| 设置主键、备用键和默认手势 | 打开右上角「通用快捷键 → 开始录音」。仅使用专属键时可留空主键。 |
| 取消、指令切分、回车结束并发送 | 打开「通用快捷键 → 录音中」。 |
| 粘贴上次结果、重新识别、快速历史或词典 | 打开「通用快捷键 → 常用操作」。 |

顶部标签和标题会预览正在编辑的处理方式。看到「更改未保存」时，录音仍使用上一次保存的设置。补全配置后会自动保存，也可以点「撤销更改」。已创建模式的手动改名和图标选择单独保存。

选择「双击启动」后，连按两次进入免提，再按一次结束。开启「按住说话，松开结束」后，第二下按住满 0.5 秒，松开结束。双击后麦克风还在启动时，用同一个键再按住满 0.5 秒也能接管录音。松开时如果麦克风还没准备好，就取消本次启动。双击间隔从第一次松开算到第二次按下，默认 0.7 秒，可在 0.3 至 1.5 秒之间调节。

录音中可在录音条选择模式，或按 ⌥1 至 ⌥9、⌥0，依次对应前十个已启用的模式。在「调整顺序」中可拖动或点箭头调整自动匹配优先级和数字键顺序。临时切换只改变本次的文字处理和输出，识别模型保持不变。手动选择优先于语音触发词。结束或取消录音会清除本次选择，语音追问期间不切换模式。

### 智能动作

1. 选「工作台 → 新建模式 → 智能动作」。也可以在已有模式的「处理与输出 → 脚本与指令」中切到「AI 自动选择」。每个模式都有独立的动作库，切回「指定脚本或快捷指令」后仍保留。
2. 点「添加动作」，填写动作名称和可选的用途，选择本机快捷指令、脚本文件或内联代码。点「导入」可批量选择本机快捷指令或脚本文件，也能从已有脚本模式复制。导入前可以直接改名。复制后两边独立编辑。给名称相似的动作写清用途，方便模型区分。
3. 选择通用 AI 模型，创建并启用模式。使用这个模式的录音键，直接说出需求。AI 一次选择一个动作，同时提取数据。
4. 如需检查结果，可以展开「用文字预览（可选）」。预览不会执行动作。

新建的智能动作库包含「添加提醒事项」。例如说“下午五点提醒我拿快递”，事项和时间齐全时会直接添加到系统提醒事项。第一次运行可能需要允许自动化。要用“今天下午三点定个闹钟”，需先添加能设闹钟的快捷指令或脚本，并命名为「设置闹钟」。名称用于匹配，具体能力取决于绑定的动作。

每次只允许执行一个已启用的动作。模型返回无匹配、未知动作或多项结果时不执行。参数不完整或校验失败时可以补充或取消。自定义动作默认运行前确认，可在动作编辑页单独关闭。AI 可能选错，涉及发消息、删除文件或付款的动作请保留确认。

文字预览和实际选择都会调用所选模型，云端模型可能按用量计费。请求包含口述文字、本地时间和时区，以及已启用动作的名称、用途和字段定义。脚本、文件路径、固定参数、剪贴板、选中文字和屏幕内容不会附在请求中。请勿把密钥等敏感内容写在名称、用途和字段中。所选脚本或快捷指令自身的数据访问由它的实现决定。

### 脚本和快捷指令的运行时限

在「工作台 → 处理与输出 → 脚本与指令」设置「运行时限」。选择「AI 自动选择」时，打开动作库中的某个动作即可单独设置。每个模式、每个动作中的快捷指令、脚本文件和内联代码各自记住时限。试跑与正式执行使用同一设置。

- **自动**是新旧配置的默认选项。脚本运行满 15 秒、快捷指令运行满 30 秒时提醒一次。选择「继续等待」或忽略提醒都会继续本次执行，不会重新运行。
- **自定义超时**可设置 1 至 86400 秒，也可以直接选择常用时长。达到时限后 VoiceInk 会停止等待并终止本次启动的进程。
- **不限时间**会等到任务完成或手动停止，期间不弹出超时提醒。

运行超过一秒的任务可从工作台顶部或菜单栏的「运行中」按名称和启动时间单独停止。停止无法撤销已经完成的操作，已转交其他应用处理的工作也可能继续。退出 VoiceInk 时会取消仍在等待的任务。

### 给 Codex 写智能动作脚本的约定

脚本文件名会作为动作名，导入时可以改名。应用不扫描脚本来猜参数。建议用清楚的名称，写好脚本后放在固定位置，在「动作库 → 导入 → 批量选择脚本文件」选中它。文件由本机直接运行，导入后请保留原文件。

可以直接告诉 Codex “给 VoiceInk 智能动作写一个记录开销的脚本，按项目 README 的 JSON 约定接收输入。缺少项目或金额时停止，不写入记录。”

- 脚本从标准输入读取一份 UTF-8 JSON 对象。快捷指令通过「快捷指令输入」收到相同 JSON 文本。内联代码和脚本文件也能读取环境变量 `VOICEINK_PARAMS_JSON`。
- JSON 是一层键值对，值均为字符串。示例为 `{"item":"咖啡","amount":"35"}` 和 `{"title":"拿快递","time":"2026-12-14 17:00"}`。无参数时为 `{}`。时间按本机时区，使用 24 小时制，金额和数量不带单位。
- 常用键有 `title`、`time`、`item`、`amount`、`count`、`note`、`text`、`query`。需要特殊键时可以在动作的可选用途里说明。模型只看名称、用途和已有字段定义，无法知道代码中私有的命名。脚本应先验证必需字段再执行，对缺项以非零状态退出。不能把输入当作代码或命令执行。
- 示例 [记录开销.py](Examples/智能动作/记录开销.py) 需要 Python 3。说“喝咖啡花了 35 元”，确认后将一条记录追加到 `~/Documents/VoiceInk/开销记录.txt`。脚本不连接网络。
- 旧动作库里原来直接收到口述文本的脚本，现在也从标准输入接收 JSON，原文仍可从 `VOICEINK_TRANSCRIPT` 获取。已有明确字段的动作保留字段校验。下方的指定脚本模式保留原有输入方式。

### 指定脚本模式的语音提醒和参数

说“明天下午三点提醒我去银行”，确认窗口会显示事项“去银行”和明天的具体日期、15:00。核对或修改后点「添加提醒」，写入系统「提醒事项」的默认列表。首次使用时，macOS 可能会询问是否允许自动化。也可以在「内联代码 → 内置模板」中选择「语音提醒」。

展开「用文字预览（可选）」并输入文本，点「预览参数」即可检查提取结果，不会执行脚本。预览和每次录音提取都会调用一次所选大模型，云端服务可能按用量计费。提取请求包含口述文本、参数定义和本地日期时间信息，不附带脚本、路径、固定参数、剪贴板、选中文字或屏幕内容。语音识别仍使用所选的识别模型。

自定义参数可以使用文本、日期时间和数字三种类型。每项都要有值，变量名使用小写字母、数字和下划线，以字母开头。时间按本地时区表示，例如 2026-12-14 15:00。缺项时可在确认窗口补全。模型出错或取消时不会运行，也不会将原始口述直接交给脚本。

| 目标 | 如何取得参数 |
| --- | --- |
| 快捷指令 | 用「从输入中获取词典」读取快捷指令收到的 JSON 文本，按变量名取值。 |
| 内联代码 | 标准输入为 JSON。也可以读取环境变量，如 `"$VOICEINK_ARG_TITLE"` 和 `"$VOICEINK_ARG_TIME"`。 |
| 脚本文件 | 支持相同的标准输入和环境变量。附加参数可填写 `--title {{title}} --at={{time}}`，每个占位符按单个参数传递。 |

请先核对脚本内容，按普通数据处理参数，避免将其作为代码执行。确认前可随时取消。现有模式默认沿用原输入方式。

## 2026-12-13 输入与隐私

- 普通转写直接键入，旧版的默认粘贴和 AppleScript 粘贴会自动改为直接键入。远程桌面键入仍可用。两种方式都不读取、缓存或恢复系统剪贴板。
- 在「偏好设置 → 粘贴与输出」可以关闭「输入失败时将转写结果复制到剪贴板」。默认开启。只有确认一段新转写未能开始键入时，才会用这次文字替换本机剪贴板。其他本机应用可能读取该文字。空白、取消、切换应用、部分键入都不会触发复制或自动发送。系统发出按键后，个别应用仍可能忽略输入，此时不会覆盖剪贴板。
- 重新识别和快捷指令返回的结果可以在通知上点「复制」。自行添加的脚本与快捷指令仍按其自身逻辑运行。
- 录音和 AI 处理不截取屏幕、不进行 OCR、不需要录屏权限。词典使用已保存的词条。新模式默认关闭「读取选中文字」，旧模式保留已有的选中文字设置。开启后，所选 AI 会收到通过辅助功能获取的选中文字，取不到就跳过。

## 2026-12-12 更新

选择性移植了 [VoiceInk v2.30 的部分改动](https://github.com/Beingpax/VoiceInk/commit/baf4556c6d62d70d2f85d4526f39bca26d362c0f)，保留本分支的豆包、DeepSeek、蓝牙恢复、备份和本地签名流程。未引入上游授权、远程公告、自动更新或按应用追踪。

- **首页与使用统计**。首页显示当前模式、录音快捷键和近七天走势。使用统计可切换今天、最近七天、最近三十天、今年和全部时间，查看活跃时段、热力图、模型用量与耗时。两页共用已有的本地统计记录。节省时间是按每分钟键入 40 词再扣除录音时长得到的估算值。
- **模型中心**。分开管理语音识别、AI 后处理和自定义接口。可按模型名称或服务商搜索，也可以只看本机、云端或已配置的服务。打开 DeepSeek 面板不会自动刷新列表。使用云端模型时，相应的音频、文本和已启用的上下文仍按原有设置交给所选服务商。
- **应用内搜索**。在主窗口按 ⌘K 可查找页面、设置、模式和内置服务商的模型。搜索在本机完成，关闭后丢弃检索词和索引。历史正文在历史页单独搜索。全局搜索不会读取剪贴板、录音、词典条目、密钥或自定义接口地址来建立索引。
- **历史记录**。在详情里展开「对比改动」可查看已有的 AI 处理前后差异。若还要查看文本清洗和替换的变化，可去「历史记录 → 历史设置」开启「保留识别原文以对比改动」。默认关闭，启用后仅保存有差异的新原文，立即清理模式下不保存。关闭开关不会删除旧记录。原文可能包含被替换的内容，会进入完整备份，普通 ZIP 中可直接读取。查看转写和 AI 结果时不会自动加载 Markdown 图片。
- **系统与音频**。修正含 error 的网址识别。兼容 macOS 27.3 的分级授权提示，权限不足时停止键入并显示提示。麦克风切换失败时先尝试回退，系统音频服务停止后才提供手动重启选项。「麦克风与音频」里的扬声器按钮可分别调节开始和结束提示音。

### 余额与费用

在「模型中心」或「使用统计」点击「余额与费用」，也可以按 ⌘K 搜索「账单」。选择服务商后点击「查询」。只有下表列出的内置服务可以查询。账单可能包含其他应用和成员的用量，数据有延迟。应用不根据本地录音时长或 Token 数估价。

| 服务商与官方说明 | 可以查到的金额 | 查询凭证 |
| --- | --- | --- |
| [DeepSeek](https://api-docs.deepseek.com/zh-cn/api/get-user-balance/) | 可用余额、充值余额和赠金。官方余额接口未提供历史消费 | 已配置的 API Key |
| 火山引擎（豆包）的[账户余额](https://docs.volcengine.com/docs/BillingCenter/QueryBalanceAcct-Queryuseraccountbalanceinformation?lang=zh)和[产品账单](https://docs.volcengine.com/docs/BillingCenter/ListBillOverviewByProd-PageInquiryBillOverview-ProductSummaryInformation?lang=zh) | 整个云账户当前余额和可见产品按月汇总的消费应付额，含其他云产品，不含退款及调账。无法据此推算语音资源包余量 | 火山引擎 AK/SK，可附临时 Security Token。建议只授权 QueryBalanceAcct 和 ListBillOverviewByProd。语音密钥不能用于计费查询 |
| OpenRouter 的[密钥用量](https://openrouter.ai/docs/api/reference/limits)和[账户额度](https://openrouter.ai/docs/api/api-reference/credits/get-remaining-credits) | 密钥当日、当月和累计使用额以及剩余限额。账户剩余额度由官方累计购买额减去累计使用额得到 | 普通 API Key 查自身用量，Management API Key 查账户 |
| [OpenAI](https://developers.openai.com/api/reference/resources/admin/subresources/organization/subresources/usage/methods/costs) 和 [Anthropic](https://platform.claude.com/docs/en/api/http/beta/organization/analytics/cost/list) | 组织 API 月度费用。Anthropic 使用 Beta 接口，返回折扣后、抵扣赠金前的金额 | 对应平台的 Admin API Key |
| [Mistral](https://docs.mistral.ai/api/endpoint/beta/admin/billing) | 本月计入组织支出限额的金额及限额 | Admin API Key |
| [Deepgram](https://developers.deepgram.com/reference/manage/billing/list) | 项目余额。多个项目时需要输入项目 ID | 已配置且有项目余额读取权限的 API Key |
| Soniox 的[余额](https://docs.soniox.com/api-reference/organization/get_organization_balance)和[月度账单](https://docs.soniox.com/api-reference/organization/get_organization_monthly_usage) | 组织当前预付余额、赠金、已用预付款和月度费用 | Organization API Key |
| [xAI](https://docs.grok.com/developers/rest-api-reference/management/billing) | 团队预付账面金额（保留官方正负号）和月度费用 | 团队 ID 和 Management API Key |

可选月份的接口支持本月和上月。火山引擎按北京时间划分，其他可选月份的接口按 UTC 划分。切换月份只影响消费查询，余额始终为查询时的余额。金额按币种分别展示。未取得有效数据时显示原因。

仅手动查询时访问所选服务商的官方 HTTPS 域名，不访问自定义接口，不跟随重定向，也不发送录音、转写和提示词。建议使用权限最小的只读凭证。在查询窗口临时填写的密钥与返回的账单不写入配置、日志和备份。关闭窗口或切换服务商会取消未完成的查询并清空结果。模型中心原来保存的普通密钥仍遵循原有备份规则。

## 相对上游的主要修改（Modifications from Upstream）

1. **原生接入豆包语音识别（Doubao ASR）**
   - **Doubao Seed ASR 2.0** 支持录音时通过 WebSocket 实时转写，也支持录音结束后提交文件（`volc.seedasr.auc`）。**Doubao BigASR Flash** 提供文件识别（`volc.bigasr.auc_turbo`）。
   - 支持纯 `X-Api-Key` 鉴权、自动清洗前后空白/不可见字符/引号及误贴前缀，正确识别 `45000092` 鉴权通过响应并拦截 `45000000`/`45000010`/`45000030` 鉴权错误。
   - 在 Doubao 供应商详情面板提供可随时开关的 **识别选项**（均默认开启）：文本规范化（`enable_itn`）、自动标点（`enable_punc`）、语义顺滑（`enable_ddc`，自动去除“呃、嗯”等口头禅与口吃重复）。
   - **不含任何内置或硬编码 API Key**，所有密钥均由用户在界面中自行填写。
2. **原生接入 DeepSeek 云端润色（动态拉取模型）**
   - 在云端 AI 润色供应商中新增 **DeepSeek**，验证密钥或手动刷新时调用 `GET https://api.deepseek.com/models` 从云端动态获取可用模型列表（不写死模型名称），聊天补全走 `https://api.deepseek.com/v1/chat/completions`。
3. **云端供应商「测试连接」功能**
   - 在云端供应商详情面板中，保存密钥后提供 **测试连接** 按钮，可随时实测当前已保存密钥的连通性、耗时（ms）与接口报错详情。
4. **隐私与纯本地化精简**
   - 移除上游远程公告轮询（`AnnouncementsService` / `announcements.json`）、Sparkle 自动更新（`UpdaterViewModel` / `appcast.xml`）、GitHub CLI Star 引导、Polar 授权校验流程（`LicenseManager` / `PolarService`）、CloudKit 词典同步及 iCloud 钥匙串同步。
   - 保留所有本地核心功能与现有 OpenRouter 配置迁移逻辑（仅在用户配置了 OpenRouter 密钥时触发）。
5. **本机密钥与 1Password**
   - 本地签名版可以在「通用与备份」开启 1Password 保护。先安装官方 CLI，在 1Password「设置 → 开发者」启用 [CLI 集成](https://www.1password.dev/cli/app-integration/)，需要指纹时再开启 Touch ID。重启 VoiceInk 完成授权。首次启用时，应用在 1Password 的默认私人保险库创建并回读「VoiceInk 主密钥」，验证成功才替换本机凭据文件。
   - 本机 API 密钥保存在 `~/Library/Application Support/com.prakashjoshipax.VoiceInk/local-credentials.json`（目录 `0700`、文件 `0600`）。启用后文件采用 AES-256-GCM 加密。以后每次启动向 1Password 读取一次主密钥，进程内复用已解锁的凭据。请保留原主密钥，旧版本无法读取加密后的文件。未启用的本地构建沿用原文件格式，非 `LOCAL_BUILD` 构建使用本机 Data Protection Keychain。

6. **WebDAV 完整备份与恢复**
   - 打开「通用与备份 → 完整备份 → 备份与恢复…」，选择 WebDAV 或「这台 Mac」。macOS 自带的 `ditto` 负责压缩。加密备份在本机临时目录中打包后再加密为 `.vibak`。新建的普通 ZIP 含可直接读取的转写和录音，排除服务商密钥，恢复时保留本机密钥。旧 ZIP 可能含有密钥，请妥善保管。
   - 在 WebDAV 中打开「使用 1Password」，点击「首次设置…」可将 HTTPS 目录、用户名、登录密码和备份加密密码存入独立的「VoiceInk 备份」条目。新加密密码留空可自动生成，恢复旧备份请用原密码。远程加密备份一次取齐两种密码，恢复时从列出目录到预览最多复用五分钟。测试连接和重试上传只取登录信息。关闭开关可手动输入密码。
   - 上传前会在这台 Mac 上暂存打好的文件。断线或取消后，重新打开备份窗口可重传同一份文件，也可把它另存到本机。遇到同名远端文件时，软件会逐字节核对，再决定是否标记上传成功。
   - 加密备份包含 VoiceInk 的设置、模式、快捷键、词典与替换规则、两套豆包密钥及其他服务商凭据、历史、统计、录音、自定义提示音和应用管理的本地模型。在「恢复」或新 Mac 的首次设置页面选中备份，点「校验并预览」查看记录、录音和凭据数量。确认后退出并重新打开应用即可恢复。
   - 加密使用 libsodium 的 Argon2id 和 XChaCha20-Poly1305 secretstream。请另行保管备份密码。文件头记录了格式版本和加密方案，后续更换写入方案时可保留旧备份的读取器。新 Mac 上的麦克风、辅助功能权限由 macOS 单独管理。

## 核心功能

- 🎙️ **云端 & 本地多引擎转写**：支持豆包 Seed ASR 2.0、OpenAI、Groq、Deepgram、Gemini、Mistral 等云端服务，也保留了 Whisper / Parakeet (FluidAudio) / TranscribeCpp / Apple Speech 本地引擎。
- ✨ **可选云端/本地 AI 润色**：支持 DeepSeek（云端动态模型）、OpenAI、Anthropic、Gemini、OpenRouter、Ollama、本地 CLI 等。
- 🎯 **全局快捷键**：支持按住说话（Push to Talk）或点击切换录音，转写完成后直接键入到当前光标位置。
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
2. 打开 **模型中心 → 语音识别 → Doubao**，分别在 **文件识别密钥** 和 **流式识别密钥** 中验证并保存对应的密钥。已有密钥会继续用于文件识别。文件和流式密钥独立保存。流式密钥留空时，不会自动使用文件密钥连接流式接口。若开通了并发版，请在 **流式资源 ID** 中选择对应版本。
3. 在同一窗口顶部的 **录音识别方式** 选择 **文件识别** 或 **实时流式**。设置作用于显示的当前模式，从下次录音生效。选择流式会使用 Seed ASR 2.0，流式失败时可用已保存的文件密钥重试。
4. 如需使用 **DeepSeek** 云端润色，同样在 **模型中心 → AI 后处理 → DeepSeek** 填入 DeepSeek API Key，验证通过后会自动拉取云端模型列表。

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
