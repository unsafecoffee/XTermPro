XTerm Pro 2.0.0-preview.2 · Windows 预览版

本预览版面向 64 位 Windows 10 1809 及以上版本和 Windows 11，还需要 Windows 真机验证。优先使用已更新的 Windows 11。Intel 或 AMD 电脑选择 x64，ARM 电脑选择 arm64。
应用需要 Microsoft Edge WebView2 Runtime。若系统未安装，请使用 Microsoft 官方页面提供的 Evergreen 运行时。
https://developer.microsoft.com/microsoft-edge/webview2/

建议先试这三步
1. 打开「设置 → 关于 → 开始自检」。程序会用临时资料检查 WebView2、Windows 数据保护、保存后重读会话和密码、CMD，以及 Windows PowerShell 中文输出。自检不连接服务器。需要反馈时可点「复制自检结果」。
2. 回到终端，新建两个本地标签，拖到左右分屏，分别输入中文，关闭一边，确认另一边自动填满。
3. 在底部命令栏分别发送 echo test1 和 echo test2，输入 echo 再按 PageUp，依次查看 test2 和 test1。按 Esc 恢复原稿。

开始使用
1. 安装版双击 setup.exe，安装到当前用户目录。免安装版请先完整解压，双击 XTerm Pro.exe。两种方式共用本机资料。
2. 点击「本地终端」打开 Windows PowerShell，可通过旁边的小箭头选择 CMD 或已安装的 PowerShell 7。
3. Ctrl + L 聚焦快速连接，输入 user@example.org:22，或点「新建会话」保存服务器。首次连接时请核对 SSH 指纹。
4. 选中文字会自动复制，鼠标右键粘贴，Ctrl + 滚轮改变字号，Ctrl + 0 还原。双击 SSH 标签会复用连接，并尝试进入同一目录。
5. 把标签拖到窗格边缘可分屏，拖到中心合并，拖到标签栏可排序。关闭最后一个标签时相邻窗格自动补位。
6. 打开「传输」可在已连接的 SSH 上使用 SFTP，也可新建 FTP 或显式 FTPS 会话。把文件拖入 SSH 终端时会尝试定位当前目录，请在确认框核对目标主机和路径。明文 FTP 会暴露登录内容。文件同名时请先改名。
7. 服务器清单支持 UTF-8 CSV。首行使用 name,host,port,user,protocol,group,tags 。密码、私钥及凭据关联不会导入或导出。
8. 按 Ctrl + , 打开设置。「完成」保存，右上角 × 取消。背景支持 28 款内置选项和本机 PNG、JPEG。
9. Ctrl + Shift + E 聚焦底部命令栏。PageUp 和 PageDown 按光标前的内容找历史，↑ ↓ 逐条浏览。历史只保存在本次运行的内存中，关闭全部标签后清空。希望跳过某条记录时在最前面加空格。普通终端区域的 PageUp 和 PageDown 交给当前 Shell 或编辑器，Shift + PageUp 和 Shift + PageDown 翻阅屏幕输出。
10. 若窗口打不开，可在程序目录的命令提示符中运行 "XTerm Pro.exe" --self-test 查看环境检查结果。

Windows 之间备份和恢复
在「设置 → 备份与恢复」创建 .xtpw 文件，输入至少 8 个字符的独立密码。请妥善保管密码，遗失后无法恢复。文件包含已保存的会话、公共凭据及关联、偏好设置、快捷命令和当前背景。默认不包含登录密码，需要时可主动勾选。私钥、主机指纹、日志与命令历史始终排除。请确认快捷命令中没有不想随文件带走的文字。
在目标电脑点「选择备份」，输入密码后核对预览。重复会话会跳过，已有密码不会被替换。同名公共凭据不会自动关联到新会话。可单独选择还原偏好设置，空资料库还可选择启用默认凭据和 IP 匹配规则。「确认合并」立即生效，之后关闭设置不会撤销此次合并。未确认的预览将在选取文件 5 分钟后过期。

从 Mac 迁移会话
在 Mac 版「设置 → 备份与恢复」中勾选「会话、资产与工作区」「分组」「收藏与最近连接」，建议使用独立的备份密码。将 .xtp 文件安全传送到 Windows，在「全部会话」旁点「…」，选择「导入 Mac 会话 (.xtp)」。核对预览后选择「合并到本机」。请妥善保管包含服务器地址的备份文件。
只导入会话名称、主机、协议、端口、用户名、分组、标签与收藏。缺失的用户名可批量补充，留空会跳过对应会话。已有的同地址、端口、协议和用户名组合会保留。密码、私钥、指纹和公共凭据关联需在 Windows 上单独设置。原 Mac 的设备恢复点不能用于迁移。

本地数据
资料目录为 %LOCALAPPDATA%\XTerm Pro，程序位于 %LOCALAPPDATA%\Programs\XTerm Pro。安装、覆盖新版或卸载程序均保留资料目录。会话和密码由当前 Windows 用户的 DPAPI 保护，不应把 profiles.dat 当作跨电脑备份。自定义图片副本保存在本机。终端日志取自当前会话滚动缓冲区，只有主动导出时才保存成可读文本。

此版本提供 Windows 核心工作流。macOS 的完整备份恢复、日志回放、端口转发及自动更新尚未迁移。Windows 版暂未进行 Authenticode 代码签名。请核对来源和 SHA-256 值，遵循设备的安全策略。

https://github.com/unsafecoffee/XTermPro
项目许可见 LICENSE.txt，第三方声明见 THIRD-PARTY.txt。
