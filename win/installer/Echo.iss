; 回响（Echo）Windows 安装包脚本（Inno Setup 6）
; 默认免管理员每用户安装到 {localappdata}\Programs\Echo（支持自定义安装目录与 /ALLUSERS 命令行覆盖），
; 支持静默升级：/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /DIR=<app> /ECHO_AUTORESTART=1

#ifndef AppVersion
  #define AppVersion "0.22.1"
#endif
#ifndef SourceDir
  #define SourceDir "..\dist"
#endif
#ifndef OutputDir
  #define OutputDir "..\dist"
#endif
#ifndef ArchTag
  #define ArchTag "amd64"
#endif

#define DashPos Pos("-", AppVersion)
#if DashPos > 0
  #define NumericVersion Copy(AppVersion, 1, DashPos - 1)
#else
  #define NumericVersion AppVersion
#endif
#define HasChineseISL FileExists(AddBackslash(CompilerPath) + "Languages\ChineseSimplified.isl")

[Setup]
AppId={{D897355C-83D8-4F4C-98CB-CFAAA6EFA2C4}
AppName=回响
AppVersion={#AppVersion}
AppVerName=回响 {#AppVersion}
AppPublisher=CyanExt
AppPublisherURL=https://github.com/cyanext/Echo
AppSupportURL=https://github.com/cyanext/Echo/issues
AppUpdatesURL=https://github.com/cyanext/Echo/releases
VersionInfoVersion={#NumericVersion}.0
VersionInfoProductName=回响
VersionInfoCompany=CyanExt
VersionInfoDescription=回响安装程序

; 默认免管理员安装到 {localappdata}\Programs\Echo，保留 /ALLUSERS 命令行覆盖
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=commandline
DefaultDirName={autopf}\Echo
UsePreviousAppDir=yes
DisableDirPage=no
DefaultGroupName=回响
DisableProgramGroupPage=yes
DisableWelcomePage=yes
DisableReadyPage=yes

#if LowerCase(ArchTag) == "arm64"
ArchitecturesAllowed=arm64
ArchitecturesInstallIn64BitMode=arm64
#elif VER >= 0x06030000
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
#else
ArchitecturesAllowed=x64
ArchitecturesInstallIn64BitMode=x64
#endif

OutputDir={#OutputDir}
OutputBaseFilename=Echo-{#AppVersion}-win-{#ArchTag}-setup
Compression=lzma2/ultra64
SolidCompression=yes
ChangesEnvironment=yes

WizardStyle=modern
WizardSizePercent=100
WizardImageFile=wizard-left.bmp
WizardSmallImageFile=wizard-small.bmp
WizardImageStretch=no
SetupIconFile=..\echo.ico
UninstallDisplayIcon={app}\Echo.exe
UninstallDisplayName=回响

; 禁用默认 Restart Manager 拦截（托盘常驻进程与无窗口子进程易导致等待卡顿），
; 改由下方 PrepareToInstall / InitializeUninstall 主动停止旧进程。
CloseApplications=no
RestartApplications=no

[Languages]
#if HasChineseISL
Name: "zhcn"; MessagesFile: "compiler:Languages\ChineseSimplified.isl"
#else
Name: "zhcn"; MessagesFile: "compiler:Default.isl"
#endif

#if !HasChineseISL
[Messages]
SetupAppTitle=安装
SetupWindowTitle=安装 %1
UninstallAppTitle=卸载
UninstallAppFullTitle=卸载 %1
InformationTitle=提示
ConfirmTitle=确认
ErrorTitle=错误
SetupLdrStartupMessage=即将安装 %1，是否继续？
LdrCannotCreateTemp=无法创建临时文件，安装已中止。
LdrCannotExecTemp=无法在临时目录中执行文件，安装已中止。
HelpTextNote=
LastErrorMessage=%1。%n%n错误 %2：%3
SetupFileMissing=安装目录中缺少文件 %1。请解决该问题或重新获取安装程序。
SetupFileCorrupt=安装文件已损坏，请重新获取安装程序。
SetupFileCorruptOrWrongVer=安装文件已损坏，或与当前版本的安装程序不兼容。请重新获取安装程序。
InvalidParameter=命令行中传入了无效参数：%n%n%1
SetupAlreadyRunning=安装程序已在运行中。
WindowsVersionNotSupported=此程序不支持当前电脑运行的 Windows 版本。
WindowsServicePackRequired=此程序需要 %1 Service Pack %2 或更高版本。
NotOnThisPlatform=此程序无法在 %1 上运行。
OnlyOnThisPlatform=此程序必须在 %1 上运行。
OnlyOnTheseArchitectures=此程序只能安装在以下处理器架构的 Windows 版本上：%n%n%1
WinVersionTooLowError=此程序需要 %1 版本 %2 或更高版本。
WinVersionTooHighError=此程序无法在 %1 版本 %2 或更高版本上安装。
AdminPrivilegesRequired=安装此程序需要以管理员身份登录。
PowerUserPrivilegesRequired=安装此程序需要以管理员或 Power Users 组成员身份登录。
SetupAppRunningError=检测到 %1 正在运行。%n%n请先关闭它的所有实例，再点「确定」继续，或点「取消」退出。
UninstallAppRunningError=检测到 %1 正在运行。%n%n请先关闭它的所有实例，再点「确定」继续，或点「取消」退出。
PrivilegesRequiredOverrideTitle=选择安装模式
PrivilegesRequiredOverrideInstruction=选择安装模式
PrivilegesRequiredOverrideText1=%1 可以为所有用户安装（需要管理员权限），或仅为当前用户安装。
PrivilegesRequiredOverrideText2=%1 可以仅为当前用户安装，或为所有用户安装（需要管理员权限）。
PrivilegesRequiredOverrideAllUsers=为所有用户安装(&A)
PrivilegesRequiredOverrideAllUsersRecommended=为所有用户安装（推荐）(&A)
PrivilegesRequiredOverrideCurrentUser=仅为我安装(&M)
PrivilegesRequiredOverrideCurrentUserRecommended=仅为我安装（推荐）(&M)
ErrorCreatingDir=安装程序无法创建文件夹「%1」
ErrorTooManyFilesInDir=无法在文件夹「%1」中创建文件，因为其中包含的文件过多
ExitSetupTitle=退出安装
ExitSetupMessage=安装尚未完成，如果现在退出，程序将不会被安装。%n%n以后可随时重新运行安装程序以完成安装。%n%n确定要退出安装向导吗？
AboutSetupMenuItem=关于安装程序(&A)...
AboutSetupTitle=关于安装程序
AboutSetupMessage=%1 版本 %2%n%3%n%n%1 主页：%n%4
AboutSetupNote=
TranslatorNote=
ButtonBack=< 上一步(&B)
ButtonNext=下一步(&N) >
ButtonInstall=安装(&I)
ButtonOK=确定
ButtonCancel=取消
ButtonYes=是(&Y)
ButtonYesToAll=全部是(&A)
ButtonNo=否(&N)
ButtonNoToAll=全部否(&O)
ButtonFinish=完成(&F)
ButtonBrowse=浏览(&B)...
ButtonWizardBrowse=浏览(&R)...
ButtonNewFolder=新建文件夹(&M)
SelectLanguageTitle=选择安装语言
SelectLanguageLabel=选择安装过程中使用的语言。
ClickNext=点「下一步」继续，或点「取消」退出。
BeveledLabel=
BrowseDialogTitle=浏览文件夹
BrowseDialogLabel=在下方列表中选择一个文件夹，然后点「确定」。
NewFolderName=新建文件夹
WelcomeLabel1=欢迎使用 [name] 安装向导
WelcomeLabel2=将在你的电脑上安装 [name/ver]。%n%n建议在继续前关闭其他正在运行的应用程序。
WizardPassword=密码
PasswordLabel1=此安装受密码保护。
PasswordLabel3=请输入密码，然后点「下一步」继续（区分大小写）。
PasswordEditLabel=密码(&P)：
IncorrectPassword=输入的密码不正确，请重试。
WizardLicense=许可协议
LicenseLabel=继续前请阅读以下重要信息。
LicenseLabel3=请阅读以下许可协议，必须接受条款才能继续安装。
LicenseAccepted=我同意此协议(&A)
LicenseNotAccepted=我不同意此协议(&D)
WizardInfoBefore=信息
InfoBeforeLabel=继续前请阅读以下重要信息。
InfoBeforeClickLabel=准备好继续安装时，点「下一步」。
WizardInfoAfter=信息
InfoAfterLabel=继续前请阅读以下重要信息。
InfoAfterClickLabel=准备好继续安装时，点「下一步」。
WizardUserInfo=用户信息
UserInfoDesc=请输入你的信息。
UserInfoName=用户名(&U)：
UserInfoOrg=组织(&O)：
UserInfoSerial=序列号(&S)：
UserInfoNameRequired=必须输入用户名。
WizardSelectDir=选择安装位置
SelectDirDesc=你想把 [name] 安装到哪里？
SelectDirLabel3=安装程序将把 [name] 安装到以下文件夹。
SelectDirBrowseLabel=点「安装」开始安装；如需更换文件夹，点「浏览」。
DiskSpaceGBLabel=至少需要 [gb] GB 可用磁盘空间。
DiskSpaceMBLabel=至少需要 [mb] MB 可用磁盘空间。
CannotInstallToNetworkDrive=安装程序无法安装到网络驱动器。
CannotInstallToUNCPath=安装程序无法安装到 UNC 路径。
InvalidPath=必须输入包含盘符的完整路径，例如：%n%nC:\APP%n%n或如下格式的 UNC 路径：%n%n\\server\share
InvalidDrive=所选的驱动器或 UNC 共享不存在或无法访问，请重新选择。
DiskSpaceWarningTitle=磁盘空间不足
DiskSpaceWarning=安装至少需要 %1 KB 可用空间，但所选驱动器仅有 %2 KB 可用。%n%n仍要继续吗？
DirNameTooLong=文件夹名称或路径过长。
InvalidDirName=文件夹名称无效。
BadDirName32=文件夹名称不能包含以下任何字符：%n%n%1
DirExistsTitle=文件夹已存在
DirExists=文件夹：%n%n%1%n%n已存在。仍要安装到此文件夹吗？
DirDoesntExistTitle=文件夹不存在
DirDoesntExist=文件夹：%n%n%1%n%n不存在。要创建该文件夹吗？
WizardSelectComponents=选择组件
SelectComponentsDesc=要安装哪些组件？
SelectComponentsLabel2=勾选要安装的组件，取消勾选不需要的组件，准备好后点「下一步」。
FullInstallation=完全安装
CompactInstallation=精简安装
CustomInstallation=自定义安装
NoUninstallWarningTitle=组件已存在
NoUninstallWarning=检测到电脑上已安装以下组件：%n%n%1%n%n取消勾选这些组件并不会卸载它们。%n%n仍要继续吗？
ComponentSize1=%1 KB
ComponentSize2=%1 MB
ComponentsDiskSpaceGBLabel=当前选择至少需要 [gb] GB 磁盘空间。
ComponentsDiskSpaceMBLabel=当前选择至少需要 [mb] MB 磁盘空间。
WizardSelectTasks=选择附加任务
SelectTasksDesc=要执行哪些附加任务？
SelectTasksLabel2=选择安装 [name] 时要执行的附加任务，然后点「下一步」。
WizardSelectProgramGroup=选择开始菜单文件夹
SelectStartMenuFolderDesc=要在哪里创建程序快捷方式？
SelectStartMenuFolderLabel3=安装程序将在以下开始菜单文件夹中创建快捷方式。
SelectStartMenuFolderBrowseLabel=点「下一步」继续；如需更换文件夹，点「浏览」。
MustEnterGroupName=必须输入文件夹名称。
GroupNameTooLong=文件夹名称或路径过长。
InvalidGroupName=文件夹名称无效。
BadGroupName=文件夹名称不能包含以下任何字符：%n%n%1
NoProgramGroupCheck2=不创建开始菜单文件夹(&D)
WizardReady=准备安装
ReadyLabel1=安装程序已准备好在你的电脑上安装 [name]。
ReadyLabel2a=点「安装」开始安装，或点「上一步」查看或修改设置。
ReadyLabel2b=点「安装」开始安装。
ReadyMemoUserInfo=用户信息：
ReadyMemoDir=安装位置：
ReadyMemoType=安装类型：
ReadyMemoComponents=已选组件：
ReadyMemoGroup=开始菜单文件夹：
ReadyMemoTasks=附加任务：
WizardPreparing=正在准备安装
PreparingDesc=正在准备在你的电脑上安装 [name]。
PreviousInstallNotCompleted=先前某项程序的安装或卸载尚未完成，需要重启电脑以完成操作。%n%n重启电脑后，请重新运行安装程序以完成 [name] 的安装。
CannotContinue=安装无法继续，请点「取消」退出。
ApplicationsFound=以下程序正在占用需要更新的文件，建议允许安装程序自动关闭它们。
ApplicationsFound2=以下程序正在占用需要更新的文件，建议允许安装程序自动关闭它们。安装完成后将尝试重新启动这些程序。
CloseApplications=自动关闭这些应用程序(&A)
DontCloseApplications=不关闭这些应用程序(&D)
ErrorCloseApplications=安装程序未能自动关闭所有应用程序。建议在继续前先手动关闭正在占用文件的程序。
PrepareToInstallNeedsRestart=安装程序必须重启电脑。重启后，请重新运行安装程序以完成 [name] 的安装。%n%n要立即重启电脑吗？
WizardInstalling=正在安装
InstallingLabel=正在安装 [name]，请稍候...
FinishedHeadingLabel=[name] 安装完成
FinishedLabelNoIcons=[name] 已安装到这台电脑。
FinishedLabel=[name] 已安装到这台电脑，可以通过桌面或开始菜单快捷方式启动。
ClickFinish=点「完成」退出安装向导。
FinishedRestartLabel=必须重启电脑才能完成 [name] 的安装。要立即重启吗？
FinishedRestartMessage=必须重启电脑才能完成 [name] 的安装。%n%n要立即重启吗？
ShowReadmeCheck=是，我想查看自述文件
YesRadio=是，立即重启电脑(&Y)
NoRadio=否，稍后再重启电脑(&N)
RunEntryExec=运行 %1
RunEntryShellExec=查看 %1
ChangeDiskTitle=需要下一张磁盘
SelectDiskLabel2=请插入磁盘 %1 并点「确定」。%n%n如果文件位于其他文件夹，请输入正确路径或点「浏览」。
PathLabel=路径(&P)：
FileNotInDir2=在「%2」中找不到文件「%1」。请插入正确的磁盘或选择其他文件夹。
SelectDirectoryLabel=请指定下一张磁盘的位置。
SetupAborted=安装未完成。%n%n请解决问题后重新运行安装程序。
AbortRetryIgnoreSelectAction=选择操作
AbortRetryIgnoreRetry=重试(&T)
AbortRetryIgnoreIgnore=忽略错误并继续(&I)
AbortRetryIgnoreCancel=取消安装
StatusClosingApplications=正在关闭正在运行的程序...
StatusCreateDirs=正在创建文件夹...
StatusExtractFiles=正在解压文件...
StatusCreateIcons=正在创建快捷方式...
StatusCreateIniEntries=正在写入 INI 配置...
StatusCreateRegistryEntries=正在写入注册表项...
StatusRegisterFiles=正在注册文件...
StatusSavingUninstall=正在保存卸载信息...
StatusRunProgram=正在完成安装...
StatusRestartingApplications=正在重新启动程序...
StatusRollback=正在回滚更改...
ErrorInternal2=内部错误：%1
ErrorFunctionFailedNoCode=%1 失败
ErrorFunctionFailed=%1 失败；错误码 %2
ErrorFunctionFailedWithMessage=%1 失败；错误码 %2。%n%3
ErrorExecutingProgram=无法执行文件：%n%1
ErrorRegOpenKey=打开注册表项失败：%n%1\%2
ErrorRegCreateKey=创建注册表项失败：%n%1\%2
ErrorRegWriteKey=写入注册表项失败：%n%1\%2
ErrorIniEntry=在文件「%1」中写入 INI 项失败。
FileAbortRetryIgnoreSkipNotRecommended=跳过此文件（不推荐）(&S)
FileAbortRetryIgnoreIgnoreNotRecommended=忽略错误并继续（不推荐）(&I)
SourceIsCorrupted=源文件已损坏
SourceDoesntExist=源文件「%1」不存在
ExistingFileReadOnly2=现有文件被标记为只读，无法替换。
ExistingFileReadOnlyRetry=移除只读属性并重试(&R)
ExistingFileReadOnlyKeepExisting=保留现有文件(&K)
ErrorReadingExistingDest=读取现有文件时出错：
ErrorChangingAttr=修改现有文件属性时出错：
ErrorCreatingTemp=在目标文件夹创建文件时出错：
ErrorReadingSource=读取源文件时出错：
ErrorCopying=复制文件时出错：
ErrorReplacingExistingFile=替换现有文件时出错：
ErrorRestartReplace=重启后替换失败：
ErrorRenamingTemp=在目标文件夹重命名文件时出错：
ErrorRegisterServer=无法注册 DLL/OCX：%1
ErrorRegSvr32Failed=RegSvr32 失败，退出码 %1
ErrorRegisterTypeLib=无法注册类型库：%1
UninstallDisplayNameMark=%1 (%2)
UninstallDisplayNameMarks=%1 (%2, %3)
UninstallDisplayNameMark32Bit=32 位
UninstallDisplayNameMark64Bit=64 位
UninstallDisplayNameMarkAllUsers=所有用户
UninstallDisplayNameMarkCurrentUser=当前用户
ErrorOpeningReadme=打开自述文件时出错。
ErrorRestartingComputer=安装程序无法自动重启电脑，请手动重启。
UninstallNotFound=文件「%1」不存在，无法卸载。
UninstallOpenError=无法打开文件「%1」，无法卸载。
UninstallUnsupportedVer=此卸载程序无法识别卸载日志文件「%1」的格式，无法卸载。
UninstallUnknownEntry=卸载日志中遇到未知条目（%1）。
ConfirmUninstall=确定要彻底卸载 %1 及其全部组件吗？
UninstallOnlyOnWin64=此安装只能在 64 位 Windows 上卸载。
OnlyAdminCanUninstall=此安装只能由具有管理员权限的用户卸载。
UninstallStatusLabel=正在卸载 %1，请稍候...
UninstalledAll=%1 已从这台电脑移除。
UninstalledMost=%1 卸载完成。%n%n部分残留项目未能自动移除，你可以手动删除。
UninstalledAndNeedsRestart=必须重启电脑才能完成 %1 的卸载。%n%n要立即重启吗？
UninstallDataCorrupted=文件「%1」已损坏，无法卸载。
ConfirmDeleteSharedFileTitle=移除共享文件？
ConfirmDeleteSharedFile2=系统提示以下共享文件已不再被任何程序使用，是否让卸载程序移除此共享文件？%n%n如果仍有程序在使用它，移除后可能导致这些程序无法正常运行。若不确定，请选择「否」，保留该文件不会造成任何损害。
SharedFileNameLabel=文件名：
SharedFileLocationLabel=位置：
WizardUninstalling=卸载状态
StatusUninstalling=正在卸载 %1...
ShutdownBlockReasonInstallingApp=正在安装 %1。
ShutdownBlockReasonUninstallingApp=正在卸载 %1。
#if VER >= 0x06010000
DownloadingLabel=正在下载附加文件...
ButtonStopDownload=停止下载(&S)
StopDownload=确定要停止下载吗？
ErrorDownloadAborted=下载已中止
ErrorDownloadFailed=下载失败：%1 %2
ErrorDownloadSizeFailed=获取文件大小失败：%1 %2
ErrorFileHash1=文件校验失败：%1
ErrorFileHash2=文件校验和不匹配：期望 %1，实际 %2
ErrorProgress=进度无效：%1 / %2
ErrorFileSize=文件大小无效：%1 / %2
FileExistsSelectAction=选择操作
FileExists2=文件已存在。
FileExistsOverwriteExisting=覆盖现有文件(&O)
FileExistsKeepExisting=保留现有文件(&K)
FileExistsOverwriteOrKeepAll=对后续冲突执行相同操作(&D)
ExistingFileNewerSelectAction=选择操作
ExistingFileNewer2=现有文件比即将安装的文件更新。
ExistingFileNewerOverwriteExisting=覆盖现有文件(&O)
ExistingFileNewerKeepExisting=保留现有文件（推荐）(&K)
ExistingFileNewerOverwriteOrKeepAll=对后续冲突执行相同操作(&D)
#endif
#endif

[CustomMessages]
zhcn.CreateDesktopIcon=创建桌面快捷方式
zhcn.LaunchEcho=立即启动回响
zhcn.WebView2Missing=检测到当前系统尚未安装 Microsoft Edge WebView2 运行时。%n%n回响桌面端依赖 WebView2 呈现界面（Windows 11 默认已自带，Windows 10 部分旧版需单独安装）。%n%n是否立即打开微软官方下载页获取 WebView2 运行时？%n（选「否」也可继续完成安装，稍后再补装）

[Files]
Source: "{#SourceDir}\Echo.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#SourceDir}\bin\echo.exe"; DestDir: "{app}\bin"; Flags: ignoreversion
Source: "{#SourceDir}\bin\ech.cmd"; DestDir: "{app}\bin"; Flags: ignoreversion
Source: "{#SourceDir}\bin\ech"; DestDir: "{app}\bin"; Flags: ignoreversion

[Icons]
Name: "{autoprograms}\回响"; Filename: "{app}\Echo.exe"; IconFilename: "{app}\Echo.exe"; IconIndex: 0
Name: "{autodesktop}\回响"; Filename: "{app}\Echo.exe"; IconFilename: "{app}\Echo.exe"; IconIndex: 0; Check: ShouldCreateDesktopIcon

[Run]
Filename: "{app}\Echo.exe"; Description: "{cm:LaunchEcho}"; Flags: nowait postinstall skipifsilent
; 静默更新传入 /ECHO_AUTORESTART=1 时以普通用户上下文重启 Echo.exe
Filename: "{app}\Echo.exe"; Flags: nowait postinstall skipifnotsilent runasoriginaluser; Check: ShouldAutoRestartAfterSilentInstall

[Code]
const
  WebView2RegKey32 = 'SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}';
  WebView2RegKey64 = 'SOFTWARE\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}';
  WebView2UserKey  = 'Software\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}';
  WebView2DownloadURL = 'https://go.microsoft.com/fwlink/p/?LinkId=2124703';

var
  DesktopIconCheck: TNewCheckBox;

function ShouldCreateDesktopIcon(): Boolean;
begin
  if DesktopIconCheck <> nil then
    Result := DesktopIconCheck.Checked
  else
    Result := True;
end;

function ShouldAutoRestartAfterSilentInstall(): Boolean;
var
  Flag: string;
begin
  Flag := Trim(ExpandConstant('{param:ECHO_AUTORESTART|0}'));
  Result := WizardSilent and ((Flag = '1') or (CompareText(Flag, 'true') = 0));
end;

procedure InitializeWizard();
begin
  DesktopIconCheck := TNewCheckBox.Create(WizardForm);
  DesktopIconCheck.Parent := WizardForm.DirEdit.Parent;
  DesktopIconCheck.Left := WizardForm.DirEdit.Left;
  DesktopIconCheck.Top := WizardForm.DirEdit.Top + WizardForm.DirEdit.Height + ScaleY(14);
  DesktopIconCheck.Width := WizardForm.DirEdit.Width;
  DesktopIconCheck.Height := ScaleY(20);
  DesktopIconCheck.Caption := CustomMessage('CreateDesktopIcon');
  DesktopIconCheck.Checked := True;
end;

function HasValidWebView2Version(RootKey: Integer; const SubKey: string): Boolean;
var
  Ver: string;
begin
  Result := False;
  if RegQueryStringValue(RootKey, SubKey, 'pv', Ver) then
  begin
    Ver := Trim(Ver);
    Result := (Ver <> '') and (Ver <> '0.0.0.0');
  end;
end;

function IsWebView2Installed(): Boolean;
begin
  Result :=
    HasValidWebView2Version(HKLM, WebView2RegKey32) or
    HasValidWebView2Version(HKLM, WebView2RegKey64) or
    HasValidWebView2Version(HKLM32, WebView2RegKey64) or
    HasValidWebView2Version(HKCU, WebView2UserKey);
end;

function InitializeSetup(): Boolean;
var
  ErrCode: Integer;
begin
  Result := True;
  if (not WizardSilent) and (not IsWebView2Installed()) then
  begin
    if MsgBox(CustomMessage('WebView2Missing'), mbConfirmation, MB_YESNO) = IDYES then
      ShellExec('open', WebView2DownloadURL, '', '', SW_SHOWNORMAL, ewNoWait, ErrCode);
  end;
end;

function NormalizeDir(const S: string): string;
begin
  Result := Trim(S);
  while (Length(Result) > 3) and (Result[Length(Result)] = '\') do
    Delete(Result, Length(Result), 1);
end;

procedure EnvPathLocation(var RootKey: Integer; var SubKey: string);
begin
  if IsAdminInstallMode then
  begin
    RootKey := HKLM;
    SubKey := 'SYSTEM\CurrentControlSet\Control\Session Manager\Environment';
  end
  else
  begin
    RootKey := HKCU;
    SubKey := 'Environment';
  end;
end;

procedure AddDirToPath(const TargetDir: string);
var
  RootKey: Integer;
  SubKey, CurPath, Rest, Entry, NormTarget, NewPath: string;
  P: Integer;
  Found: Boolean;
begin
  NormTarget := NormalizeDir(TargetDir);
  if NormTarget = '' then
    Exit;

  EnvPathLocation(RootKey, SubKey);
  CurPath := '';
  RegQueryStringValue(RootKey, SubKey, 'Path', CurPath);

  Found := False;
  Rest := CurPath;
  while Rest <> '' do
  begin
    P := Pos(';', Rest);
    if P > 0 then
    begin
      Entry := Copy(Rest, 1, P - 1);
      Delete(Rest, 1, P);
    end
    else
    begin
      Entry := Rest;
      Rest := '';
    end;
    if CompareText(NormalizeDir(Entry), NormTarget) = 0 then
    begin
      Found := True;
      Break;
    end;
  end;

  if Found then
    Exit;

  NewPath := Trim(CurPath);
  if (NewPath <> '') and (NewPath[Length(NewPath)] <> ';') then
    NewPath := NewPath + ';';
  NewPath := NewPath + NormTarget;

  RegWriteExpandStringValue(RootKey, SubKey, 'Path', NewPath);
end;

procedure RemoveDirFromPath(const TargetDir: string);
var
  RootKey: Integer;
  SubKey, CurPath, Rest, Entry, NormTarget, NewPath: string;
  P: Integer;
  Changed: Boolean;
begin
  NormTarget := NormalizeDir(TargetDir);
  if NormTarget = '' then
    Exit;

  EnvPathLocation(RootKey, SubKey);
  CurPath := '';
  if not RegQueryStringValue(RootKey, SubKey, 'Path', CurPath) then
    Exit;

  Changed := False;
  NewPath := '';
  Rest := CurPath;
  while Rest <> '' do
  begin
    P := Pos(';', Rest);
    if P > 0 then
    begin
      Entry := Copy(Rest, 1, P - 1);
      Delete(Rest, 1, P);
    end
    else
    begin
      Entry := Rest;
      Rest := '';
    end;

    if Trim(Entry) = '' then
      Continue;

    if CompareText(NormalizeDir(Entry), NormTarget) = 0 then
    begin
      Changed := True;
      Continue;
    end;

    if NewPath <> '' then
      NewPath := NewPath + ';';
    NewPath := NewPath + Entry;
  end;

  if Changed then
    RegWriteExpandStringValue(RootKey, SubKey, 'Path', NewPath);
end;

procedure StopRunningEcho();
var
  ResultCode: Integer;
begin
  // 结束托盘常驻的 Echo.exe 与无窗口后端 bin\echo.exe，避免覆盖安装或卸载时文件被占锁
  Exec(ExpandConstant('{sys}\taskkill.exe'), '/F /IM Echo.exe /T', '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
  Exec(ExpandConstant('{sys}\taskkill.exe'), '/F /IM echo.exe /T', '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
  Sleep(400);
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  StopRunningEcho();
  Result := '';
end;

function InitializeUninstall(): Boolean;
begin
  StopRunningEcho();
  Result := True;
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if CurStep = ssPostInstall then
    AddDirToPath(ExpandConstant('{app}\bin'));
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  if CurUninstallStep = usPostUninstall then
  begin
    RemoveDirFromPath(ExpandConstant('{app}\bin'));
    RegDeleteValue(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Run', 'Echo');
  end;
end;
