# 2026-10-24 任务提醒闭环

## 请求与实现范围

用户确认：把“今天下午六点提醒我”接入手机提醒，并在任务详情显示时间及真实设置状态。复用已有 planItem.startAt 和本地通知，不创建系统时钟闹钟；无数据格式或同步协议变更。

- 识别明确提醒/取消提醒指令，保留询问、否定与讨论边界。助手必须将日期钟点输出到排期字段，不能只保留在备注。
- 详情支持设置、修改、清除提醒时间、撤销；展示中文日期、24 小时钟点、系统待发送请求的核验状态。
- 首次主动保存时间请求通知权限，拒绝不丢排期。系统待发送 ID 与触发时间一致才显示已设置；静默授权、过期、未排入系统分别说明。
- 重新进入前台重建当前有效提醒；完成、取消和撤销通过原有回执/Outbox 更新。只处理 App 自有的计划通知。
- 助手日程卡与动态工具回执读取手机实际通知状态。不得以排期成功冒充通知设置成功。

## 已取得证据

本机 Mac 构建，iPhone 17 Pro 模拟器（iOS 26.5），目标个人 iPhone 13 Pro 尚未恢复连接。日志、截图、结果包均留在忽略目录 `.runtime/task-reminders-20261024/`。

- `exec_4fac1e716a443433ab0c3465`：26 项提醒/任务写入意图测试、ToughTrialV2Checks、FocusTimelineCoreChecks、swift build 通过，execution verify 通过。
- `exec_12fc057745479d87334c1da3`、`exec_b0d9d78f734a9b98c8140622`：阶段模拟器构建通过。`exec_812a43fbfefe1f07a956852b`：阶段签名手机构建通过；后续修改需要刷新包。
- `exec_f23b37634da3ca1aef072c67` 的第 1 个测试命令：V2PlanReminderTests 12 通过、1 因系统权限尚未开启而跳过；覆盖实际 ID/触发时间匹配、权限撤销、静默授权、系统添加失败、修改/清除/撤销、过期、重启、32 条上限及拒绝权限保留时间。随后 UI 命令失败，整个 execution 不作为通过记录。

## 保留的失败与诊断

- `exec_66e5f3dc9c4bb063e107f9d4`：代码索引过期，拒绝返回旧行号。后续已重建并查询。
- `exec_c0c30bcd96b2bdd3070c28ed`：索引重建/查询成功，手机连接状态检查失败；已请求用户连接并解锁。
- `exec_ec9c3417ba7d99417820db3c`：测试宿主启动后未加载测试，280 秒终止。只保留已知超时，不冒充测试执行。
- 发现生成的 simulator xctestrun 的 XCTest 注入库指向 App 内不存在的文件。仅在本地测试副本中改用已安装 Xcode 的同名库，并保留原有所有检测库。修正后单元测试实际执行成功。原始生成配置和产品工程未因此更改。
- `exec_f23b37634da3ca1aef072c67` UI：首次打开提醒编辑页为空，原因是面板选择与独立计划 State 的传递。随后截图证明并非空白面板：测试点击了底部操作栏后的不可见按钮，Xcode 却报告 hittable。测试改为先滚入无遮挡区域；提醒编辑也改为 item 绑定直接传递计划。

## 待验收

- 详情、原提醒入口、系统请求读回和后台送达：模拟器已完成，证据见下方。
- 真机安装、真实 AI 合成提醒输入与系统通知核验：仍待手机恢复连接。
- Mac 共享视图：编译完成，未做运行验收。
- 工作区有大量既有修改，不提交或清理其他工作；closeout 不能按干净工作区通过。

## 收尾新增证据

- `exec_11b028a89bd494835acd7cee`：详情设置/改时间/清除/撤销/取消安排/恢复/重开/完成全部业务断言通过，结束截图因 App 已终止失败。随后改用屏幕截图；不将这次 execution 计为通过。
- `exec_62d1d2a34e8fe25843f26597`、`exec_ab7834a6869f56585d32930b`：测试截图 API 编译失败，修正为 XCUIScreen.main 后解决。
- `exec_a05138ef918c6a34e3f64938`：最终模拟器构建及 13 项 V2PlanReminderTests 全部通过，无跳过；包含系统 UNCalendarNotificationTrigger 实际请求读回。execution verify 通过。
- `exec_e346ac434aa109c077c5c151`：Mac 共享代码构建通过，verify 通过；未安装 Mac 客户端。
- `exec_9884907249bd36e4d8cf3326`：最终签名 iPhone build-for-testing 成功，verify 通过；尚未安装。
- `exec_e44231973b420c6026a89afd`：再次读取设备清单，真实 iPhone 仍为 unavailable。未改动手机个人任务，截图中 18:00 的提醒未被本轮设置。

