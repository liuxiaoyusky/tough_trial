# Tough Trial 产品规格入口

状态：当前产品规则与实现边界，更新于 2026-12-14。

先读本页和仓库根目录的 `CLAUDE.md`（`AGENTS.md` 是它的软链接），再读对应的详细规格。这里列出当前规则；下方的日期记录保留历史决定和验收，不自动代表当前行为或所有平台已验收。规格获批、代码存在、自动测试通过、设备安装和人工交互验收是不同状态。实现与设备状态以链接的 QA 和当前源码为准。

## 当前产品

Tough Trial 是原生 SwiftUI iPhone 应用和原生 Mac 客户端，包含五个核心面：

- `今天` 默认进入今日执行，保持安静，不显示任务分类或 Dreaming 建议。用户也可主动[抽一张卡或休息](superpowers/specs/2026-12-14-focus-card-and-capture-workbench-zh.md)，切换视角不改变计时或排期。
- `任务` 用于查看目标、任务结构、历史、未来安排和终点。
- `助手` 提供多会话对话、网页搜索和阅读、本机资料查询及计划草稿。
- `回想` 基于真实执行记录进行每日文字或手写反思。可主动打开[成就卡](superpowers/specs/2026-05-30-tough-trial-interaction-redesign-design-zh.md#成就卡)查看本机历史进度。
- `随手记` 接收文字、听写和媒体，包含账本与整理后的笔记。资料工作台可阅读原文、讨论、保存想法并确认转为行动。

转录、我的资料、联系人和财务等属于可独立启停的其他模块，不因此成为额外核心面或任务类型。

### 任务视图与执行

任务页使用四个并列视图：列表、结构、时间、鱼骨。成长树属于结构视图。展示用的“未分类”根是布局，不是任务数据。任务分类可选，使用目标、承诺、维护或未分类；分类与父子关系、结构上下文分开，执行时不展示分类。

同一时刻只运行一个任务计时。开始或继续另一任务时，在同一事务中暂停先前执行段并保留已用时间。完成会结束该任务当前计时；撤销恢复业务状态，但不删除已结束执行事实，也不自动重开计时。跨设备执行冲突须明确处理，不静默改写历史。

### 任务文档写入规则

任务使用连续文档输入，首段是标题，后续段落是可选正文。内容继续映射到既有 `title` 和 `note` 字段，不为编辑另建任务模型。分类 `kind` 是可选字段。

编辑已有任务保留原任务 ID、层级和上下文、创建时间、状态、完成时间、来源、排期及执行历史。普通编辑只写入有变化的标题、正文或分类，使用专门入口可另行调整精力档与最小第一步；值完全相同的保存不改变 `updatedAt`。分类只在用户明确修改时变化；普通文档编辑不得移动任务。

保存使用打开编辑时的任务版本作为基线。任务已从另一入口更新时，旧草稿不能覆盖新版本，应保留输入并让用户核对。保存、撤销和任务/日程变更回执必须保留前后值；撤销遇到后续修改或新增执行事实时不能覆盖这些新事实。多项写入必须全有或全无；以稳定请求 ID 重试不得重复应用。

重复规则绑定独立模板。通用任务编辑器不能修改规则任务的标题或正文；规则编辑使用专用入口，并从下一天生效，当前发生项与既有历史保持不变。

上述写入规则是当前任务文档合同。任务工作区与领域事务的回归检查见 [文档式任务输入验收](qa/2026-09-12-task-document-input.md)、[任务操作验收](qa/2026-10-21-task-actions.md)及对应测试；设备 UI 验收状态以 QA 中逐项记录为准。

### 助手授权边界

助手默认低摩擦对话。只读查询可以按需执行；明确要求的日程修改默认一次原子应用，在聊天展示实际变更并提供撤销。可选严格模式要求先确认具体变更。讨论、只读问题、Dreaming 和信息不足都不授权写入。账本分类始终需人工确认；外部副作用必须获得对目标和范围的明确授权。网页能力限于搜索、读取、引用和用户控制的 WKWebView 浏览，不自动点击或提交网页。

### 重复规则当前实现范围

当前规则只支持每天生成一条无提醒时间的独立当日 `V2PlanItem`。按规则时区计算当地日期并以规则/日期确定发生项 ID；默认时区为 Asia/Hong_Kong。创建当日生效；编辑、暂停、恢复和结束从次日生效。打开应用时补生成当天实例，不批量回填过去日期。完成、今天没做和恢复作用于当日实例，不把稳定任务模板永久标记为已完成。生成、状态变化和规则版本不得重置已有实例或执行历史。

每周规则、法定节假日、提醒时间、奖励、账单模板和结构化计划值不属于当前实现范围。详细合同见 [每日规则自动生成](superpowers/specs/2026-11-05-daily-rules.md)；这不等于所有设备均完成安装或人工验收。

### 本机数据与两条同步通道

本机是业务数据的首要存储。保留原应用标识、数据目录和钥匙串凭据。备份与双向同步是不同能力。

1. **任务与日程**通过用户选择的私有 GitHub 仓库中的 Markdown 日程文件同步任务、关系、排期、执行记录和当前协议元数据。个人开发版还同步探索的问题、想法及关联树根，探索记录至少需要 v6。首次写入任务精力档或最小第一步时升级到 v7，移除字段后保留版本。只看成就卡不升级日程。支持离线本地使用、稳定 ID 合并、冲突处理和同步状态。凭据留在本机。不得把这条通道称为全域数据同步。
2. **随手记来源记录**使用独立版本协议同步原文修订、被引用的原始附件和导入来源，沿用现有私有 GitHub 数据仓库。冲突分支保留并由用户选择；校验附件后原子应用。随手记同步状态与任务/日程状态相互独立。资料的阅读进度、想法与讨论、派生笔记、账本、AI 整理结果和凭据留在本机。用户确认转出的任务或探索问题走任务与日程通道。

第二条通道的当前 QA 记录了开发版 56 的三端内容核对；iPhone 安装后受锁屏影响，未确认该版本启动后的完整验收。详见 [随手记三端自动同步验收](qa/2026-11-18-capture-sync.md)。不得把设计批准或代码测试写成设备验收通过。

### 个人开发版与发布

用户个人 Mac、Mac mini 与 iPhone 使用包含完整功能的 Debug 开发构建。不得设置 `TOUGH_TRIAL_APP_STORE` 或使用商店发布裁剪流程安装这些设备。覆盖更新前备份，保留 bundle ID、数据目录和钥匙串，不卸载或重置资料来切换构建渠道。App Store 或 TestFlight 发布是单独明确任务。构建成功不证明已安装、启动或通过交互验收。

## 已确认设计

- [探索问题与成长树](superpowers/specs/2026-11-19-exploration-tab.md) · 个人问题的独立入口与转树流程。

## 当前详细规格索引

- [交互重设计与任务视图](superpowers/specs/2026-05-30-tough-trial-interaction-redesign-design-zh.md)
- [通用助手](superpowers/specs/2026-08-17-tough-trial-general-assistant-design-zh.md)
- [AI 日程与任务同步](superpowers/specs/2026-09-07-ai-schedule-and-sync-design-zh.md)
- [随手记与账本](superpowers/specs/2026-09-09-unified-capture-and-ledger-design-zh.md)
- [Mac 客户端与同步边界](superpowers/specs/2026-09-16-macos-sync-ontology-design-zh.md)
- [成长树](superpowers/specs/2026-10-20-growth-tree-interaction-design.md)
- [任务操作与跨视图联动](superpowers/specs/2026-10-21-task-actions-and-navigation.md)
- [活动标签与长期方向树](superpowers/specs/2026-10-22-activity-tags-and-direction-tree-design.md)
- [GitHub 同步连接流程](superpowers/specs/2026-11-03-github-sync-flow.md)
- [每日重复规则](superpowers/specs/2026-11-05-daily-rules.md)
- [随手记原文与附件同步](superpowers/specs/2026-11-18-capture-sync-design-zh.md)
- 当前视觉角色与组件约定见 [`design-system.md`](design-system.md)。

若详细规格保留了更早的决定，以本页当前合同和明确注明“替代/修订”的后续决定为准。历史规格和验收记录用于追踪来源，不会自动恢复已被替代的行为。

## 仓库实现入口

- `Sources/ToughTrialV2Core/`：共享任务、日程、执行、同步和各领域规则。
- `Sources/ToughTrialAppShared/`：iPhone 与 Mac 共用的任务草稿、保存和撤销服务。
- `Sources/ToughTrialV2App/`：iPhone SwiftUI 应用与共享视图。
- `Sources/ToughTrialMacApp/`：原生 Mac 外壳及 Mac 专属适配。
- `Sources/FocusTimelineCore/`：兼容领域代码。
- `Tests/` 和 `Checks/`：单元、集成、设备/UI 测试及可执行核心检查。
- `docs/qa/`：按功能保留验证结果、未通过项和设备验收缺口。
- `docs/roadmap.md` 与 `docs/feature-map.json`：当前排期和功能映射。

AI 开发的工作区登记、测试留痕和完成规则见 `CLAUDE.md`。以下日期内容是历史决策与专项记录。

## 历史决策与专项记录

2026-11-18 用户批准三端随手记自动同步：原文完整修订、被引用附件及导入来源使用独立版本协议，沿用现有私有 GitHub 数据仓库；冲突保留双方，校验附件后原子落地。任务通道与本地账本、AI 整理结果保持独立。详见 [随手记同步设计](superpowers/specs/2026-11-18-capture-sync-design-zh.md)。本条更新此前“随手记仅本机”的交付范围；完成情况以本轮验收记录为准。

2026-11-17 随手记阅读改版（用户批准实施）：记录列表显示标题、日期与两行摘要，打开已有记录默认进入 Markdown 阅读态，支持标题、列表、引用、代码与表格；正文默认 18pt，可调整字号，Mac 限制正文宽度，iOS 适配系统动态字体。明确点击「编辑」才改原文，提供预览、保存与取消；阅读与取消不能改写来源、附件或修订。原文仍是唯一持久化内容，不保存渲染结果，也不扩大随手记的同步范围。用户自用的本机 Mac、Mac mini、iPhone 统一使用完整功能的 Debug 开发构建；商店裁剪与发布路径不适用于这些设备，更新保留原数据和账号配置。

2026-10-25 用户明确要求助手创建 iPhone 自带「时钟」的闹钟，替代此前默认 AlarmKit 创建路径。通过专用快捷指令桥接，实际回执后才报告成功，五分钟真机测试须由用户确认听到铃声。10/25 真机助手创建五分钟后闹钟，用户确认 16:12 实际听到手机响铃；TestFlight 1.0（43）已发布并安装到用户手机。详见 [助手闹钟](superpowers/specs/2026-10-24-assistant-alarms.md)。

2026-10-24 用户批准助手接入 AlarmKit 闹钟并发布 TestFlight；10/25 用户反馈未听到铃声，系统 alerting 状态不构成声音验收。

2026-10-23 发布收敛：Mac/TestFlight 主入口保留「今天、任务、助手、更多」，其余业务入口移入更多并标记「开发中」，仍保留原数据与能力。iOS 对旧导航做一次 v2 收敛，之后保留用户自定义；Mac 固定精简侧栏，设置仍独立可达。复用现有 App Icon 图案补齐 macOS 图标。用户批准正式商店首发暂不开放助手：商店包只开放「今天、任务、更多」及任务文件/GitHub 同步和必要设置；语音、AI 分类、转录、回想、随手记、理账和扩展插件暂不开放。使用编译期发行范围，审核与上架用户得到相同功能，不按账号或远程开关区别对待；保留旧数据与开发版设置。正式版免费，源码使用 Apache 2.0。

2026-10-23 真机反馈修订：两端冷启动默认进入「今天」。任务详情和成长树详情提供实际执行段的起止日期/时间修正；用户主动保存才改动，运行中的记录可补填实际结束时间，保存不完成任务，重算跨日用时并支持安全撤销。修正保留前后值并随日程同步；未经修正记录的历史时间改写仍拒绝，并发修正保留冲突，不混拼时间。活动目录补「健康」（走动、运动、健身等），已有未分类任务补入后台队列，保留手动分类/忽略决定；配置恢复后可继续，树详情显示标签及待分类原因。

## 既有规格与历史决策记录

以下段落保留旧的产品定义、详细规格索引和按日期补充的专项决定及验收状态，供追溯来源。当前产品合同与当前详细规格入口见本页开头；遇到旧条文与当前合同冲突时，以开头明确列出的当前规则和后续修订为准。

2026-10-22 用户修订计时方向：一次只有一个任务计时，开始/继续新任务自动暂停之前任务，保留累计用时；替代此前允许多任务并行计时的产品规则。[活动标签与长期方向树设计](superpowers/specs/2026-10-22-activity-tags-and-direction-tree-design.md)已整体批准，单任务计时、独立活动标签、每日时间投入和方向骨架已接入 iOS/Mac 共享实现。当前为本地开发版，技术验证与人工验收分别记录，尚未发布；详见对应 Feature Map 与 QA。

2026-10-21 任务操作修订（用户批准实施）：以[任务操作与跨页面联动](superpowers/specs/2026-10-21-task-actions-and-navigation.md)为准，统一手机与 Mac 的加入今天、手动改期、任务归属、完成与跨视图定位。完成任务结束本任务计时，撤销保留执行事实，不自动重开计时；此规则替代旧列表完成不结束计时的行为。

2026-10-21 列表反馈修订：默认「当前」排除已完成；完成后提供 5 秒、仅最新一次的右下角撤回；列表直接加入今日或成长树。以[任务操作与跨页面联动](superpowers/specs/2026-10-21-task-actions-and-navigation.md)的任务列表收敛章节为准，替代下文「全部含已完成」规则。

记录状态：历史决定与专项状态，不是当前规格入口。
最后更新：2026-11-18

## 个人 iPhone Azure AI 接入（2026-10-19）

2026-10-20 个人手机验收补充：在用户指定 iPhone 上验证助手搜索、阅读网页和引用，以及只读查询真实 App 数据。回想页新增按需打开的「AI 总结」，默认分析所选日期，可选择其他日期；只发送当日执行证据、计划意图和已保存的回想文字，明确数据覆盖范围，不将无记录判断为未做。手写和未保存草稿不参与分析。总结与建议独立展示，不写回回想、任务、计划、记忆或同步数据。引用必须指向本次实际证据，建议标为建议。无记录时不请求模型，允许转到最近有记录的一天；请求可取消，切换日期或关闭面板丢弃旧结果，失败可重试。沿用本机全局 AI 配置与思考强度，不新增共享密钥或给其他设备配置 Azure；仅本机调试安装，不发布。

真机发现模型生成的 `site:公开域名` 搜索被原有冒号禁用规则拒绝。搜索允许受限的站点筛选语法：仅完整、合法的公开域名，不含路径、端口、账号或内网地址；其他分隔符、控制字符及凭据过滤保持。疑似密钥的搜索直接拒绝，真正发出的搜索词必须来自校验结果，不再使用未处理的原串。

仅在用户指定的 iPhone 上保存个人 Azure 服务配置，使用已验证的 `gpt-latest` 部署和 Medium 思考强度。部署别名不代表固定模型；本次服务返回 GPT-6.1 Sol，不将其标为 GPT-6 Ultra。复用自定义服务，助手使用 Azure OpenAI v1 Responses，以同时支持推理和原生工具；计划、日程和随手记的结构化请求使用 v1 Chat Completions。保留现有业务校验、确认与撤销。

Azure 推理请求使用 `reasoning_effort` 和 `max_completion_tokens`，不混用旧 `max_tokens`。仅对已核验的端点类型与部署名开放中/高选项，其他服务保持现有行为。连接验证失败不得替换配置。个人端点与密钥只在私密运行材料和目标设备中传递；密钥最终存入目标设备的 ThisDeviceOnly Keychain，不进入源码、安装包、同步、备份或共享日志。验收区分服务连通、真实模型业务行为和手机界面操作。

Responses 将对应参数转换为 `reasoning.effort` 和 `max_output_tokens`，保持 `store=false`；工具结果与服务返回的加密推理项只在当前请求链内存中续传，不保存到会话、Trace 或 UI。不通过关闭思考来规避 Chat Completions 的工具限制。返回的原生工具仍须匹配本轮目录和原有参数校验，拒绝未完成的响应和无效调用。

规划提示明确现有时间约束：没有开始时间的安排，其开始时间和时长均为空；用户给出的预计用时保留在草稿说明中，不擅自安排钟点。候选任务/计划仍需经过原有校验与用户确认。

## 手机页面评审（2026-09-30 用户确认）

阶段一使用纯前端评审工作台，手机全屏查看原生截图或设计、画圈/点位批注、翻页和导出反馈；无需安装独立 TestFlight 评审 App。批注先保存在当前浏览器，并可导出/导入，不声称跨设备自动同步。App 内采集实际操作、日志及 TestFlight 反馈聚合延后至 roadmap。

视觉定稿必须来自目标 iOS 版本上的真实 SwiftUI 渲染，复用生产 `V2Theme`、布局与控件；新功能可以用合成数据渲染同一 View，但必须标明“原生设计预览，业务未实现”。HTML/SVG 手绘只作概念探索，不能当作像素一致的交付基线。每张图关联 Feature ID、不可变图片摘要、来源、日期/构建号及验收状态；没有证据的版本注明未知，不能用截图替代真实交互验收。旧图与旧批注保留，更新图片不可把旧批注直接贴到新图。当前历史图尚未全部重拍，TestFlight 17 视觉问题仍开放。

## GitHub 日程连接改进（2026-10-14 用户批准）

Mac 同步设置使用可滚动的分组表单；仓库较多时，授权状态、搜索、新建与连接控件仍须可到达，不得因默认表单高度溢出窗口。

iPhone 与 Mac 共用网页授权、选择/新建私有仓库入口。采用 GitHub OAuth device flow，复制短码后在 GitHub 官方网页授权，回到 App 获取结果；开发者统一配置 OAuth Client ID，客户端不包含 client secret。授权的 repo scope 比单库 Contents 权限更广，必须如实披露；选库只限制本 App 的同步目标。旧 Token 手动配置保留在高级设置。

授权后查询真实账号，分页列出可写、未归档的私有仓库。新建仅由明确的“创建私有仓库”动作触发，归当前个人账号，初始化 README；重名或结果不明时提示刷新列表，不自动重试创建。选库之后再确认“连接并同步”，复用现有合并、冲突、离线重试与本机钥匙串；不改任务数据格式。当前目标可见 owner/repo、分支和路径，第二台设备选择相同三者。默认使用仓库实际默认分支和 schedule.md；重新授权连接原库保留自定义分支/路径。取消、授权失败不替换现有配置。仓库仅同步任务/日程，不含附件和录音；授权过期提示重新连接。新库创建成功不代表日程同步成功。

2026-10-20 凭据修复：GitHub 返回的到期时间与刷新凭据必须完整保存在本机钥匙串，到期前按官方设备授权协议自动续期，不打包 client secret、不扩大权限。OAuth 连接按已验证的账号 ID 绑定当前仓库，同一账号重新授权后同步立即使用新凭据；手动 Token 保持独立，换账号不能静默重绑原仓库。旧版本无账号绑定的凭据只在身份和原凭据匹配时迁移，否则保留原配置并要求确认连接位置，不反复生成授权码。设备授权等待及已领取但尚未验证身份的结果也保存于钥匙串，临时断网、关闭页面和重启可恢复；明确取消才放弃等待，已验证配置不变。只有确实无法续期或 GitHub 明确拒绝凭据才提示重新登录；403 权限/限流不得一律称为登录过期。钥匙串读写在独立串行执行器执行，不阻塞界面；系统验证仍由用户处理，不绕过钥匙串访问控制。

### 首次合并（2026-10-14 用户批准）

手机先向空的远端文件初始化；Mac 已有任务连接同一位置时，先读取并展示首次合并预览，不立即上传或替换本地日程。按稳定 ID 合并，异 ID 同名任务保留。展示两端数量、新增数量与同 ID 冲突；冲突必须明确选择本机或远端，首次合并不调用 AI 自动决定。

确认时校验本地内容和配置未改变，在同次原子保存中保留合并前完整日程备份与恢复版本、采用远端文档 ID、落盘合并结果和待上传状态；随后正常同步重新读取远端并处理并发变化。失败或重启可继续，重复点击不重复加入。取消保留两端原数据并暂停自动同步；预览期间禁止自动同步。已存在同步基线的身份变化仍拒绝，不把换库当首次合并。仅限任务、任务关系、规划和执行记录等既有日程协议；不扩展其他数据域。

2026-10-19 同步试验补充：集合顺序也必须收敛，不能只因两端初始排列不同而反复上传相同内容。双方 ID 顺序相同则保留；仅一方相对共同基线改变顺序或增加记录时沿用该方，缺失行继续遵守原保留规则。双方同时改变时保留共同基线顺序，新增 ID 使用稳定排序，避免依赖哪台设备先调用合并。此修正不代表已实现优先设备、独立上传分支或冲突待办队列；当前仍是对等的单文件日程同步。

2026-10-20 真实设备试验补充：同步位置校验必须在 Release 构建接受合法的嵌套 Markdown 路径，并继续拒绝分支或路径中的控制字符；以实际请求构造的 Release 回归验证，不能仅依赖 Debug 测试。

### 主界面同步状态（2026-10-21 用户已确认）

iPhone 主界面顶部、Mac 侧栏提供轻量同步入口，打开共用状态面板并可立即同步。呈现同步中、未连接、待首次同步、待同步、已同步、失败、待确认合并和冲突；失败与冲突不能被旧的成功时间覆盖。自动成功不弹窗，手动操作在面板内给出明确结果，等待期间禁用重复同步但仍可关闭面板。

显示最近成功时间及本轮相对上次共同版本的任务、规划、执行记录新增/更新/移除数量，注明包含两端合并后的变化，不声称是单向上传量或另一台设备已接收。结果摘要随本机快照保存，旧快照兼容；失败不覆盖最近成功摘要，进行中的新修改仍显示待同步。提供原连接/冲突处理页入口。保留原自动同步节奏、凭据、目标仓库和合并规则，范围仍仅任务与日程。

## Mac 任务快捷保存（2026-10-14）

Mac 任务页及共用新增/编辑任务窗口在文档输入框内支持 Shift + Enter：新草稿创建任务，已有任务保存修改，调用原有保存与校验路径。普通 Enter 继续换行，现有 ⌘S 保留；输入法正在选词时不触发快捷提交，空标题不创建，长按不重复提交。

## Mac 与 Ontology 实施（2026-09-16 已确认）

按 [Mac / 同步 / Ontology 设计](superpowers/specs/2026-09-16-macos-sync-ontology-design-zh.md) 分阶段实施。原生 Mac 共用 Swift 领域核心，本地优先，GitHub 为首个同步渠道；WebDAV/NAS 与托管 E2EE 后续接入。先交付 Mac 任务编辑与第一条可查询业务代码映射，再验收双端同步及其他数据域。

任务页遵循用户最新修订：并排「列表、结构、时间、鱼骨」；列表平铺，结构直接呈现树状关系。此修订优先于下方历史结构入口描述。

2026-10-05 列表修订：iPhone 与 Mac 的列表仍平铺所有未归档任务（含子任务），在同一滚动页按「进行中、未开始、已完成」分为三个子列表，各显示数量。进行中包含 active、paused，以及已有执行记录但仍未完成的待办；分别标明「进行中」「已暂停」「待继续」。今天的暂停沿用结束本段的规则，底层会回到待办，因此分组同时读取执行记录，不把做过的任务误认成未开始。未开始只包含没有执行记录的 notStarted / planned；done 优先归已完成，归档不展示。组内保留原有顺序。完成、恢复及撤销后立即重新归组；恢复有执行记录的任务回到进行中，没有记录的回到未开始，不自动开启计时。仅改变展示，不改任务关系或计时规则。已完成置底、灰显并加删除线；各组空时保留数量与简短空提示，全列表空时保留原新增引导。任务标题打开原详情/编辑，完成图标仍为可操作按钮。

2026-10-21 列表时间修订（用户已确认实施）：iPhone 与 Mac 默认按「最近添加」倒序，可切换「最近更新」倒序；分别使用原始 createdAt / updatedAt，不改写持久化集合顺序或同步时间。时间相同以任务 ID 稳定排序。按当前设备日历的自然日分成「今天」（0 天）、「昨天」（1 天）、「近7天」（2–6 天）、「近30天」（7–29 天）、「30天以前」（≥30 天），空组隐藏，组头显示数量；跨日及回到前台更新归组。原三种状态改为「全部、进行中、未开始、已完成」筛选，默认全部，状态语义沿用上条。已完成灰显和删除线，保留在其时间位置。行内显示添加时间，有后续修改时同时显示更新时间；详情可查看完整日期与时间。Mac 自动保存不移动正在编辑的行，显式保存或离开该任务后恢复排序。仅影响列表镜头，其他镜头、今天、层级、同步与计时规则不变；此条替代上条的状态分组、已完成置底和空组显示规则。

Current assistant home redesign: `docs/superpowers/specs/2026-09-11-assistant-home-design.md` supersedes the standalone assistant presentation.

2026-10-05 手机评审修订：已有平铺列表，结构页移除「目录 / 倒树」二级切换，直接显示根在上、分支向下的树图。顶层任务从同一个「未分类」展示根延伸；这里的未分类表示尚无父任务的顶层集合，不重写任务的目标、类别或父子关系。展示根是布局元素，不能打开任务详情、编辑、完成、作为新任务的父节点或写入同步数据。空任务不伪造根节点。保留展开收起、缩放拖动、真实节点选择与详情、聚焦分支、返回上级与复位；首次进入和从聚焦返回总览时定位展示根，宽树通过横向拖动查看，不缩小文字强塞首屏。完成节点显示删除线和「已完成」，保持中性弱化。此条替代 9/21 的目录默认、两模式切换与多棵并列无根展示。Mac 既有直接树视图不增加目录入口。设计参考 `outputs/contacts-design-review/README.md`。

2026-10-06 树图修订：用户要求回到带多色节点的思维导图式倒树，取代 22 号纯文字轻树。沿用早期倒树稿的可见节点与分支色，使用紧凑的浅色圆角节点、细彩色曲线和小连接点；按一级分支分配色组，同一子树保持同色，折叠与聚焦不改变颜色，颜色仅表达分支归属。标题和展开控件仍并排，选择 / 展开点击区独立。完成节点保持中性弱化、删除线、勾选与「已完成」，选中使用淡蓝反馈。单一未分类展示根是布局分组，不写入业务；任务、计时、提醒、同步与编辑规则继续兼容。当前原生稿与早期概念稿分别登记，旧图不覆盖。

## 当时的详细设计来源

2026-10-20 成长树原生开发：[从六项起步到大树](superpowers/specs/2026-10-20-growth-tree-interaction-design.md)。在已确认树形上补齐六项编辑、完成/撤销、继续分叉、增加父目标与移动整枝；用户已确认实施，iOS/Mac 共享原生画布、六项编辑和事务命令已接入；限定原生交互及人工验收状态见对应 QA。

2026-10-19 成长方向修订：用户将倒树改为根在底部、向上生长的成长树，先列出六项完整可改的任务，后续可拓展、重组为更大目标的分支。进度改为分叉处的绿色水位小圆；无结构散碎任务只在列表显示。10/20 用户已确认递归多层分叉、拖动及缩放的网页结构原型，[四版视觉评审](superpowers/specs/2026-10-19-growth-tree-options.md)随后因“不像树”被否决；保留递归关系和操作，改用连续主干、逐级变细枝条与错落树冠；用户随后确认“这次有树的感觉了，可以”，该稿成为树形视觉基准。此前固定六枝四稿均未通过，原生 App 已按此方向接入成长树、正在验收；此方向优先于下方历史倒树稿。

2026-10-07 视觉方向修订：用户否定 23 号圆角节点，明确选择早期 Markmap 的彩色曲线、文字底线和前置小圆圈，改为向下展开；圆圈内部绿色表示完成进度。未分类展示根、任务关系及既有命令继续保留。[本次设计稿](superpowers/specs/2026-10-07-markmap-inverted-tree-design-zh.md)采用文字节点，不再以背景块承载节点；详细稿待评审，原生实现尚未修改。本条替代 10/6 圆角节点的视觉方向，不把概念稿标为原生验收通过。

当时引用的详细规格包括：

- `docs/superpowers/specs/2026-05-30-tough-trial-interaction-redesign-design-zh.md`
- `docs/superpowers/specs/2026-08-17-tough-trial-general-assistant-design-zh.md`
- `docs/superpowers/specs/2026-09-06-realtime-speech-design-zh.md`
- `docs/superpowers/specs/2026-09-07-ai-schedule-and-sync-design-zh.md`
- `docs/superpowers/specs/2026-09-09-unified-capture-and-ledger-design-zh.md`
- `docs/superpowers/specs/2026-09-10-assistant-context-memory-design.md`
- `docs/superpowers/specs/2026-09-14-local-backup-and-sync-design-zh.md`
- `docs/superpowers/specs/2026-09-20-business-card-contacts-design-zh.md`
- `docs/superpowers/specs/2026-09-20-customizable-tabbar-and-more-plugins-design-zh.md`
- `docs/superpowers/specs/2026-09-20-recurring-rules-daily-instance-design-zh.md`

The 2026-08-17 assistant spec supersedes the older plan-page information
architecture. The planning rules remain active as one assistant capability. The 2026-09-07
schedule/sync spec supersedes mandatory per-write confirmation for explicitly
requested schedule edits: apply with visible changes and undo by default, with
an optional strict confirmation setting.

The active visual role system is:

- `docs/design-system.md`

当前稳定入口是本页开头的“当前产品”与“当前详细规格索引”。历史规格中的决定若已由本页当前合同或注明日期的后续决定修订，不应作为现行规则恢复；仍无法判断时，先核对相关 QA 与当前源码。

## Product Definition

Tough Trial is not a heavy project-management system. It is a light assistant
for seeing tasks, getting contextual help, executing today, and reflecting from
evidence.

The product has five core surfaces. Additional modules may expose their own
independent surfaces without being merged into these five:

- `今天`: today's execution manager. It should stay quiet and focused.
- `任务`: a multi-view task cognition layer for goals, task breakdowns,
  execution history, future possibilities, and endpoints.
- `助手`: a general, multi-session AI workspace for conversation, web search,
  personal-data retrieval, and planning artifacts.
- `回想`: an evidence-based reflection space grounded in real execution records.
- `随手记`: mixed text, dictation and media capture, with a local ledger and classified notes.

The iPhone bottom navigation is a user-selected shortcut layer rather than a
complete module inventory. It shows 2–5 tabs total; one tab is always `更多插件`,
and the remaining 1–4 tabs are ordered user choices from currently available
modules. Removing a module from the tab bar does not disable it or delete its
data. `我的资料` is the first new independent module using this navigation model.

The independent `转录` library follows [the transcription design](superpowers/specs/2026-09-25-transcription-library-design-zh.md): imported local audio/video becomes searchable records with summary first and transcript detail second. Media and records stay local; AI summary uses the configured provider after clear disclosure.

2026-10-21 助手联动补齐：助手可按需查询本机转录库并读取有来源的逐字稿片段；每次读取最新已保存状态，区分完成、处理中、失败保留部分文字、空库和读取故障。聊天听写、附件与转录库是不同来源，不得混用。数据最小化、模块停用与本机边界详见[助手读取转录设计](superpowers/specs/2026-10-21-assistant-transcription-context.md)。

## 结构图密度修订（2026-09-21 用户评审确认）

历史修订：9/21 曾采用紧凑目录；现由本页 10/5 手机评审修订替代。仍保留内容决定画布尺寸、两行标题、原主题字体、展开/收起、详情、缩放与新增入口，不写入额外任务。

## 今日执行分区（2026-09-20 用户评审确认）

以 [今日执行队列设计](superpowers/specs/2026-09-20-today-execution-queue.md) 为准。10/5 用户修订：主卡片与整页一起滚动，移除独立「执行中」分区；其他运行、待开始、暂停和已完成条目并入今日规划的连续时间线，主卡片任务不重复出现。已完成条目紧凑、灰色、默认收起操作，并以明确的「已完成」文字、完成符号和删除线共同表示，不能只用灰显表示状态。暂停 / 完成后队首补位，本段、今日和跨天累计继续保留，右下角新增仍悬浮。此修订替代旧版今日分区和暂停 / 结束双入口。

重复规划以 [重复规则与当日实例设计](superpowers/specs/2026-09-20-recurring-rules-daily-instance-design-zh.md) 为准：规则只负责按日期幂等生成；进入当天后，规则生成与手写计划共用同一种当日实例、同一执行/comment/实际值/记账路径。手机和 Mac 均可从「今天 → 今日规划 → 管理每日任务」打开每日规则，关闭后回到今天。规则库也可从「任务 → 时间」打开，未来日历位于此处。

## 当时的产品方向（历史记录）

`今天` should prioritize live execution and a flow timeline. It must not show
long-term category labels, Dreaming recommendations, forced conflict resolution,
or planning analysis during execution.

`任务` uses four parallel views: list, structure, time and fishbone. Structure
opens the inverted tree directly. Its single “未分类” overview root is a layout
element for the top-level forest, never a durable task or a command target.
Real nodes retain expand/collapse, pan/zoom, selection, detail and branch focus.
Completed nodes show a checkmark, explicit completion text and strikethrough.

`助手` should default to unrestricted natural-language chat and automatically
select read-only tools when useful. It supports multiple isolated sessions,
source-linked inline web views, and user/debug trace layers. Planning is one
assistant tool: it may generate structured drafts. Explicitly requested schedule edits apply
with visible changes and undo; strict confirmation is optional.

`回想` should remain minimal, writing-first, and evidence-grounded. Its active
interaction direction is one daily reflection with two equal input modes:
`文字` and `手写`. Switching modes stays on the same page; handwriting is not a
detached modal. Analysis belongs here, not in today's execution flow.

## 当时的明确约束（历史记录）

- Execution labels such as "long-term goal" or "maintenance task" do not appear
  in `今天`.
- Urgent tasks can be inserted without forced replacement or capacity
  calculation.
- 多项任务可以同时存在于计划中；同一时刻只运行一个任务计时。开始或继续另一任务会原子暂停前一任务并保留已用时间。
- Unrequested AI suggestions and Dreaming outputs remain drafts until confirmed.
- User-requested schedule edits apply atomically with visible changes and undo,
  or await confirmation when strict mode is enabled. Read-only tools are automatic.
- External side effects require the user to authorize the destination and scope.
- The first web scope is search, read, cite, and user-controlled browsing. The
  agent does not click, scroll, fill, or submit web pages.
- Do not add heavy project-management mechanics unless the user explicitly asks.

## 当时的实现入口（历史记录）

- `Sources/ToughTrialV2Core/`: V2 domain models and prototype state.
- `Sources/ToughTrialV2Core/V2Engine.swift`: durable task and execution commands.
- `Sources/ToughTrialV2Core/V2PlanEngine.swift`: durable plan drafts, atomic acceptance, and planning queries.
- `Sources/ToughTrialV2Core/V2RecallEngine.swift`: daily reflection persistence, execution evidence, and conservative plan-deviation queries.
- `Sources/ToughTrialV2Core/V2JSONSnapshotStore.swift`: local JSON persistence.
- `Sources/ToughTrialV2App/`: V2 SwiftUI screens.
- `Checks/ToughTrialV2Checks/`: executable checks for V2 behavior.
- `docs/superpowers/specs/`: historical and detailed design specs.
- `docs/superpowers/plans/`: implementation plans.

## 当时的验证入口（历史记录）

Run these from the repository root:

```bash
swift run ToughTrialV2Checks
swift build
xcodebuild -project ToughTrial.xcodeproj -scheme ToughTrial -destination 'generic/platform=iOS Simulator' build
```

## 统一随手记与理账（首个本地闭环已实现）

- [设计与数据契约](superpowers/specs/2026-09-09-unified-capture-and-ledger-design-zh.md)
- [实施与验收计划](superpowers/plans/2026-09-09-unified-capture-implementation.md)

新增随手记入口，UI、数据、AI 分层。账单分类始终人工确认；新内容首版本地保存，暂不扩展 schedule.md。

## 快速模型、文件导入与快捷小组件

见 [2026-09-10 设计](superpowers/specs/2026-09-10-fast-model-import-widgets.md) 与 [实现计划](superpowers/plans/2026-09-10-fast-model-import-widgets.md)。外部文件先本机识别和预览，再明确触发整理；快捷入口复用原领域数据。

## 名片扫描与联系人

见 [名片扫描、联系人建立与整理](superpowers/specs/2026-09-20-business-card-contacts-design-zh.md)。入口优先放在随手记；扫描/导入后先生成联系人草稿，用户确认后才写入独立联系人领域。扫描时不要求先选标签或关系类型；后续联系人库提供人物、公司、最近、搜索、重复合并与可选 AI 整理。联系人库另有「我的名片」，用于保存用户自己的一个或多个身份名片，并可直接把选定字段以文字、名片图片或标准 vCard 二维码分享给别人；内部备注、标签和联系记录默认永不外发。首期本地保存，名片原图复用附件库；现有 GitHub 日程同步不自动包含联系人。

## 财务计划、附件与功能插件

见 [设计](superpowers/specs/2026-09-10-finance-attachments-plugins.md) 和 [实施计划](superpowers/plans/2026-09-10-finance-attachments-plugins.md)。确认支付才生成实付流水；预算读取既有账单；插件停用保留数据。


## 插件运行框架与统一契约（全模块接入）

见 [运行框架与统一数据契约设计](superpowers/specs/2026-09-10-plugin-runtime-and-contracts-design-zh.md) 与 [完整实施验收](qa/2026-09-10-complete-module-runtime.md)。现有原生模块统一接入命令登记、依赖门禁、受限查询和生命周期；页面显隐独立于能力开关。助手从当前可用功能及已定义字段生成工具目录，经严格参数校验、来源校验和同一领域规则写入；业务回执与事实原子保存，支持确认、幂等重试、撤销和聊天卡片恢复。分类及付款始终人工确认。通知/日程同步使用持久 outbox；快照 schema 1 升级前保留原始备份。声明式插件 v2 支持权限差异、受限表单、更新/卸载保留内容，继续兼容 v1。原生模块仍随 App 编译，使用既有强类型 Engine 接口；Native envelope 是宿主调用元数据，不是通用 JSON reducer。可执行第三方插件及新领域跨设备同步是后续独立范围。

## 本地优先与多渠道备份（2026-09-14 用户确认）

数据首先保存在本地。当前新增备份渠道只实施 GitHub，预留 WebDAV 与 NAS；统一可校验、可恢复的备份格式，渠道独立于业务数据和后续加密。多渠道备份不等于多个双向同步源。现有 GitHub 日程同步保持原范围，全量财务、笔记、助手资料与附件备份尚未实现。

参见[备份与同步设计](superpowers/specs/2026-09-14-local-backup-and-sync-design-zh.md)、[Obsidian 调研与收费方向](sync/2026-09-14-obsidian-sync-research.md)和[roadmap](roadmap.md)。托管 E2EE、全领域冲突处理、长期历史与选择性同步作为后续收费方向研究；本地使用、导出和基础恢复保留。加密同步不会自动授权云端 AI 读取正文，不能将密钥交给现有远端日程运行器。新的备份格式在完整实现及验收前，不改变 Capture/media 当前仅本地保存的边界。

## 用户反馈体验优化计划（2026-09-11）

见[优化计划](superpowers/plans/2026-09-11-user-feedback-ux-roadmap.md)与[roadmap](roadmap.md)。优先解决任务详情不能编辑及长内容操作困难，再统一语音新增、长输入、记账入口并复验联网能力。A 批次的共用任务编辑、详情操作及跨视图入口已实现，本地验收见[QA](qa/2026-09-11-user-feedback-ux.md)；真机回访待完成。B 已接入共用任务表单、任务听写和助手同页展开，详见[B 批 QA 与截图](qa/2026-09-11-unified-input-b.md)。9 月 12 日按用户反馈将任务输入调整为首段标题、回车后正文的连续文档，移除字段/听写目标切换，并使用应用主题。见[文档式输入验收](qa/2026-09-12-task-document-input.md)。C 的分类与记账、D 的联网反馈修复均已完成本地实现与回归，详见[C 验收](qa/2026-09-12-classification-ledger.md)与[D 验收](qa/2026-09-12-web-feedback.md)。生产搜索客户端已实测；真实模型、自然听写、真实输入法和本轮手机安装仍待验收。

### 2026-09-14 真机反馈续修（已批准实施）

任务详情点击标题、正文或空正文提示即可进入同一窗口的共用文档编辑器，移除独立“编辑”工具栏按钮。保存、取消、分类及撤销继续使用原领域规则。任务页同一行并排提供“列表、结构、时间、鱼骨”四个视图，默认列表。列表平铺全部任务（包括子任务），行点击直接进入详情，不使用层级缩进或列表内二次导航；结构直接展示树状图，支持展开、缩放和任务详情。树状图总览展示所有根任务，即使没有父子关系也可查看。“全部任务”仅为视觉分组，不写入业务数据，不自动创建父子关系；空任务保持明确空态。列表、结构新增均创建根任务，时间视图保留日期上下文。手机反馈任务由用户测试后自行标记完成。按本节更新实现并做真实交互验收。

### 项目内部组件复用方向（用户确认）

用户明确组件组主要服务本项目及后续参与本项目的开发者。采用 SwiftUI 基础交互组件、业务组件组、页面组合三层组织，保持在现有 App target 内。首先让任务新增、已有任务编辑、助手提案编辑共用任务编辑组件；草稿状态按入口对象隔离，提交仍区分正式创建、更新已有对象和修改待确认提案。长文本与语音等真实重复的交互随反馈修复提取，记账保留金额、币种和人工分类确认等领域行为。

组件提供明确的输入/事件、示例预览和测试；页面负责导航及业务接线，Core 继续负责持久化规则。按入口逐步迁移并验收，不以全库重构作为任务编辑修复的前置条件。本轮不建设独立 SDK、对外 Swift Package、通用动态表单框架或新的插件系统。具体组件边界与迁移验收见上述优化计划。

GitHub 同步默认简单连接，原仓库/文件流程保留高级入口：[2026-11-03 同步流程](superpowers/specs/2026-11-03-github-sync-flow.md)。

- [每日规则自动生成（手机与 Mac）](superpowers/specs/2026-11-05-daily-rules.md)
