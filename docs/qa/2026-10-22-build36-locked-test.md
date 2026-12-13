# Build 36 真正锁屏发布测试

用户明确要求“你现在测一下锁屏能不能更新”。沿用 Build 35 已验证源码，只将构建号改为 36，验证本机锁屏下的 iOS 构建、签名、导出、上传与 Mac 构建、安装。

## 环境与方法

- 继续使用现有分发证书、描述文件、API 密钥与专用钥匙串；不改登录钥匙串或系统安全设置，不索取密码或验证码。
- `CGSessionCopyCurrentDictionary` 读取 `CGSSessionScreenIsLocked`；锁屏前为 false。原始状态探针为忽略目录 `.runtime/locked-test-20261022/screen.swift`。
- 第一次命令行快捷键失败：System Events 拒绝 osascript 发送按键（1002），`exec_eb9cc0d8c3df71f9adf0bba4` 留作失败记录。未修改辅助功能权限。
- 后续通过 CUA 对目标 Tough Trial Mac 桌面执行 Ctrl+Cmd+Q。桌面窗口随锁屏不可访问；同一发布执行环境的探针确认 `locked=true`、`on_console=true`：`exec_65b03b0cf1fc9050bc151385`。
- 每阶段开始前检查锁屏，执行中每两秒及结束时采样；记录时间戳、锁屏值、退出码。不将采样表述为无间隔监控。
- 原始工作区未全量提交；冻结 Build 35 的 377 文件经哈希确认，Build 36 仅使用同份输入。预检 `exec_5ac1e60fa257cfcef5340f34`。

## 结果

| 阶段 | 执行 | 锁屏样本 / 结果 |
| --- | --- | --- |
| 准备冻结源码 | `exec_729223365702ff99e18c675c` | 3 次，全锁屏，通过 |
| iOS 归档及签名 | `exec_2b2cad17e567f6898823cf43` | 67 次，全锁屏，通过 |
| IPA 导出及两目标签名检查 | `exec_ab30c2ab2b63c5f9e0227434` | 4 次，全锁屏，通过 |
| 上传 TestFlight | `exec_deabec41f9b26e6a0ccae883` | 43 次，全锁屏，通过 |
| Mac 构建、签名和打包 | `exec_4905f415571a45e1d60025ee` | 69 次，全锁屏，通过 |
| Mac 安装及启动 | `exec_1e77b305704ad1bbfec6d8cd` | 4 次，全锁屏，通过 |
| 结果与钥匙串审计 | `exec_556c73c9588d7b3c01d41d4c` | 六阶段共 190 个样本全部锁屏；专用钥匙串已重新锁定；与 Build 35 冻结源码清单完全一致 |

以上 execution 均 verify 通过。阶段锁屏采样不覆盖阶段间的空隙，不能解释为无间隔连续监控。

Mac 1.0 (36) 已安装到 `outputs/mac/ToughTrialMac.app` 并保持进程运行；安装文件摘要与产物相同。安装使用精确目标进程 SIGTERM（不使用强杀），备份旧 App 后替换，不调用桌面按键或修改资料目录；旧 App 保存在本轮 runtime。ZIP 为 `outputs/mac/ToughTrialMac-1.0-36.zip`。锁屏下无法观察实际窗口，因此只证明安装、签名和启动进程，不冒充解锁后的 UI 验收。

Apple 已接收 Build 36（Delivery UUID `标识已省略`），首次处理查询为 VALID / READY_FOR_BETA_TESTING；后续 `exec_c665fa0672371005e39b06c4` 查询确认 VALID / IN_BETA_TESTING，个人测试组实际包含 Build 36，autoNotifyEnabled=true；查询时仍为锁屏，execution verify 通过。

仍不覆盖关机、离线、合盖睡眠，以及重启后未完成首次登录。测试结束不自动解锁电脑。

结论：本机实际锁屏更新验证通过。Mac / TestFlight 均为 1.0 (36)，与 Build 35 功能源码相同。没有关闭安全保护或为签名上传解锁桌面；本轮没有用户真机安装反馈。原命令行锁屏失败、旧未闭合执行与未提交工作区仍保留。
