# GitHub 网页授权与仓库选择：阶段记录

## 当前交付状态（16:16 后核对）

**Mac 1.0（26）已安装并由 About 窗口确认运行版本；iOS 1.0（26）已上传 Apple。** Xcode Organizer 显示 Uploaded to Apple、Build Number 26、Today at 4:16 PM。App Store Connect 浏览器会话未登录，尚未确认 Apple 处理完成、测试群组可用或手机安装。以下早期记录保留其当时状态，以本节及文末实测补充为准。

## 已实现

- iPhone 与 Mac 复用 V2ScheduleGitHubView、V2GitHubConnectionModel 和 V2GitHubConnectionClient。
- OAuth device flow：公开 Client ID，复制短码并打开 GitHub 官方网页；轮询遵循间隔及 slow_down；取消/过期/拒绝不替换现有同步目标。
- 获取真实账号；分页加载可写、未归档私有仓库；确认创建当前个人账号的私有仓库；选择实际默认分支，并支持在连接前修改分支/文件。
- “连接并同步”复用原同步引擎，首次连接不自动调用 AI 解决冲突。Token 保存在钥匙串；旧手动配置保留。
- 未配置 Client ID 时禁用网页授权并说明原因。不能据此声称用户已经能够网页登录。

## 已运行的检查

- 7 项 V2GitHubConnectionTests 通过；4 项需真实 GitHub/模型的历史用例跳过，未访问真实账号、未创建真实仓库。
- 初次 Core 编译因 Swift 不允许在泛型函数内声明 Reply 类型失败；已将 Reply 移到类型作用域，保留失败执行 `exec_5314e552b89e9e2941f5ae2c`。
- 修正后的 Core 测试 `exec_d3ad52d43f6841f9033ec343` 成功并 verify。
- 最终 Mac 构建、ToughTrialV2Checks、FocusTimelineCoreChecks、swift build：`exec_adb40b176c0ac2b894634f50` 成功并 verify。
- 最终 iOS Simulator 构建：`exec_d54863f3b6d105264a9b50a5` 成功并 verify。

## 尚未通过的交互验收

按钮/路径清单：连接授权、复制短码/重新打开网页、取消等待、刷新/加载更多、搜索/选择仓库、新建及取消确认、修改分支/文件、连接并同步、复制同步位置、高级手动配置、立即同步和完成返回。上述新 UI 的真实交互未验收；账号切换、断网、取消与重新进入的实际状态也待验证，不能把接口模拟测试当成端到端通过。

此前尚缺 OAuth App Client ID；本阶段用户已提供并完成配置，见下文。CUA 尝试选择 Simulator 返回 Invalid app，选择 Mac 预览返回 timeoutReached；没有据此判断产品 UI 出错。模拟器启动执行结果另记本地 runtime。

公开 Client ID 已按 [注册配置说明](../sync/github-web-authorization-setup.md) 配置到两端；下一步进行实际用户授权。用户在 GitHub 页面确认授权后，使用专门私有测试库及合成任务验证两端往返、离线恢复和冲突。当前未更新手机 TestFlight，未替换现有 Mac 正式安装包，未 commit/push。

模拟器预览执行 `exec_81f6ca5cd1de4ee8fb479b31` 在首次启动等待环节超过 280 秒，记录为失败（124）；未自动重跑。

全局 Feature Map 检查 `exec_b0523b40aaab888c8f3b002b` 因既有引用摘要过期而未通过；本次新增 data.schedule-sync 来源已关联，不批量刷新其他功能的历史证据。git diff --check 通过。仓库有本次及上一轮快捷键改动，尚未提交，历史未闭合执行仍存在，阶段 closeout 不通过。


## 公开 Client ID 接入验证

