# 参与 XTerm Pro 开发

欢迎用中文或英文提交反馈、文档改进和代码。报告问题时请说明应用版本、macOS 版本、芯片、复现步骤、预期与实际结果。如果涉及安全或隐私，请先阅读[安全说明](SECURITY.md)。

请先阅读[项目许可 MITNC-1.0](LICENSE) 和[第三方声明](THIRD_PARTY_NOTICES.md)。提交改动前，请确认你有权按适用条款分享代码和文档。

## 修改前

1. 在 macOS 14 或更高版本安装带 Swift 6 和 macOS SDK 的 Xcode 或 Command Line Tools。
2. 阅读[开发说明](Docs/开发说明.md)。主程序在 `Sources/XTermPro`，认证助手在 `Sources/Prompt`，C 桥接在 `Sources/Bridge`。改动 `Vendor` 时请标明上游版本和本地差异。
3. 用 `Scripts/verify test` 跑基础测试。开发时可用 `Scripts/package debug` 构建调试应用。需要隔离的交互测试时请使用下方的 `Scripts/lab window`。
4. 提交前请检查 `git diff --check` 和 `git status --short`。涉及界面的修改请同时检查中文、英文和两种主题。修复缺陷时请补充可重复的测试。

## 集成测试

需要 Python 3.10 或以上。首次准备会下载测试依赖并在 `.build/lab` 编译单独的 lrzsz 对端。可用 `XTP_PYTHON` 指定 Python 的绝对路径。服务仅监听本机回环地址，请使用临时测试数据。

```sh
Scripts/prepare-lab
XTP_FULL_TESTS=1 XTP_UI_PREPARE=1 XTP_LARGE_LIBRARY=1 Scripts/lab
XTP_FULL_TESTS=1 XTP_UI_PREPARE=1 XTP_LARGE_LIBRARY=1 Scripts/lab -c release
XTP_LARGE_LIBRARY=1 Scripts/lab window
```

测试窗口退出后会清理本轮数据。请勿在测试版中保存真实服务器、密码或私钥。分发脚本需要 Python 3 标准库。运行 `Scripts/distribute` 可以生成通用应用、DMG、ZIP、源码包与 SHA-256 清单。请在干净的工作区执行，检查归档文件列表后再分发。

## Pull requests

Read the [MITNC-1.0 license](LICENSE) and [third-party notices](THIRD_PARTY_NOTICES.md) before contributing. Check that you have the right to share the changes under the applicable terms. Small, focused changes are welcome in English or Chinese. Describe what changed, why, and how you tested it. Use synthetic hosts such as `192.0.2.11` in examples. Remove identifying details from screenshots and logs, and read [Security](SECURITY.md) before reporting a sensitive issue.

Use Swift 6 with the macOS SDK. Run `Scripts/verify test` for the offline suite. The optional commands above prepare loopback integration tests, exercise both build configurations and start a disposable test window. Run `./build.command` for a universal app or `Scripts/distribute` (requires Python 3) for the full set of release artifacts. Keep changes to vendored code isolated and retain upstream license notices.
