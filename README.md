<p align="center"><img src="Docs/Images/icon.png" width="92" height="92" alt="XTerm Pro"></p>
<h1 align="center">XTerm Pro</h1>
<p align="center">在一个 macOS 窗口里连接服务器、对照终端输出、批量执行命令和传文件。</p>
<p align="center">
  <a href="https://github.com/unsafecoffee/XTermPro/releases/latest"><strong>下载 Mac 版</strong></a> ·
  <a href="Docs/使用手册.md">中文手册</a> ·
  <a href="README.en.md">English</a> ·
  <a href="LICENSE">MITNC-1.0</a>
</p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Docs/Images/split-zh-dark.png">
  <img src="Docs/Images/split-zh-light.png" alt="在两个 SSH 分屏里对照 web-01 和 web-02 的运行状态，并准备向两台主机发送磁盘用量查询" width="100%">
</picture>

[深色界面](Docs/Images/split-zh-dark.png) · [浅色界面](Docs/Images/split-zh-light.png)　图中主机与输出均为演示数据。

## 安装

需要 **macOS 14 或更高版本**。Apple Silicon 和 Intel 共用一个安装包。

1. 下载 [DMG](https://github.com/unsafecoffee/XTermPro/releases/latest/download/XTerm-Pro-universal.dmg) 或 [ZIP](https://github.com/unsafecoffee/XTermPro/releases/latest/download/XTerm-Pro-universal.zip)。
2. 在下载目录运行 `shasum -a 256 XTerm-Pro-universal.dmg`，与同一版本的 [SHA256SUMS.txt](https://github.com/unsafecoffee/XTermPro/releases/latest/download/SHA256SUMS.txt) 比对。使用 ZIP 时请换成对应文件名。
3. 打开 DMG 或解压 ZIP，把 **XTerm Pro** 拖到「应用程序」。
4. 打开应用，按 `⌘T` 试用本地终端，或按 `⌘N` 添加 SSH 会话。首次连接请通过可信渠道核实主机指纹。

**已有用户**　从 v1.0.5 起可通过「XTerm Pro → 检查更新…」下载并安装新版。「设置 → 关于」可开启每日检查。安装前会创建本机加密恢复点，更新只替换应用包。旧版用户首次升级请退出应用后手动替换 `XTerm Pro.app`，保留数据目录。

> **签名说明**　应用内更新独立验证签名。应用本身使用本机临时签名，尚未使用 Apple Developer ID 签名或公证。macOS 可能阻止打开下载的应用。可按下文从源码在本机构建，无需关闭系统安全保护。

## 日常操作

| 任务 | 如何使用 |
| --- | --- |
| 管理几百台服务器 | 按文件夹、标签和收藏整理会话。用 `⇧⌘F` 搜索，或按 `⌘L` 输入 `user@host:22` 临时连接。可选用公共凭据，按 IP 匹配账号或在连接时临时选择。 |
| 重连时自动登录 | 在已保存的独立 SSH 或 SFTP 会话中，标准密码框默认勾选「记住密码」。登录成功后密码加密保存在本机。可在「设置 → 连接与认证」更改默认值。 |
| 在同一目录另开终端 | 双击顶部标签，在当前目录打开独立的 Shell。SSH 标签复用已登录的连接，关闭原标签后仍能继续工作。 |
| 分屏与标签组 | 拖动标签到窗格边缘分屏，到中央合并。拖分隔线调大小，关闭最后一个标签后相邻窗格自动补位。也可切换到自由布局。 |
| 批量发命令 | 按 `⌘E` 打开撰写栏，选择目标，核对主机名后发送。用「独立执行并汇总」查看每台主机的输出、退出码和耗时。 |
| 上传与编辑文件 | 直接把文件拖入 SSH 终端。远端 Shell 通过 OSC 7 报告目录时自动预填，否则手动选择。`⌘U` 打开文件管理，支持 SFTP、FTP、FTPS 等协议。 |
| 按时间提取文件 | 在「传输 → 双栏 → 筛选」里按文件名、正则和时间查找。可递归子目录、补查正在写入的文本、下载原件或只导出目标时段。 |
| 检查运行状态 | 按需开启 Linux 监控，查看资源使用情况和告警。日志、终端回放、SSH 隧道、快捷脚本和加密备份均可在应用内管理。 |
| 选择终端背景 | 在「设置 → 终端与输入 → 背景图片」浏览原神、童年回忆、风景、纯色共 28 张离线壁纸，或拖入自己的图片。 |

初始语言为简体中文。用 `⌘,` 切换语言和主题。独立任务从登录用户的默认目录启动。终端里再次执行 `ssh` 或进入容器时，文件操作仍指向原连接，上传前请核对目标。

## 本机数据与安全

- 数据默认位于 `~/Library/Application Support/XTerm Pro`。记住的密码在本机加密保存，不写入 macOS 钥匙串。默认自动解密，能同时取得凭据库和本机解密材料的人可能读出密码。共用设备建议启用主密码。
- 日志默认开启，保留 30 天。新日志加密和回放录制需另行开启。处理敏感数据前可暂停记录，输入密码前请关闭同步输入。
- 普通 FTP 明文传输账号、密码和文件，优先使用 SFTP 或验证证书的 FTPS。请勿把真实会话、密钥或完整日志贴到公开 Issue。

## 从源码构建

在安装了 Swift 6 和 macOS SDK 的 Mac 上执行以下命令。可使用 Xcode 或 Command Line Tools。项目已附带 SwiftTerm 和 Sparkle，应用构建无需额外下载依赖。

```sh
git clone https://github.com/unsafecoffee/XTermPro.git
cd XTermPro
./build.command
open "dist/XTerm Pro.app"
```

构建脚本会打包两个架构的主程序、认证助手、图标、双语手册和许可文件。运行 `Scripts/verify test` 执行基础测试。完整协议测试和分发步骤见[贡献指南](CONTRIBUTING.md)。

## 文档和许可

[安装说明](Docs/安装说明.txt) · [使用手册](Docs/使用手册.md) · [开发说明](Docs/开发说明.md) · [验收记录](Docs/验收报告.md) · [安全说明](SECURITY.md) · [提交反馈](https://github.com/unsafecoffee/XTermPro/issues/new/choose)

从 v1.0.1 起，XTerm Pro 的原创代码和文档采用 [MIT + NO CLAUDE 许可证（MITNC-1.0）](LICENSE)。此版本公开源码，但因限制特定主体使用，不符合 [OSI 开源定义第 5 条](https://opensource.org/osd)。

第 2 条排除 Anthropic 及其关联方、代表它们行事的人员，以及为它们利益运行的 Claude、Claude Code 等系统。独立用户可为与 Anthropic 无关的自身用途选择工具。再分发和衍生作品须保留第 2 条限制。

[v1.0.0](https://github.com/unsafecoffee/XTermPro/blob/v1.0.0/LICENSE) 发布时采用的 MIT 许可保持不变。SwiftTerm 保留其[上游 MIT 许可](Vendor/SwiftTerm-LICENSE.txt)，详见[第三方声明](THIRD_PARTY_NOTICES.md)。
