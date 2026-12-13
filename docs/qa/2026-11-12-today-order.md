# 今日规划按时间排序

用户要求手机与 Mac 实装时间排序，同时处理手机安装失效。

- 共享 `V2TodayExecutionSnapshot` 将无时间条目放在有时间条目之后；具体时间升序、同时间按稳定 ID。完成/恢复沿用时间位置与弱化样式。
- 没有改动持久化数据、每日规则、同步格式及计时记录。两端复用 `V2AppStore` / `V2TodayView`，不添加排序开关或额外操作。
- `V2TodayOrderingTests` 三项测试先复现失败，修复后通过，涵盖零点、同时间、无时间、取消/其他日期过滤、完成/恢复、输入顺序变化、JSON 重载、实际执行时间与只读投影。
- `swift run ToughTrialV2Checks` 与 `swift run FocusTimelineCoreChecks` 通过。
- 工作台共享状态库沿用 `ai-dev-workbench/.runtime/workbench`。失败回归 `exec_260a075b057651a218c9e690`；绿色回归 `exec_e02e75876e283a8cae91599f` 已 verify。运行证据只证明执行，不代替真机验收。
- iOS 模拟器实际新增无时间、18:00、09:00 三项，断言行坐标升序；点击完成并恢复后重新断言顺序及状态，测试通过，`exec_27c761c427c661229c14d015` 已 verify。结果 `/private/tmp/toughtrial-order-ui.xcresult`。无新增控件，沿用新增、完成、恢复入口；本轮未重测所有既有菜单。

发布候选以已验证的 49 版冻结源码为基础，仅加入共享排序改动及本轮测试，版本 50。原 49 手机直装描述文件于 2026-11-10 到期；TestFlight 49 后台仍有效。当前手机未连接，未确认用户手机已恢复，未删除 App 或数据。

Mac 50 已签名、公证（Accepted）并通过 Gatekeeper，备份后安装到 `~/Applications/ToughTrialMac.app`，重新启动成功。原 276 项任务全部保留且内容不变，原 16 条执行记录、7 条规则不变。第一次读回以全数组相等为条件失败，排查后确认自动同步新增了 5 项任务和 1 条执行记录，并非升级改写历史；新增执行记录存在于成功同步基线中。修正验收为原记录完整保留及新增来源可追踪后通过，`exec_e12ca4615d901a49d5eb52c4` 已 verify。安装记录 `exec_28242d26941a6be402bd5eab`。Mac 本轮未独立逐按钮 UI 回归，两端共用 Today 页面，原生交互测试在 iOS 完成。

iPhone 50 Release archive 与导出验证通过（主 App 和 Live Activity），上传成功 `exec_1abd6e5e868fdd80a92a98bf`。苹果后续查询 `exec_f85eccaf946f9d504521364b` 确认 `VALID`、`expired=false`、`IN_BETA_TESTING`，现有内部群组可访问。有效期到香港时间 2027-02-10 16:23:40。手机可通过 TestFlight 覆盖更新到 1.0（50），但本轮未连接真机，手机安装/打开仍待用户确认。未改正式商店审核版。

阶段 closeout 因既有未提交改动与未闭合执行保持开放，不以本轮局部测试成功替代仓库整体通过。

工作区已有大量无关改动，本轮保留，未整体提交或将脏工作区报告为通过。
