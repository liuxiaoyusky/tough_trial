# 本机锁屏发布验证

目标：Mac 开机联网、用户会话保留时，签名与上传不再依赖 Xcode 桌面登录窗口。用户已明确授权新增发布专用 API 密钥、Apple Distribution 证书及主 App / Live Activity 描述文件，保留旧证书和 Developer API 权限。

## 已完成

- 发布专用 API 密钥、证书和私钥仅保存在本机用户私有目录；不进入 Git。API 读取该 App 成功。
- Apple Distribution 证书与两份 App Store 描述文件已签发并安装；旧证书未撤销。
- 专用钥匙串保留原有搜索列表；未解锁或改动登录钥匙串。通过系统 API 解锁与实际 codesign 探针验证，结束后重锁。
- Build 34 使用 Build 33 已审核冻结源码；363 个原始文件哈希核对通过。本轮仅验证发布路径，不声称加入新产品功能。
- Build 34 真正归档成功，IPA 导出成功；实际主 App 与扩展的签名、证书、bundle、版本及描述文件校验通过。
- Mac Build 34 构建成功；ad-hoc 签名验证及 ZIP 完整性检查通过，未替换正在使用的已安装 App。
- Apple altool 27.0.5 使用发布 API 密钥验证现有 IPA：`VERIFY SUCCEEDED with no errors`。这证明认证和包预检成功，不代表已上传。
- 已清除本轮生成的 PEM/P12 和导入密码中间文件；分发私钥仅保留在专用钥匙串。API 私钥和专用钥匙串解锁配置仍保存在本机私有目录。
- 发布脚本 10 项测试通过：错误 App/版本、过期或错误分发配置、凭据文件权限、外部 API 路径、源码漂移、IPA 漂移、未知上传防重传、异常后重锁与密码不出现在 argv。

| 证据 | execution ID | 结果 |
| --- | --- | --- |
| 专用钥匙串初次实际签名 | `exec_34d7ff2f6f5f19603fc55954` | 通过 |
| 描述文件下载、校验与安装 | `exec_aff8bafe87d8458ccb9bf690` | 通过 |
| 固定 Build 34 输入 | `exec_f8d3363d38f591d6000a24a2` | 通过 |
| 核对原始 363 文件/钥匙串搜索列表 | `exec_b7ffa9655e46e54c09b2c893` | 通过 |
| 实际 iOS archive | `exec_dd0f52bcd1d5d7db481c7cbe` | 通过 |
| Security.framework 解锁和签名探针 | `exec_4a8d0008bfc44ca2d3b185ba` | 通过 |
| IPA export + 后置验证首轮 | `exec_c8045e0a23639b0ec6d26b96` | 导出成功；后置证书提取参数错误，执行失败保留 |
| 修正参数后仅验证原有 IPA | `exec_fcb77b1fe1366d3b15220150` | 通过，未重复导出 |
| 10 项发布边界测试 | `exec_ee3684c969507b1d3c941ffa` | 通过 |
| Mac Build 34 构建/签名验证/打包 | `exec_9adf380787aa20775f9096c3` | 通过 |
| Apple 上传工具包预检/API 认证 | `exec_e3141e17aaad793a3caf41e0` | 通过 |
| 清除本轮证书导入私钥中间文件 | `exec_13b0723d67119a9bf4985612` | 完成 |

其他前置失败保留在 `.runtime/locked-release-20261022`：API Developer 权限创建描述文件返回 403（改用已授权网页一次性创建）；PKCS12 同密码文件双读失败；探针复制系统文件元信息受限（改为只复制内容）；缺少实现的 RED 测试。未通过记录不改写为成功。

## 初始阶段未完成项（后续结果见下文）

- 真正锁屏后的签名、导出、上传还未实测；已向用户提出锁屏时间协调，等待回复。
- Build 34 尚未上传；Apple 处理及内部测试组可安装未验收。
- 当前仓库存在大量此前开发改动，本任务未全量提交、未 push；工作区整体关闭不能视为通过。
- 阶段 closeout 实际返回 `uncommitted_changes`、`unresolved_execution`；没有为了消除提示清理旧改动或覆盖历史执行。

原始请求/日志：`.runtime/locked-release-20261022`。固定源码/归档/IPA：`.runtime/release-20261022-build34`。工作台记录位于共享 `ai-dev-workbench/.runtime/workbench`，按当前 Tough Trial 项目与会话归属。

## 实际锁屏验收已完成：Build 36

用户随后明确要求立即测试锁屏更新。2026-10-22 真正锁屏后，从同一已测 Build 35 源码生成 Build 36：iOS 归档、签名、导出、API 上传、Mac 构建及安装启动均成功。六阶段 190 次系统状态采样全部显示锁屏，专用签名钥匙串结束后已重新锁定。Apple 已返回 VALID / IN_BETA_TESTING，原个人测试组可安装 Build 36。

详见 [Build 36 实测记录](2026-10-22-build36-locked-test.md)。旧 Build 34 仍保留为早期验证产物，不需再上传；此前失败与未闭合记录未改写。电脑保持锁屏，用户自行解锁。本次不证明关机、断网、合盖睡眠或重启未登录时可发布。