## 最终模拟器验收

- `exec_97b6e80ff433bddac202ff4d`：3 项 UI 测试全通过，无跳过，execution verify 通过。
  - App 回到主屏幕后，在所设钟点实际出现通知横幅（69.6 秒场景）。
  - 原计划提醒入口：空状态、时间选择、取消、保存、系统授权、撤销、清除、重新打开（57 秒场景）。
  - 任务详情：显示钟点/实际系统状态、设置/修改/取消编辑、清除提醒、撤销、取消安排/恢复、重开持有、完成移出列表（48.7 秒场景）。
- `exec_df5e3ddfff300c8609207cfb`：本次范围 diff --check 与通过结果附件导出成功，verify 通过。已人工查看本地截图中的日期钟点、提醒已设置、修改入口及系统后台横幅。
- 图片：`.runtime/task-reminders-20261024/verified-ui/标识已省略.png`（详情），`标识已省略.png`（主屏幕收到通知）。

剩余边界：真实手机未连接，不能据模拟器宣布手机已更新或原任务提醒已设置。设备上的真实 Azure 提醒解析测试已准备，但未运行；首次保存的真实系统授权在模拟器已点击通过，拒绝/重试覆盖是通知中心注入测试，详情中“打开通知设置/重试提醒”的实际点击尚未验证。Mac 仅编译，未安装/交互验收。

收尾：以 `exec_df5e3ddfff300c8609207cfb` 执行 workspace closeout，返回 `uncommitted_changes` 与 `unresolved_execution`；工作区有既有未提交内容和其他任务未闭合历史，不把 closeout 当作通过，不清理、不提交其他修改。本轮所有启动的 execution 均已有终态，失败记录保留。

## TestFlight 交付接续

用户要求通过 TestFlight 更新手机，无需 USB 连接。旧“计划提醒”入口没有删除（见 2026-10-05 验收记录）；本次连接助手提醒指令、任务详情和真实通知状态。之前将连接手机作为发布前提不准确。

- Apple 最新构建查询 `exec_937d40ec028ca9a85b142335` 成功，最新为 40，选择新构建 41。
- `exec_d3433ceff45d90805db91aab`：当前源码与最终通过的手机构建输入哈希一致，生成发布清单。
- `exec_fa35395e78805601eb22b6c9`：冻结完整 TestFlight 功能范围，不启用 App Store 受限范围，未改动工作区版本号。
- 发布过程与结果保存在忽略目录 `.runtime/reminders-testflight-20261024/`。上传、Apple 处理完成、测试组可安装与用户手机已安装分别核验。

- `exec_741f5fcb02d1d7cddfd022d6`：Release archive 成功；401 个冻结构建输入。
- `exec_e67a84872487bacd2e5b7ebb`：IPA 导出、主 App/扩展分发证书及描述文件核验通过。
- `exec_961461b607ee13c13115e241`：Apple 返回 UPLOAD SUCCEEDED with no errors，Delivery UUID `标识已省略`。
- `exec_bd178c848bc813c235256701`：首次只读查询尚无构建记录；上传成功与 Apple 处理完成仍分开。
- 通过电脑上的 iPhone Mirroring 重试连接，界面返回 Timed Out，不能代点手机 TestFlight 更新；未改动手机个人任务。

### TestFlight 最终结果

- `exec_38f46b4191807763840561e5`：第二次查询仍在等待 Apple 建立构建记录。
- `exec_cb82c97f8916d1cfaef54fb3`：构建 **1.0（41）** 已 `VALID`，内部状态 `IN_BETA_TESTING`，原内部“个人测试”组实际包含该构建，`autoNotifyEnabled=true`。所有本次发布 execution verify 通过。
- 已完成 TestFlight 发布与可安装核验；没有据此声称用户手机已安装，也没有设置截图中的个人 18:00 提醒。实际手机操作因镜像连接超时未完成。

发布收尾以 `exec_cb82c97f8916d1cfaef54fb3` 执行 workspace closeout，仍为 `uncommitted_changes` / `unresolved_execution`；保留其他工作与历史执行，不将此门禁计为通过。TestFlight 可安装结果由 Apple 实际状态独立证明，手机安装与人工验收仍未确认。
