Unicode True
ManifestDPIAware True
RequestExecutionLevel user
SetCompressor /SOLID lzma
SetCompressorDictSize 16
Name "XTerm Pro ${VER}"
OutFile "..\out\XTerm-Pro-${VER}-windows-${CPU}-setup.exe"
InstallDir "$LOCALAPPDATA\Programs\XTerm Pro"
BrandingText "XTerm Pro  ·  ${VER}  ·  ${CPU}"
VIProductVersion "2.0.0.5"
VIAddVersionKey "ProductName" "XTerm Pro"
VIAddVersionKey "ProductVersion" "${VER}"
VIAddVersionKey "FileDescription" "XTerm Pro Setup"
VIAddVersionKey "FileVersion" "${VER}"
VIAddVersionKey "LegalCopyright" "Copyright © 2026 unsafecoffee"

!include "MUI2.nsh"
!include "LogicLib.nsh"
!include "WinVer.nsh"
!include "x64.nsh"
!define ARP "Software\Microsoft\Windows\CurrentVersion\Uninstall\XTermPro"
!define MUI_ICON "..\out\XTermPro.ico"
!define MUI_UNICON "..\out\XTermPro.ico"
!define MUI_ABORTWARNING
!define MUI_WELCOMEPAGE_TITLE "安装 XTerm Pro"
!define MUI_WELCOMEPAGE_TEXT "Windows ${CPU}  ·  ${VER}$\r$\n$\r$\n为当前用户安装，程序将放在以下位置。$\r$\n$LOCALAPPDATA\Programs\XTerm Pro$\r$\n$\r$\n升级和卸载均保留会话、凭据及偏好设置。安装前请先保存工作并退出正在运行的 XTerm Pro。"
!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_INSTFILES
!define MUI_FINISHPAGE_RUN "$INSTDIR\XTerm Pro.exe"
!define MUI_FINISHPAGE_RUN_TEXT "启动 XTerm Pro"
!define MUI_FINISHPAGE_SHOWREADME ""
!define MUI_FINISHPAGE_SHOWREADME_TEXT "创建桌面快捷方式"
!define MUI_FINISHPAGE_SHOWREADME_FUNCTION MakeDesktopShortcut
!define MUI_FINISHPAGE_SHOWREADME_NOTCHECKED
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "SimpChinese"

Function .onInit
  SetShellVarContext current
  StrCpy $INSTDIR "$LOCALAPPDATA\Programs\XTerm Pro"
  ${IfNot} ${AtLeastBuild} 17763
    MessageBox MB_ICONSTOP "请使用 Windows 10 1809 或更高版本。"
    Abort
  ${EndIf}
!if "${CPU}" == "arm64"
  ${IfNot} ${IsNativeARM64}
    MessageBox MB_ICONSTOP "该安装包适用于 Windows ARM64。Intel 和 AMD 电脑请选择 x64 版。"
    Abort
  ${EndIf}
!else
  ${IfNot} ${IsNativeAMD64}
    MessageBox MB_ICONSTOP "该安装包适用于 Windows x64。ARM 电脑请选择 ARM64 版。"
    Abort
  ${EndIf}
!endif
  SetRegView 64
FunctionEnd

Function MakeDesktopShortcut
  IfFileExists "$DESKTOP\XTerm Pro.lnk" done
  ClearErrors
  CreateShortCut "$DESKTOP\XTerm Pro.lnk" "$INSTDIR\XTerm Pro.exe"
  IfErrors done
  WriteRegDWORD HKCU "${ARP}" "DesktopShortcut" 1
  done:
FunctionEnd

!macro RequireClosed
  again:
  FindWindow $0 "XTermProDesktop"
  StrCmp $0 0 0 busy
  FindWindow $0 "XTermProTerminalView"
  StrCmp $0 0 closed
  busy:
  MessageBox MB_RETRYCANCEL|MB_ICONEXCLAMATION "请先退出 XTerm Pro，避免中断会话和文件传输。" IDRETRY again
  Abort
  closed:
!macroend

Section
  !insertmacro RequireClosed
  SetOutPath "$INSTDIR"
  ; Stage the binary before touching an existing installation.
  SetOverwrite on
  ClearErrors
  File "/oname=XTerm Pro.new" "..\out\pkg-${CPU}\XTerm Pro.exe"
  IfErrors failed
  IfFileExists "$INSTDIR\XTerm Pro.exe" 0 install
  Delete "$INSTDIR\XTerm Pro.prev"
  ClearErrors
  Rename "$INSTDIR\XTerm Pro.exe" "$INSTDIR\XTerm Pro.prev"
  IfErrors failed
  install:
  ClearErrors
  Rename "$INSTDIR\XTerm Pro.new" "$INSTDIR\XTerm Pro.exe"
  IfErrors rollback
  Delete "$INSTDIR\XTerm Pro.prev"
  File "..\out\pkg-${CPU}\LICENSE.txt"
  File "..\out\pkg-${CPU}\THIRD-PARTY.txt"
  File "..\out\pkg-${CPU}\README.txt"
  WriteUninstaller "$INSTDIR\Uninstall.exe"
  CreateShortCut "$SMPROGRAMS\XTerm Pro.lnk" "$INSTDIR\XTerm Pro.exe"
  WriteRegStr HKCU "${ARP}" "DisplayName" "XTerm Pro"
  WriteRegStr HKCU "${ARP}" "DisplayIcon" "$INSTDIR\XTerm Pro.exe"
  WriteRegStr HKCU "${ARP}" "DisplayVersion" "${VER}"
  WriteRegStr HKCU "${ARP}" "Publisher" "unsafecoffee"
  WriteRegStr HKCU "${ARP}" "InstallLocation" "$INSTDIR"
  WriteRegStr HKCU "${ARP}" "UninstallString" '"$INSTDIR\Uninstall.exe"'
  WriteRegDWORD HKCU "${ARP}" "NoModify" 1
  WriteRegDWORD HKCU "${ARP}" "NoRepair" 1
  Goto finished
  rollback:
  Rename "$INSTDIR\XTerm Pro.prev" "$INSTDIR\XTerm Pro.exe"
  failed:
  Delete "$INSTDIR\XTerm Pro.new"
  MessageBox MB_ICONSTOP "无法替换程序文件，请关闭 XTerm Pro 并检查磁盘空间。"
  Abort
  finished:
SectionEnd

Section "Uninstall"
  SetShellVarContext current
  SetRegView 64
  !insertmacro RequireClosed
  ClearErrors
  Delete "$INSTDIR\XTerm Pro.exe"
  IfErrors locked
  Delete "$SMPROGRAMS\XTerm Pro.lnk"
  ReadRegDWORD $1 HKCU "${ARP}" "DesktopShortcut"
  ${If} $1 == 1
    Delete "$DESKTOP\XTerm Pro.lnk"
  ${EndIf}
  Delete "$INSTDIR\LICENSE.txt"
  Delete "$INSTDIR\THIRD-PARTY.txt"
  Delete "$INSTDIR\README.txt"
  DeleteRegKey HKCU "${ARP}"
  Delete "$INSTDIR\Uninstall.exe"
  RMDir "$INSTDIR"
  Goto done
  locked:
  MessageBox MB_ICONSTOP "请关闭 XTerm Pro 后重试。"
  Abort
  done:
SectionEnd
