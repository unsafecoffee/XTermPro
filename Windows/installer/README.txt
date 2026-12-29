XTerm Pro 2.0 · Windows 预览版

本预览版面向 64 位 Windows 10 1809 及以上版本和 Windows 11，还需要 Windows 真机验证。优先使用已更新的 Windows 11。Intel 或 AMD 电脑选择 x64，ARM 电脑选择 arm64。
应用需要 Microsoft Edge WebView2 Runtime。若系统未安装，请使用 Microsoft 官方页面提供的 Evergreen 运行时。
https://developer.microsoft.com/microsoft-edge/webview2/

开始使用
1. 安装版双击 setup.exe，安装到当前用户目录。免安装版请先完整解压，双击 XTerm Pro.exe。两种方式共用本机资料。
2. 点击「本地终端」打开 Windows PowerShell，可通过旁边的小箭头选择 CMD 或已安装的 PowerShell 7。
3. Ctrl + L 聚焦快速连接，输入 user@example.org:22，或点「新建会话」保存服务器。首次连接时请核对 SSH 指纹。
4. 选中文字会自动复制，鼠标右键粘贴，Ctrl + 滚轮改变字号，Ctrl + 0 还原。双击 SSH 标签会复用连接，并尝试进入同一目录。
5. 把标签拖到窗格边缘可分屏，拖到中心合并，拖到标签栏可排序。关闭最后一个标签时相邻窗格自动补位。
6. 打开「传输」可在已连接的 SSH 上使用 SFTP，也可新建 FTP 或显式 FTPS 会话。把文件拖入 SSH 终端时会尝试定位当前目录，请在确认框核对目标主机和路径。明文 FTP 会暴露登录内容。文件同名时请先改名。
7. 服务器清单支持 UTF-8 CSV。首行使用 name,host,port,user,protocol,group,tags 。密码、私钥及凭据关联不会导入或导出。
8. 按 Ctrl + , 打开设置。「完成」保存，右上角 × 取消。背景支持 28 款内置选项和本机 PNG、JPEG。
9. 在「设置 → 关于」点「开始自检」，或在程序目录的命令提示符中运行 "XTerm Pro.exe" --self-test 。自检使用测试数据，检查 WebView2、Windows DPAPI 和本地 CMD 终端，不连接服务器。

从 Mac 迁移会话
在 Mac 版「设置 → 备份与恢复」中勾选「会话、资产与工作区」「分组」「收藏与最近连接」，建议使用独立的备份密码。将 .xtp 文件安全传送到 Windows，在「全部会话」旁点「…」，选择「导入 Mac 会话 (.xtp)」。核对预览后选择「合并到本机」。请妥善保管包含服务器地址的备份文件。
只导入会话名称、主机、协议、端口、用户名、分组、标签与收藏。缺失的用户名可批量补充，留空会跳过对应会话。已有的同地址、端口、协议和用户名组合会保留。密码、私钥、指纹和公共凭据关联需在 Windows 上单独设置。原 Mac 的设备恢复点不能用于迁移。

本地数据
资料目录为 %LOCALAPPDATA%\XTerm Pro，程序位于 %LOCALAPPDATA%\Programs\XTerm Pro。安装、覆盖新版或卸载程序均保留资料目录。会话和密码由当前 Windows 用户的 DPAPI 保护，不应把 profiles.dat 当作跨电脑备份。自定义图片副本保存在本机。终端日志取自当前会话滚动缓冲区，只有主动导出时才保存成可读文本。

此版本提供 Windows 核心工作流。macOS 的完整备份恢复、日志回放、端口转发及自动更新尚未迁移。Windows 版暂未进行 Authenticode 代码签名。请核对来源和 SHA-256 值，遵循设备的安全策略。

https://github.com/unsafecoffee/XTermPro
项目许可见 LICENSE.txt，第三方声明见 THIRD-PARTY.txt。
