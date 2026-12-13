# GitHub 网页授权：一次性注册

本轮 iPhone / Mac 共用 OAuth device flow：连接 → 自动复制短码、打开 GitHub → 网页粘贴短码并授权 → 返回 App → 选库或创建私有库 → 连接并同步。

## 账号持有人操作

打开 https://github.com/settings/applications/new ，注册 OAuth App（不是创建 PAT）。

| 字段 | 填写值 |
| --- | --- |
| Application name | Tough Trial Schedule Sync |
| Homepage URL | https://github.com/liuxiaoyusky/tough_trial |
| Application description | Sync my Tough Trial tasks and schedule between iPhone and Mac through a private GitHub repository. |
| Authorization callback URL | http://127.0.0.1 |
| Enable Device Flow | 勾选（如注册页没有，在注册完成后的设置页开启） |

Callback URL 是注册必填占位，本版本设备授权不会监听或访问它；不是一个需要部署的网站。不需要生成、下载或发送 Client Secret。注册后提供页面上的 **Client ID**（公开应用标识）。不要发送 Client Secret、访问 Token 或 GitHub 密码。

本版不主动请求 offline_access。GitHub 返回短期 Token 和 refresh_token 时，完整保存于本机钥匙串并在到期前自动续期；设备授权的续期不使用 Client Secret，也不扩大权限。只有刷新凭据失效或被撤销时才需要重新授权。仓库按已验证的账号 ID 绑定，同账号重新授权立即替换同步所用凭据；手动 PAT 保持独立。授权等待与已领取但尚未验证的凭据可在断网或重启后恢复。

## 开发者打包配置

2026-10-14 已配置官方构建的公开 Client ID `Ov23li9aEi4vP99uvtVf`，GitHub 设备码接口已确认 Device Flow 可用。普通用户无需另行注册；独立发行版如使用自己的 OAuth App，可替换下面的构建配置。

两个 target 使用同一个 Xcode build setting：`TOUGH_TRIAL_GITHUB_CLIENT_ID`。在 `project.yml` 全局 `settings.base` 填入 Client ID，然后执行 XcodeGen 生成工程。iOS Info.plist 与 Mac 自动生成的 Info.plist 都映射到 `ToughTrialGitHubClientID`。

Client ID 是公开标识，可随 App 打包。任何 Client Secret 均不得写入源码、Info.plist、日志或安装包。未配置时网页授权按钮禁用，并明确显示原因；旧同步配置及高级手动配置保留。

## 两台设备连接同一个库

1. 第一台授权，选择已有的可写私有库，或显式创建 `ToughTrial-Data`。新库创建后还需点击“连接并同步”。
2. 第二台授权同一 GitHub 账号，选择第一台的同名库。无需再次建库。
3. 核对仓库、分支、文件路径三个值。默认使用仓库实际默认分支及 `schedule.md`。旧配置若使用其他分支/路径，第二台在确认同步位置的“使用其他分支或文件”中设成相同值，再连接。
4. 使用“复制同步位置”分享这三个非凭据字段；不要复制 Token。
5. 首次连接沿用现有合并规则，冲突保留双方版本。本轮范围仅任务和日程，不含录音、附件、账目或聊天。

## 权限与验证边界

OAuth 的 `repo` 权限覆盖用户获准访问的私有仓库，不能限制为仅一个选中仓库。App 内选库只限制本产品操作目标。希望更窄授权时，继续使用高级设置的 fine-grained PAT（单库 Contents 读写）。GitHub App 的按仓库安装授权是不同接入方案，本轮未实现。

创建仓库使用当前个人账号，固定 private=true、auto_init=true。名称冲突或响应丢失先刷新列表，不自动重试 POST。列表只展示可写、未归档私有库，并支持分页。

联调必须在 Client ID 配好后由用户在 GitHub 页面确认授权。使用专门的测试仓库和合成任务；验收手机创建→Mac 拉取、Mac 修改→手机拉取、离线后重试、重新授权、取消、重名和冲突。没有真实双端验收记录前，不能标记为上线完成。

官方依据：[设备授权](https://docs.github.com/en/apps/oauth-apps/building-oauth-apps/authorizing-oauth-apps#device-flow)、[创建私有仓库](https://docs.github.com/en/rest/repos/repos#create-a-repository-for-the-authenticated-user)。
