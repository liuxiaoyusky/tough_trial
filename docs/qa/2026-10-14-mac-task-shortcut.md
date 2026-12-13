# Mac 任务 Shift + Enter 验收

范围：任务页连续文档编辑器，以及今天共用新增任务窗口。普通回车换行；Shift + Enter 调用创建/保存，空标题和输入法组合态不提交。保留原有 ⌘S。

## 已实际操作（2026-10-14，独立测试目录）

使用当前源码 Debug Mac App，通过 CUA 实际发送按键并读取界面反馈：

- 空文档 Shift + Enter：仍为空，创建按钮禁用。
- 普通回车：标题后换行输入正文。Shift + Enter 创建后只出现一个任务，正文保留，没有额外换行。
- 编辑标题后 Shift + Enter：同一任务更新；再次按下不创建副本。
- 撤销上次保存：恢复原标题和正文。
- 新增草稿取消 → 放弃草稿：不增加任务，已有任务保留。
- 今天 → 右下角新增：Shift + Enter 保存并关闭窗口，今日规划增加一项。
- 退出并用同一个隔离目录重启：两个测试任务及正文均保留，已取消草稿不存在。

测试数据位于忽略目录 `.runtime/mac-shift-return/manual-data`，未修改真实任务。

## 自动化与限制

Mac 编译成功，新增了 UI 回归用例。XCTest UI runner 在启用 automation mode 时超时，尚未执行用例，不能报告为自动化通过。运行 `exec_f6101c02681d564f1c8f450a` 保留失败终态。改用上述实际 CUA 交互验收。

中文输入法真实选词、长按重复键以及外接数字键盘 Enter 尚未实测；代码在组合态转交系统处理，并忽略重复按键事件。未更改 iOS 按键行为。

## 构建与本地交付

Release 构建、ToughTrialV2Checks 和 FocusTimelineCoreChecks 均成功（`exec_32e85c467ffa35cf154d26d5`，execution verify 通过）。新版已替换 `outputs/mac/ToughTrialMac.app`；签名检查及源/安装程序摘要一致（`exec_906125ea93be66a5c2450cbf`）。重新打开可见 ⇧↩ 提示，原任务数量保留。旧程序留在忽略的 runtime 备份中。

本轮未提交、未推送或上传 TestFlight。workspace closeout 仍有未提交改动和历史未闭合执行，不能视为仓库阶段收束通过。
