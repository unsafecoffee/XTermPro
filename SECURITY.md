# 安全反馈 / Security

涉及凭据、主机身份、远程命令、文件覆盖或隐私的问题，请勿在公开 Issue、PR、截图中发布敏感细节。若仓库的 [Security](https://github.com/unsafecoffee/XTermPro/security) 页面提供 **Report a vulnerability**，请通过该入口私下报告。如入口不可用，请仅在 Issue 中请求私下联系，等维护者提供渠道再说明细节。

请提供应用版本、macOS 版本、影响范围和使用虚构数据的最小复现。请勿附上真实账号、私钥、令牌、完整日志、备份、会话库、`.device` 或内网信息。如不慎公开了凭据，请及时撤销或更换。

## 本机使用

- 先核实服务器指纹。普通 FTP 使用明文，请优先选用 SFTP 或验证证书的 FTPS。
- 默认自动解密依赖本地解密材料。共用设备建议设置主密码。会话、历史、导出的配置和远程编辑临时文件也可能包含敏感内容。
- 日志默认记录 30 天，录制与新日志加密分开控制。敏感操作前可暂停记录，关闭批量同步输入，核对连接目标。
- 每日检查默认关闭。检查仅请求 GitHub 的公开版本信息。确认更新后，Sparkle 校验签名清单、应用标识和 ZIP 签名。应用只接收当前项目的正式版应用包。请勿在仓库、安装包或反馈中包含更新签名私钥。
- 发布包提供 SHA-256 清单。应用使用本机临时签名，未使用 Developer ID 签名或 Apple 公证。有疑问时请检查源码并在本机构建。

## Reporting in English

Use **Report a vulnerability** on the [Security page](https://github.com/unsafecoffee/XTermPro/security) when available. If unavailable, open a public issue asking only for a private contact channel. Keep vulnerability details private until a suitable channel is available.

Include the version, macOS release, impact and a minimal example with synthetic data. Never upload real credentials, private keys, tokens, full logs, backups, local databases or the `.device` file. Revoke or rotate any credentials exposed by mistake.

Check the [user guide](Docs/Guide.en.md) for the behavior of automatic decryption, logging, synchronized input and file transfers. Verify download checksums against the matching release. Optional daily checks request public release metadata from GitHub. Sparkle verifies signed feeds, app identity and update archives. Keep update signing keys out of the repository, releases and bug reports. The app is ad hoc signed and has no Developer ID signature or Apple notarization.
