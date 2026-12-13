# Build 35：复测及双端发布

用户要求重新测试，并延续已授权的 Mac / TestFlight 更新。此版本使用本轮实际测试的源码，不使用旧 Build 34 的源码副本。

## 来源与验证

- 原始源码根为当前 Tough Trial 仓库；保留脏工作区，不整批提交或删除他人改动。
- 构建输入清单 `.runtime/retest-release-20261022/source-manifest.json` 固定 377 个文件。归档副本位于 `.runtime/release-20261022-build35/source`，只有两项 iOS 目标签名设置在副本内改为现有手动签名；构建号由命令覆盖为 35。
- 四项 iOS 实际交互测试通过（0 失败）；源码与结果核查 `exec_f566f48735b08a6422493cc6` 通过。测试运行本身因请求生成脚本改变保留 `source_changed`，未改写成验证通过。旧 CoreSimulator 中断记录仍保留。详见活动标签 QA。
- 复用同一产品源码的已完成 Swift 386 项测试（6 跳过）、Mac 原生构建/分类模型测试及标签 UI 验证；未把它们冒充本轮重新运行。
- 发布脚本 10 项检查通过：`exec_206b8bfad1657a5483623895`。

## 发布运行

| 步骤 | 执行 | 状态 |
| --- | --- | --- |
| 查询 Apple 旧版本与内部组 | `exec_e0fbb02110db11fc22a4761b` | 最新 Build 33 VALID；个人测试组自动接收所有构建 |
| 准备冻结副本 | `exec_6b143f449a16c54dc9f061e2` | 通过 |
| iOS 归档及签名 | `exec_4ed6291b9a6561c5167ec225` | 通过 |
| 导出及实际 IPA 签名/描述文件检查 | `exec_f656bfafbb76cbbcb852020c` | 通过 |
| 上传 | `exec_3ecd3f6e673e2082c0c0049a` | 成功；Delivery UUID 标识已省略 |
| Apple 处理与内部组可用性 | `exec_8058c3074e8f2bcdf6dd6c7b` | VALID / IN_BETA_TESTING；个人测试组实际包含 Build 35，autoNotifyEnabled=true |
| Mac 构建及 ZIP 校验 | `exec_af9881702c4843fe6d5cc0a1` | 通过 |
| Mac 备份、安装与启动 | `exec_34e7dc7d3e287ad2a3e155a6` | Build 35 安装至 outputs/mac/ToughTrialMac.app，进程保持运行；安装文件摘要与产物一致 |

后台归档与导出使用已有 API/专用钥匙串配置，没有请求桌面交互；本轮没有主动锁屏，不宣称完成真正锁屏状态的验证。Mac 包沿用本机 ad-hoc 签名，不是公开公证发行包。

个人任务全量 AI 分类、长期方向树写入用户资料以及 iPhone 13 Pro 真机验收尚未执行。本次发布提供功能入口，不伪称真实数据效果已经验收。

发布完成：iOS TestFlight 1.0 (35) 已供原内部组安装；Mac 1.0 (35) 已安装启动，ZIP 位于 `outputs/mac/ToughTrialMac-1.0-35.zip`。这不代表用户已安装或完成人工验收。工作区历史未提交改动、旧未闭合执行仍作为 closeout 开放项保留。
