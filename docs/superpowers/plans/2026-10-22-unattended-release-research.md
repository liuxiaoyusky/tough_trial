# 不依赖桌面的发布流程研究

后续决策：用户明确只需要这台 Mac **锁屏时继续发布**，不需要关机后发布。当前实施入口为 [本机锁屏发布](../../release/locked-mac-release.md)，下面保留早先云方案研究，不代表已开通或当前优先路线。

2026-10-22。范围：研究方案与接入步骤；尚未开通云服务、授予仓库访问、导出证书或上传密钥。

## 建议

先用 **Xcode Cloud 发布 iPhone/TestFlight**，优先解决用户离开 Mac 后无法拿到测试版本的问题。它在 Apple 云端构建，可从 App Store Connect 网页启动构建并交付 TestFlight，不依赖本机桌面是否解锁。Apple Developer Program 当前包含每月 25 个计算小时；实际额度和额外订阅以账户页面为准。本轮没有订阅付费套餐。[官方介绍](https://developer.apple.com/xcode-cloud/)、[TestFlight 工作流](https://developer.apple.com/documentation/xcode/distributing-your-xcode-cloud-builds-through-testflight)。

第二阶段把 **Mac 归档和公证也接入 Xcode Cloud**。Apple 支持 macOS Archive 后添加公证操作，给产物附加公证票据，再下载公证后的 App。本项目两端 Bundle ID 不同，应按两个产品配置，不能直接假定一个工作流即可覆盖。若后续需要自定义 DMG/PKG、发布托管或更细的流程控制，再考虑 GitHub Actions；它需要自行管理更多签名凭据。[Apple 分发工作流](https://developer.apple.com/documentation/xcode/creating-a-workflow-that-builds-your-app-for-distribution)、[首次配置与多产品](https://developer.apple.com/documentation/xcode/configuring-your-first-xcode-cloud-workflow)、[GitHub 官方签名流程](https://docs.github.com/en/actions/how-tos/deploy/deploy-to-third-party-platforms/sign-xcode-applications)。

## 为什么当前方式不稳定

本机 GUI Xcode 能成功归档，不代表后台执行器能访问同一私钥。2026-10-21 用户解锁后，后台钥匙串仍返回未解锁，CLI 签名失败；随后原生 Xcode 成功。同一 Apple 账号在上传时还出现过需要刷新团队的认证错误。安全上下文的具体底层差异未完全定位，不能把关闭锁屏当作修复。

当前 Mac 包是本机 ad-hoc 签名；不能把它当作已完成 Developer ID 签名、公证的公开安装包。当前没有经验证的云发布工作流，标准目录也未发现 App Store Connect API 私钥。

## 两条路线

| 路线 | 一次性配置 | 后续操作 | 限制 |
| --- | --- | --- | --- |
| Xcode Cloud → TestFlight，再接 Mac 公证（优先） | 将审核后的源码提交到 GitHub；允许 Xcode Cloud 访问这个仓库；分别配置两端产品、测试与分发操作 | 网页启动构建；iPhone 进入内部测试组，Mac 下载公证产物 | 需要完成首次账户/仓库授权；本地未提交代码不会进入构建；Mac 发布托管另行确定 |
| GitHub Actions → iOS + Mac | 配置 iOS 分发证书及私钥、主 App 和 Live Activity 描述文件、上传 API 密钥；Mac 另配 Developer ID Application 身份及公证认证 | 手机网页或 CLI 手动触发固定提交的发布作业 | 管理更多凭据、证书续期、runner/Xcode 版本和计算费用 |

## Xcode Cloud 最小接入方案

1. 先收束并审核本地改动，形成可追溯的发布提交。保留无关改动，不能把整个脏工作区直接推到云端。发布版本要能对应提交 SHA、测试报告和构建号。
2. 复用仓库已跟踪的 `ToughTrial.xcodeproj` 和共享 `ToughTrial` scheme；包依赖指向同一仓库根，不上传 `.runtime`、个人资料或凭据。若以后使用 XcodeGen，应固定工具版本，并验证生成结果与 `project.yml` 一致。
3. 在 Xcode 的现有团队下关联已有 iOS App：`com.skyliu.toughtrial`。仅授权目标仓库；首次服务条款、仓库授权由用户审阅完成。[首次工作流](https://developer.apple.com/documentation/xcode/configuring-your-first-xcode-cloud-workflow)、[连接 GitHub](https://developer.apple.com/documentation/xcode/connecting-xcode-cloud-to-github)。
4. 第一阶段只启用手动发布，从明确的发布分支/提交构建。固定云端可用的 Xcode 版本，先验证与本地 Swift/SDK 的兼容性；不能把本机可编译当作云端可编译。
5. 配置构建、必要测试、iOS Archive、内部 TestFlight 分发。沿用已有测试组；不自动公开发布 App Store，不新建外部测试邀请。
6. 构建号从未使用且高于现有发布的值开始；主 App 和 Live Activity 使用同一个号。重试先查询已上传状态，避免重复上传或混淆构建。
7. 手机能看到“源码提交 → 构建 → 签名 → 上传 → Apple 处理 → 测试组可安装”的各阶段。上传成功不等于手机可安装。
8. iOS 流程通过后，为 `com.skyliu.toughtrial.mac` 配置 Mac 产品、Archive 和公证后置操作，按 Apple 要求限制工作流编辑权限。验证产物签名、公证票据和其他 Mac 的安装启动。自定义安装包与下载托管不在第一次接入范围内。

## GitHub Actions 备选方案

采用受保护发布环境和手动触发，构建明确的提交 SHA；普通 PR 只做不带签名凭据的测试。发布作业之间串行分配构建号，两端编译可并行。

- iOS：Apple Distribution 私钥/证书导出的 `.p12`、其密码、两份对应描述文件，以及 App Store Connect API 的私钥、Key ID、Issuer ID（按所选密钥类型配置）。上传认证与 App 代码签名是两件事；API 密钥不能直接替代签名私钥。[Apple 上传方式](https://developer.apple.com/help/app-store-connect/manage-builds/upload-builds/)。
- Mac：Developer ID Application 签名、Hardened Runtime、时间戳、公证及 staple 后再打 ZIP/DMG；不能用当前 ad-hoc 签名代替。公证通过与 App Store 审核也不同。[Apple 公证要求](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)。
- 密钥放在受保护的 secrets 中，不进入仓库、日志或普通构建产物；runner 上创建本次专用的临时钥匙串，仅给签名工具必要访问，结束时清理。不会修改日常登录钥匙串或关闭 Mac 锁屏。GitHub 托管 runner 作业结束销毁，自托管机器需要显式清理。[GitHub 官方说明](https://docs.github.com/en/actions/how-tos/deploy/deploy-to-third-party-platforms/sign-xcode-applications)。
- 云托管 runner 能在本机离线时继续；仅将相同流程搬到这台 Mac 的后台，仍依赖这台机器供电和网络。
- 第三方 actions 固定提交，导出产物记录哈希、签名团队、Bundle ID、构建号、Apple 回执与测试组状态。每个 runner 保存自己的工作台执行记录，不能复制本地 `.runtime/workbench` 假装是云端验收。

## 验收与下一步

研究阶段完成后，推荐先批准并完成 Xcode Cloud 的目标仓库授权，而不是要求用户提供 Mac 密码。接入代码及配置应单独审阅，不与本次 33 号发布混为一件事。

验收标准：本机锁屏或离线时，从手机网页发起一个新构建，云端完成测试和签名，App Store Connect 确认处理成功且已进入原内部测试组，手机实际出现更新；故意失败的构建须给出失败阶段。Mac 若启用统一发布，另验收公证后的包在其他 Mac 的正常安装和启动。
