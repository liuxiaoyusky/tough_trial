# Mac 锁屏后台发布

2026-10-22，用户确认只要求 Mac 开机、联网且登录会话存在时，锁屏仍可更新；不要求关机或离线发布。使用本机 CLI，无需新增云构建订阅。

上传与签名分开：App Store Connect Developer API 密钥用于上传与查询；本机发布专用钥匙串持有 Apple Distribution 私钥。只解锁专用钥匙串，不解锁或修改登录钥匙串，不关闭系统锁屏。任务运行期间可用 `caffeinate -i` 防止空闲睡眠，不阻止显示器锁屏。日志不得包含私钥、JWT、钥匙串密码。

凭据保存在用户目录 `.config/tough-trial/release`，权限 700/600，不进入 Git 或应用产物。发布输入使用已经审核的固定源码/归档；当前脏工作区不得自动全量提交。每阶段通过工作台 execution run/verify 留痕，输出独立日志；上传结果不明时先查询构建，不自动重复上传。

验收分为：API 认证、无交互签名、锁屏状态下归档/导出/上传、Apple 处理完成、原内部测试组可安装。Mac 延续现有本机 ad-hoc 安装包；Developer ID 公证分发不在本次范围。不要把本机 Mac 包称为已公证公开发行包。

当前状态与运行编号见 [本轮记录](../qa/2026-10-22-locked-release.md)。2026-10-22 已完成 [Build 36 真正锁屏实测](../qa/2026-10-22-build36-locked-test.md)：锁屏下构建、签名、上传及 Mac 安装成功，TestFlight 原内部组可安装。

## 已配置的本机入口

`Tools/LocalRelease/release.py` 提供独立阶段，均由工作台 `execution run --request … --apply` 启动并 `execution verify --run …`，不要直接把 shell 成功当作发布验收。

| 阶段 | 参数与行为 |
| --- | --- |
| `prepare` | `--source 已审核源码目录 --source-manifest 原始哈希清单 --output 新输出目录 --build 新构建号`；只复制构建输入，拒绝哈希变化或额外文件；修改副本的两目标签名设置。 |
| `archive` | `--output 输出目录 --derived 独立DerivedData目录`；解锁专用钥匙串，手动签名主 App/扩展，结束后重锁。 |
| `export` | `--output 输出目录`；导出 IPA，验证实际证书、签名、描述文件、bundle ID 和版本号，固定 IPA 哈希。 |
| `verify-export` | 导出已成功但后置检查失败时，只检查已有 IPA，不重复导出。 |
| `upload` | `--output 输出目录`；校验 IPA 哈希和 Apple 版本查重，使用 API 密钥上传，不使用 Xcode 登录会话。 |
| `status` | 只查询该 App/构建号，保存 Apple 返回状态。 |
| `mac` | `--output 输出目录 --derived 独立DerivedData目录`；构建 Apple Silicon Mac 包，明确使用并校验 ad-hoc 签名，生成 ZIP。 |

请求固定 `release.py`、`apple_api.py`、`keychain.py` 和对应 `release.json` 的哈希；准备阶段另固定原始源码清单。stdout/stderr 写入本次忽略目录的独立日志，工作台本身不保存这些输出。当前工作台每次运行上限 300 秒；若超时，先检查子进程及既有日志/产物，不能直接重跑。运行记录、产品结果和屏幕是否锁定分别记录。

上传前会写入 `upload-attempt.json`。出现网络中断、超时或结果不明时，此文件会阻止自动重传；先执行 `status` 并核对 Apple 处理结果。不得仅为重试删除回执。成功上传也不等于 Apple 已处理完或测试组可安装。

专用钥匙串通过 Security.framework 解锁，密码不放入进程参数。安装时已保留原搜索列表并加入专用钥匙串，发布时只检查而不修改搜索列表。普通异常会重新锁定；进程被强制杀死时无法保证执行清理，专用钥匙串自身的 1 小时超时/睡眠锁定仍保留，恢复工作时须先检查运行状态再重锁。不要同时运行两份签名流程。

首次配置的证书/描述文件有效期至 2027-10-22。续期仍需单独处理；此流程不自动创建、撤销证书或扩大 API 权限。电脑重启后需本人先完成登录；锁屏可以继续运行，关机、断网、合盖睡眠不在保证范围。

依据：[Apple 上传方式](https://developer.apple.com/help/app-store-connect/manage-builds/upload-builds/)、[Apple 证书角色要求](https://developer.apple.com/help/account/certificates/certificates-overview/)、[GitHub 独立钥匙串签名示例](https://docs.github.com/en/actions/how-tos/deploy/deploy-to-third-party-platforms/sign-xcode-applications)。API 上传凭据不等于签名证书；Distribution 证书创建需要 Account Holder 或 Admin。
