# XTerm Pro 2.0 · Windows 预览版

当前版本为 `2.0.0-preview.1`。这个目录包含 Windows 客户端、安装器和自动化测试。Mac 版继续使用仓库根目录的 Swift 工程。Windows 版复用同一套应用图标、20 张背景图片以及 Mac 版的会话备份格式，另有 8 种纯色背景。

## 先试用

| 设备 | 安装版 | 解压试用 |
| --- | --- | --- |
| Intel 或 AMD 64 位电脑 | `windows-x64-setup.exe` 结尾的文件 | `windows-x64-portable.zip` 结尾的文件 |
| Windows ARM64 电脑 | `windows-arm64-setup.exe` 结尾的文件 | `windows-arm64-portable.zip` 结尾的文件 |

目标系统为 Windows 10 1809 以上的 64 位版本或 Windows 11，需要近期的 [Microsoft Edge WebView2 Runtime](https://developer.microsoft.com/microsoft-edge/webview2/)。安装版为当前账号安装。免安装版需完整解压后双击 `XTerm Pro.exe`，与安装版共用用户资料。两个版本均未进行 Authenticode 签名。请核对文件来源和 SHA-256，遵循设备的安全策略。

进入「设置 → 关于 → 开始自检」可检查 WebView2、当前用户的 DPAPI 和 CMD 伪控制台。若界面未打开，也可在程序目录的 CMD 里执行 `"XTerm Pro.exe" --self-test`。自检不连接远程服务器，不读取保存的会话。

更多操作见 [中文试用说明](installer/README.txt)。

## 功能和边界

- 本地终端通过 Windows ConPTY 运行 Windows PowerShell、CMD 或单独安装的 PowerShell 7。界面使用 Wails、WebView2 和 xterm.js。
- SSH 支持密码、私钥、交互验证及主机指纹校验。可按会话保存登录资料，也可选用公共凭据。无公共凭据时直接使用独立登录。
- 双击已连接的 SSH 标签，在同一条连接上打开独立的终端通道。程序会尝试识别 Linux 上的当前工作目录，也可使用终端报告的 OSC 7 路径。无法确认目录时会提示并回到登录目录。
- 标签拖至边缘分屏、中心合并、标签栏排序。关闭最后一个标签后移除空窗格。最多同时展示 12 个窗格。支持批量发送前核对目标、快捷命令、正则选词、自动复制、右键粘贴、终端搜索和 Ctrl 滚轮缩放。
- SFTP 可复用 SSH 连接。独立连接还支持显式 FTPS 和明文 FTP。传输支持文件选择、拖放、进度、取消、创建目录和改名。遇到同名文件会提示。断网或强制结束进程后，远端可能留有临时文件。
- 监控页打开时按需读取 Linux 指标。日志页可查看、筛选和导出当前终端的滚动缓冲区。尚未移植 Mac 版的完整备份恢复、持久日志回放、端口转发和自动更新。
- 用户资料保存在 `%LOCALAPPDATA%\XTerm Pro`。程序默认安装在 `%LOCALAPPDATA%\Programs\XTerm Pro`。安装器和卸载器只处理程序和快捷方式。资料库使用 Windows 当前账号的 DPAPI，不能直接跨账号复制。自定义背景副本、手动导出的日志和 CSV 属于普通文件。

## 从 Mac 版迁移服务器

1. 在 Mac 的「设置 → 备份与恢复」中选中「会话、资产与工作区」「分组」「收藏与最近连接」。建议使用独立密码备份。请妥善保存备份，它可能包含敏感的服务器地址。
2. 在 Windows 上点「全部会话」旁边的「… → 导入 Mac 会话 (.xtp)」。可读取 v1 普通备份或独立密码备份。仅限原 Mac 的设备恢复点不能用于迁移。
3. 核对预览，必要时给缺少用户名的会话统一补充用户名。留空将跳过这些会话。点击「合并到本机」后才会写到 Windows 资料库。
4. 同地址、端口、协议和用户名的记录会跳过。导入只保留名称、地址、端口、协议、用户名、分组、标签与收藏。密码、私钥、凭据关联、指纹、脚本和历史不会迁移。首次登录请重新核对指纹。

也可通过 UTF-8 CSV 批量导入。必需列为 `host,user`，可选列为 `name,port,protocol,group,tags`。单次最多 5,000 条。不要在清单里填写密码。

## 本地构建

从完整仓库的 `Windows` 目录执行。需要 Go 1.26 或更高版本、Node.js 24、npm 和支持 Unicode 的 NSIS 3。确保 `makensis` 在 PATH 中。自定义 NSIS 目录时，将 `NSISDIR` 指向包含 `Include`、`Plugins` 和 `Stubs` 的目录。

```sh
npm ci --ignore-scripts
npm run build
go run ./cmd/package
python3 scripts/verify.py
```

`npm run package` 等价于上述构建和打包两步。首次构建会获取锁定的模块，生成图标和缩略图。安装 EXE、免安装 ZIP 和校验文件位于 `out/`。校验脚本需要 Python 3 及 7-Zip 的 `7z` 或 `7zz`，会检查架构、GUI 子系统、资源、许可证和两个版本的实际文件内容。安装器引导程序使用 NSIS 的 x86 进程，安装的主程序为对应架构的原生 64 位程序。

## 验证

```sh
npm test
go mod verify
go vet ./...
go test ./...
```

下面的命令在 macOS 开发机上启用独立的回环测试服务器、Firefox 无界面测试和 Mac 备份兼容性测试。需要 Swift 工具链。测试只使用临时生成的账号、密钥和证书。

```sh
python3 -m venv out/venv
out/venv/bin/python -m pip install -r ../Tests/Lab/requirements.txt
export XTP_LAB_PY="$PWD/out/venv/bin/python"
(cd .. && swift build -c debug)
bash scripts/mac-fixture.sh
export XTP_MAC_FIXTURES="$PWD/out/mac-fixture"
go test -race -count=3 -timeout=120s ./...
npx playwright install firefox
XTP_BROWSER=firefox npm run test:ui
```

- `internal/core` 覆盖凭据路由、失败回滚、分组迁移、SSH、SFTP、FTP、FTPS、传输取消、标签复制和有界输出队列。
- `tests/layout.test.mjs` 验证 20,000 次可重复的标签移动、拆分、合并与关闭操作。
- `tests/desktop.mjs` 使用正式前端、Wails 桌面运行时脚本和 Go 业务逻辑。测试通过临时回环通道替代原生消息传输和系统对话框，在 macOS 上使用隔离的 Unix 终端。测试服务不会编入 Windows 程序。

## Windows 真机验收

本次构建已完成交叉编译、协议与界面测试、安装包解包核对。以下项目仍需 Windows 设备验证。

- 在对应架构下验证安装、免安装启动、原生文件对话框和三项环境自检。
- 在 PowerShell 和 CMD 中试用中文输入法、复制粘贴、Ctrl+C、中英文路径、窗口缩放及跨显示器 DPI 切换。
- 使用测试服务器确认双击复制、分屏、批量命令和从资源管理器拖入文件。关闭后重新打开，确认保存的会话和设置仍然存在。
- 使用单独的 Windows 测试账号覆盖安装并卸载，确认仅处理程序目录，资料目录保持不变。

项目许可沿用 [MITNC-1.0](../LICENSE)，各第三方组件的许可证随分发包附在 `THIRD-PARTY.txt`。