- 2026-10-14 用户提供 `Ov23li9aEi4vP99uvtVf`，已写入 project.yml 并重新生成工程。
- `exec_9bdc7da858319db30c7f9ce5`：XcodeGen 和真实 GitHub 设备码请求成功；Device Flow 已启用。仅检查响应结构，不保存验证码或设备码，没有授权账号、读取仓库或同步任务。
- `exec_26a4673f6aca3d8d571a8756`：配置后的 Mac Debug 构建通过。
- `exec_59948d3752f3529d983f1bd0`：配置后的 iOS Simulator 构建通过。
- `exec_73bf71fcda057df8d07cf71f`：读取两个产物 Info.plist，确认实际打包的 Client ID 一致；启动独立数据目录的 Mac 预览。上述执行均 verify 通过。
- CUA 按测试版路径获取应用时仍绑定到已运行的正式版窗口；应用列表确认同 bundle ID 有两个进程。本次未点选授权、未改变正式版同步设置，不将它算作新入口交互验收。独立预览进程已单独结束。
- 仍待用户授权、真实仓库选择/创建、双端往返和失败路径验收；当前未发布 TestFlight，未替换正式 Mac 安装包。


## 真实授权、仓库与往返验收

- 用户在官方设备授权页确认后，独立 QA Mac 显示已授权账号；退出重开可恢复钥匙串授权。测试 bundle ID 与正式版不同，正式版仍需独立授权，不迁移测试凭据。
- 使用用户授权的专用私有 QA 仓库及合成任务，实际验证搜索、建库确认取消、创建私有仓库、选择真实默认分支、连接同步。
- 真实操作发现 Mac 普通 Form 在仓库较多时挤出搜索和创建入口；增加 macOS grouped Form 后，重新构建并实际滚动到这些控件完成验证。
- 两个独立 Mac 数据目录：A 创建合成任务并上传；B 从空数据选择同库下载、编辑标题和正文并上传；重开 A 后点击立即同步取得 B 修改，任务 ID 保持一致。未自动同步个人任务；这不是 iPhone 与 Mac 的真实双端 UI 验收，也未证明自动同步时机。
- 新增 opt-in `V2GitHubOnboardingLiveTests`，覆盖真实 OAuth 凭据、持久化双客户端重启、旧 SHA、冲突解决、注入断网及重试、重复同步。仅写合成 QA 数据。
- 首次真实测试 `exec_28249654061c110c31d5e8e5` 出现三项断言失败：另一客户端未读到正文修改、旧 SHA 写入未按预期失败、冲突未出现。**根因尚未确认，未关闭**。增加中间状态与 HTTP 状态/SHA/请求 ID 诊断后，两次运行通过：`exec_47a182ce1bc010a0a839f8b9`、`exec_7bfc3ac4f75ab7bdc969d059`。后者最终来源及 Trace verify 通过；前者因随后增加诊断导致来源变更，当前 verify 不通过，不能抹去首次失败或据此声称修复。
- 尚未实操：新 iPhone 授权/建库/往返、刷新和加载更多、拒绝/取消授权、修改分支/文件、复制位置、账号切换、冲突 UI、自动同步时机。模拟接口测试和 Core 测试不代替这些交互。

## 26 号构建与分发

- Mac Release：`exec_adfcf33e90be7d5b58d8a27b`；iOS 签名归档：`exec_4c6c8481f8ef44a1db27aa2a`，均构建成功。
- 版本、公开 Client ID 与签名核对：`exec_09e3ece5b0e1777fe1b37d84` verify 通过。
- 安装执行 `exec_3eec04d8296d16531bec8f03` verify 通过，安装到 `outputs/mac/ToughTrialMac.app`，旧包备份于该执行的 ignored runtime。安装后二进制 SHA256 为 `3107d6d88bc7f3680f084ae21408876970ae99496d580e30d560c721273b8160`。实际 About 显示 Version 1.0 (26)，原本任务分组数量仍为未开始 11、已完成 13；未编辑个人内容。
- 首次安装辅助脚本因输出目录已存在而失败（`exec_c5b3bcc5966126b13d808512`，尚未替换 App），修正备份子目录后完成安装。
- 命令上传 `exec_625554f2aa76cdc445e90161` 因 Apple 账号凭据失效失败；随后 Xcode GUI 分发同一个 26 号归档，用户完成重新登录。Organizer 已显示上传成功，未提交 App Store 公开审核。
- GUI 观察为 CUA 操作证据，不伪装为 workbench execution 进程证据。工作区仍含本轮与此前快捷键改动，尚未 commit/push；历史未闭合执行及首次同步异常继续作为未完成项。
