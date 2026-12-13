# Build 37 TestFlight 发布

用户于 2026-10-23 明确要求发布 TestFlight。本次包含散任务收纳到独立「未分类」树，以及从树根逐层选择移动目标、新建树并移入、取消和撤销。功能验收见 [分层移入成长树](2026-10-23-tree-destination.md)。

## 固定输入与签名

- 当前源码的 383 个构建输入固定 SHA256，再复制到独立发布目录；未提交工作区完整保留，不宣称 Git 已收束。
- 发布版本 1.0 (37)。构建号和手动签名配置只作用于冻结副本。
- 复用已配置的 App Store Connect API 密钥、分发证书、描述文件与专用发布钥匙串，无需桌面登录。此次未额外锁屏测试。
- 主 App 和 Live Activity 签名及描述文件均验证通过。
- IPA SHA256：`29cf9e4dff28102eded1ac992e589963fbd320f05eac49dc2e334b9455d3d6ba`。

## 执行证据

以下均 execution verify 通过：

| 阶段 | 执行 ID | 结果 |
| --- | --- | --- |
| 查询最新构建 | `exec_90c999697c46dd6d1b90483b` | 最新 36 |
| 冻结源码 | `exec_06e72e499ad562ab16fc9a87` | 通过 |
| iOS 归档签名 | `exec_8f07728ee64135e1f9431677` | 通过 |
| 导出与两目标签名校验 | `exec_06aa0629351c59bffa60b690` | 通过 |
| 上传 | `exec_d28574021eb9b97f89367c82` | Apple 上传命令成功 |
| 首次处理查询 | `exec_ac54a3749b338b6ca098e6e9` | 刚上传，尚未出现构建 |

Delivery UUID：`标识已省略`。
原始清单、日志、IPA 与 Apple 回执保存在忽略目录 `.runtime/testflight-tree-20261023/`。未重复上传。

## 可安装状态

`exec_5c836799c24cf44dec1442ce` 查询确认：Apple 处理状态 `VALID`，内部状态 `IN_BETA_TESTING`，`autoNotifyEnabled=true`，「个人测试」组已实际包含 Build 37。该查询已 verify 通过，可以从 TestFlight 安装。

本次未更新 Mac 安装，也未代表用户进行真机验收。

## 工作区收尾

发布执行与 Apple 查询均已验证；工作区 closeout 仍因 `uncommitted_changes` 和历史 `unresolved_execution` 未通过。保留 72 项未暂存修改与 152 项未跟踪文件，不将发布成功表述为仓库已清理、提交或全部历史验收通过。
