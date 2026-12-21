; ============================================================================
; BveResourceBridge — Inno Setup installer script
;
; Design (contract):
;   - Single custom wizard page "インストールの準備ができました" carrying:
;       detection status (BVE 5.8 / BveEX), manual path fields with browse
;       (BVE location, BveEX location), enable checkbox, license link.
;       The standard dir page (先) provides the editable install location.
;   - ALL decision logic lives in tools\BveBridgeCore.ps1 / bridgeops.ps1 —
;     the SAME code the isolated dummy tests exercise. This script only does
;     UI, extraction, and calling bridgeops.
;   - Normally per-user (PrivilegesRequired=lowest). No elevation requested.
;   - CloseApplications=no / RestartApplications=no: never force-quit BVE or
;     other apps; instead install/update/remove are BLOCKED while BVE runs.
;   - Only our own files are placed/removed. BveEX shared Extensions dir gets
;     exactly ONE managed DLL; foreign same-name files abort (never overwritten).
;   - Install failure rolls back everything this run created (journaled in PS).
;   - Uninstall from Windows「インストールされているアプリ」(production) or the
;     uninstaller; removal is manifest-driven + hash-checked (user-modified
;     files are protected). Config/logs keep-vs-delete is asked explicitly.
;
; Requires: Inno Setup 6.6+ (WizardStyle dynamic). Built by
; scripts\build-installer.ps1 from a staging/ tree assembled from the
; assemble-package output. Legal texts come ONLY from the bundled licenses\
; directory; licenses-list.txt is generated at build time and is the single
; source of truth for the license file set.
; ============================================================================

#define AppName "BVE ResourceBridge"
#define AppVersion "1.0.1-beta"
#define AppPublisherName "bellpepper0606"
#define AppCopyright "Copyright © 2026 bellpepper0606"
#define AppIdProd "23416015-689D-46A8-B7D0-16575C807D57"
#ifdef TestBuild
  ; The TestBuild must NEVER reuse the production AppId (no
  ; sharing/upgrade collision with a real install).
  #define AppId AppIdProd + "-TestBuild"
#else
  #define AppId AppIdProd
#endif

; --- DPI test gating: the DPI auto-exit code below is
;     TEST-ONLY and must NEVER be compiled into a production build. /DDpiTest is
;     therefore ONLY valid together with /DTestBuild; compiling with /DDpiTest
;     alone FAILS the compile right here (fail-closed guard). ---
#ifdef DpiTest
  #ifndef TestBuild
    #error DpiTest requires /DTestBuild: DPI test code must never be in a production build.
  #endif
#endif

[Setup]
AppId={#AppId}
AppName={#AppName}
AppVersion={#AppVersion}
AppVerName={#AppName} {#AppVersion}
; --- release metadata (public 1.0.1-beta candidate) ---
AppPublisher={#AppPublisherName}
VersionInfoCompany={#AppPublisherName}
VersionInfoCopyright={#AppCopyright}
VersionInfoProductName={#AppName}
VersionInfoDescription=BVE ResourceBridge セットアップ
VersionInfoVersion=1.0.1.0
VersionInfoTextVersion=1.0.1-beta
DefaultDirName={localappdata}\Programs\BveResourceBridge
DisableProgramGroupPage=yes
DisableWelcomePage=yes
; The default install location is FIXED - show ONLY the
; custom page (detection status + enable choice) with an "Install" button. No
; dir page, no ready page, no finished page, so a normal run is a single page.
DisableDirPage=yes
DisableReadyPage=yes
DisableFinishedPage=yes
WizardStyle=modern dynamic windows11
PrivilegesRequired=lowest
CloseApplications=no
RestartApplications=no
ShowLanguageDialog=no
UninstallDisplayName={#AppName}
Compression=lzma2
SolidCompression=yes
; --- output routing (candidate/ holds the DISTRIBUTION production EXE only;
; --- the Test build goes to output/ i.e. OUTSIDE candidate/) ---
#ifdef TestBuild
OutputDir=output
#ifdef DpiTest
OutputBaseFilename=BVE-ResourceBridge-1.0.1-beta-Setup-Test-Dpi
#else
OutputBaseFilename=BVE-ResourceBridge-1.0.1-beta-Setup-Test
#endif
CreateUninstallRegKey=no
#else
OutputDir=candidate
OutputBaseFilename=BVE-ResourceBridge-1.0.1-beta-Setup
CreateUninstallRegKey=yes
#endif

[Languages]
Name: ja; MessagesFile: "languages\Japanese.isl"

; ---------------------------------------------------------------------------
; Files. EVERY file is embedded for on-demand extraction to {tmp} only —
; Inno itself installs NOTHING under {app} during its file phase. The PS
; engine (bridgeops) performs ALL placement (payload, extension, tools,
; licenses, config) from {tmp} with journaling, inside PrepareToInstall.
; Consequence: there is no "late Inno file-install" step that could fail
; after PrepareToInstall succeeded — recovery is therefore complete:
;   - bridgeops failure mid-apply  -> journal rollback of this run's files
;   - bridgeops pre-check failure  -> nothing touched
;   - uninstaller (manifest-driven, hash-checked) removes everything later.
; The uninstaller itself (unins000.*) is still created by the engine in {app}.
; ---------------------------------------------------------------------------
[Files]
; --- staging (payload layout contents at root + extension dll) ---
Source: "staging\package.txt"; DestDir: "{tmp}"; Flags: ignoreversion
Source: "staging\BveResourceBridge.x86.dll"; DestDir: "{tmp}"; Flags: ignoreversion
Source: "staging\.trex\NvRemixBridge.exe"; DestDir: "{tmp}"; Flags: ignoreversion
Source: "staging\.trex\bridge.conf"; DestDir: "{tmp}"; Flags: ignoreversion
Source: "staging\extension\BveResourceBridge.Extension.dll"; DestDir: "{tmp}"; Flags: ignoreversion
; --- runtime helpers (copied by bridgeops into {app}\tools; the uninstaller
;     uses these stored copies because {tmp} no longer exists then) ---
Source: "bin\bridgeops.ps1"; DestDir: "{tmp}"; Flags: ignoreversion
Source: "lib\BveBridgeCore.ps1"; DestDir: "{tmp}"; Flags: ignoreversion
; --- Bundled licenses: the legal bundle (licenses\)
;     is the SOLE source of truth; file count is VARIABLE (flat layout). The build
;     generates licenses-list.txt (rel path + sha256 per file) at the installer
;     root; the Core module consumes that SAME list for placement / ownership /
;     removal / recovery / allow-list so every side agrees on the exact file set.
;     Index BUNDLE-LICENSES.txt is opened via ShellExec (current method kept). ---
Source: "licenses\*"; DestDir: "{tmp}"; Flags: ignoreversion
Source: "licenses-list.txt"; DestDir: "{tmp}"; Flags: ignoreversion

[Code]
var
  BridgePage: TWizardPage;
  MemoStatus: TNewMemo;
  EditBve: TNewEdit;
  EditBveEx: TNewEdit;
  BtnBve: TNewButton;
  BtnBveEx: TNewButton;
  BtnLicense: TNewButton;
  ChkEnable: TNewCheckBox;
  GlobalEnableBridge: Boolean;
  SilentMode: Boolean;
  BridgeOut: String;
  EnvBveExOverride: String;
  EnvBveOverride: String;
  EnvStateOverride: String;
  DetBveFound: Boolean;
  DetBveDirStr: String;
  DetBveVersionStr: String;
  DetBveVerified: Boolean;
  DetBveExFound: Boolean;
  DetBveExRootStr: String;
  DetBveExVersionStr: String;
  DetMsgLines: String;
  DetWarnLines: String;
  UnkeepConfig: Boolean;
  UnkeepLogs: Boolean;
  BridgeAttemptToken: String;
  BridgeInstallSucceeded: Boolean;

#ifdef DpiTest
{ DPI test-only Win32 imports: a short wait so the external
  capture harness can PrintWindow the raw wizard surface, then a posted WM_CLOSE
  so the window stays short-lived + automatic. Compiled ONLY together with
  /DTestBuild — the production build never contains these (see the fail-closed
  guard near the top). PrintWindow renders even while the setup thread sleeps
  (verified empirically on this host), so the wait below does NOT block capture. }
function DpiPostMessageW(hWnd: LongInt; Msg: Cardinal; wParam: Cardinal; lParam: LongInt): Boolean;
  external 'PostMessageW@user32.dll stdcall';
procedure DpiSleep(ms: Cardinal);
  external 'Sleep@kernel32.dll stdcall';
#endif

{ ------------------------------------------------------------------ helpers }

function AttemptToken: String;
begin
  { Per-setup-run unique token: the tmp-dir leaf name (is-XXXX.tmp) is unique
    per Inno run and constant for the whole run. Embedded in the pending-backup
    marker so a LATER, different setup run recognises a leftover marker as
    foreign and ignores it (前回残ったマーカーを別試行が勝手に復元・確定しない). }
  if BridgeAttemptToken = '' then
    BridgeAttemptToken := ExtractFileName(ExpandConstant('{tmp}'));
  Result := BridgeAttemptToken;
end;

{ bridgeops prints its KEY=VALUE report to stdout AND writes it as a UTF-8 (BOM)
  file. The stdout pipe decoding proved lossy for Japanese (mojibake in the log),
  so we do NOT log raw stdout lines here — the authoritative UTF-8 report file is
  logged instead via LogReportMsgs (UTF-8 BOM レポート経由で Log). }
procedure ExecLogCollect(const S: String; const Error, FirstLine: Boolean);
begin
  if Trim(S) <> '' then begin
    if BridgeOut <> '' then
      BridgeOut := BridgeOut + #13#10;
    BridgeOut := BridgeOut + S;
  end;
end;

function RunBridgeOpsEx(const ScriptPath: String; const CmdArgs: String; out ResultCode: Integer): Boolean;
begin
  ResultCode := -1;
  BridgeOut := '';
  Result := ExecAndLogOutput(
    ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'),
    '-NoProfile -ExecutionPolicy Bypass -File ' +
      AddQuotes(ScriptPath) + ' ' + CmdArgs,
    ExpandConstant('{tmp}'), SW_HIDE, ewWaitUntilTerminated, ResultCode, @ExecLogCollect);
end;

function RunBridgeOps(const CmdArgs: String; out ResultCode: Integer): Boolean;
begin
  { INSTALL time: uses the tmp-staging copy of bridgeops (extracted by
    InitializeWizard). }
  Result := RunBridgeOpsEx(ExpandConstant('{tmp}\bridgeops.ps1'), CmdArgs, ResultCode);
end;

function RunBridgeOpsFromApp(const CmdArgs: String; out ResultCode: Integer): Boolean;
begin
  { UNINSTALL time: the tmp tree is gone — use the helper stored under the
    app tools dir by the installer (verify WHERE it runs). }
  Result := RunBridgeOpsEx(ExpandConstant('{app}\tools\bridgeops.ps1'), CmdArgs, ResultCode);
end;

{ bridgeops writes its KEY=VALUE report as UTF-8 (WITH BOM) to <OutBase>.txt.
  Parse it by loading the file DIRECTLY into a string array (one line per
  element) and splitting each line at its FIRST '=' only — no intermediate
  string re-joining / re-splitting, which previously proved unreliable. }
function LoadReportLines(const Base: String): TArrayOfString;
begin
  SetArrayLength(Result, 0);
  if not LoadStringsFromFile(ExpandConstant('{tmp}\') + Base, Result) then
    Log('WARN: could not load report file ' + Base);
end;

function KvFirst(const Arr: TArrayOfString; const Key: String): String;
var
  I: Integer;
  P: Integer;
begin
  Result := '';
  for I := 0 to High(Arr) do begin
    P := Pos('=', Arr[I]);
    if (P > 1) and (CompareText(Copy(Arr[I], 1, P - 1), Key) = 0) then begin
      Result := Copy(Arr[I], P + 1, Length(Arr[I]));
      Exit;
    end;
  end;
end;

function KvAll(const Arr: TArrayOfString; const Key: String): String;
var
  I: Integer;
  P: Integer;
begin
  Result := '';
  for I := 0 to High(Arr) do begin
    P := Pos('=', Arr[I]);
    if (P > 1) and (CompareText(Copy(Arr[I], 1, P - 1), Key) = 0) then begin
      if Result <> '' then
        Result := Result + #13#10;
      Result := Result + Copy(Arr[I], P + 1, Length(Arr[I]));
    end;
  end;
end;

procedure LogReportMsgs(const Base: String);
var
  Arr: TArrayOfString;
  I: Integer;
begin
  { Diagnostic log of the bridgeops UTF-8 (BOM) report — correctly decoded via
    LoadStringsFromFile, unlike the lossy stdout pipe. Prefixed to distinguish
    it from user-facing message boxes (利用者向けメッセージと区別). }
  Arr := LoadReportLines(Base);
  for I := 0 to High(Arr) do
    if Trim(Arr[I]) <> '' then
      Log('bridgeops-report: ' + Arr[I]);
end;

{ True when every key is present at least once (key-set check). }
function HasAllKeys(const Arr: TArrayOfString; const Keys: String): Boolean;
var
  Rest, Key: String;
begin
  Result := True;
  Rest := Keys;
  while Rest <> '' do begin
    Key := Rest;
    if Pos(',', Rest) > 0 then begin
      Key := Copy(Rest, 1, Pos(',', Rest) - 1);
      Rest := Copy(Rest, Pos(',', Rest) + 1, Length(Rest));
    end else
      Rest := '';
    if Key <> '' then begin
      if KvFirst(Arr, Key) = '' then begin
        Log('WARN: report key missing: ' + Key);
        Result := False;
      end;
    end;
  end;
end;

function StateDirNow: String;
begin
  if EnvStateOverride <> '' then
    Result := EnvStateOverride
  else
    Result := ExpandConstant('{localappdata}\BveResourceBridge');
end;

{ The app constant is not initialized yet during InitializeWizard; render the
  install location only once the wizard has it (CurPageChanged re-renders). }
function SafeAppDir: String;
begin
  try
    Result := ExpandConstant('{app}');
  except
    Result := '';
  end;
end;

{ EditBveEx is created by the INSTALL wizard only. During an uninstall (or a
  very early failure) it can be nil — guard so DeinitializeSetup never crashes.
  An empty result simply narrows the restore's allowed scope (fails closed). }
function SafeBveExDir: String;
begin
  try
    Result := Trim(EditBveEx.Text);
  except
    Result := '';
  end;
end;

{ Absolute-path check for TestBuild overrides: drive-letter (C:\...) or UNC. }
function IsAbsPath(const P: String): Boolean;
begin
  Result := ((Length(P) >= 3) and (P[2] = ':') and (P[3] = '\')) or
            ((Length(P) >= 2) and (P[1] = '\') and (P[2] = '\'));
end;

function BuildPrepareArgs(const Extra: String): String;
var
  Flag: String;
begin
  if GlobalEnableBridge then Flag := '1' else Flag := '0';
  Result :=
    '-Command prepare -StagingDir ' + AddQuotes(ExpandConstant('{tmp}')) +
    ' -AppDir ' + AddQuotes(ExpandConstant('{app}')) +
    ' -StateDir ' + AddQuotes(StateDirNow) +
    ' -BveExDir ' + AddQuotes(Trim(EditBveEx.Text)) +
    ' -Enable ' + Flag +
    ' -MarkerPath ' + AddQuotes(StateDirNow + '\.bridge-update-backup-pending.txt') +
    ' -AttemptToken ' + AddQuotes(AttemptToken) +
    ' -OutBase ' + AddQuotes(ExpandConstant('{tmp}\bridge-prepare')) +
    ' ' + Extra;
end;

{ ---------------------------------------------------------------- detection }

#ifdef DpiTest
{ memo verification: normalize CR/CRLF to LF so the readback text can be
  compared with the expected text regardless of the line endings the memo control
  stores. DpiTest-only; never compiled into a production build. }
function NormNlDpi(const S: String): String;
var
  I: Integer;
begin
  Result := '';
  for I := 1 to Length(S) do
    if S[I] <> #13 then
      Result := Result + S[I];
end;
#endif

procedure RenderStatusMemo;
var
  T: String;
#ifdef DpiTest
  Back: String;
#endif
begin
  T := '';
  if DetBveFound then begin
    T := T + 'BVE 5.8: 検出 — ' + DetBveDirStr;
    if DetBveVersionStr <> '' then
      T := T + '（バージョン ' + DetBveVersionStr + '）';
    T := T + #13#10;
    if not DetBveVerified then
      T := T + '  注意: 5.8 であることを確認できませんでした。bridge は 5.8 以外では介入しません。' + #13#10;
  end else begin
    T := T + 'BVE 5.8: 未検出。BVE 5.8 がない場合 bridge は動作しません。' + #13#10;
  end;

  if DetBveExFound then begin
    T := T + 'BveEX: 検出 — ' + DetBveExRootStr;
    if DetBveExVersionStr <> '' then
      T := T + '（バージョン ' + DetBveExVersionStr + '）';
    T := T + #13#10;
  end else begin
    T := T + 'BveEX: 未検出。拡張 DLL の設置先がないためインストールは中止されます。';
    T := T + 'BveEX を先にインストールするか、下の「BveEX の場所」で指定してください。' + #13#10;
  end;

  T := T + 'インストール先: ' + SafeAppDir + #13#10;
  { the verbose per-key detect messages (DetMsgLines) are
    omitted — the status lines above already convey detection, and dropping
    them keeps the memo within its fixed height (no scroll / no cutoff).
    Warnings are still shown because they can change the outcome. }
  if DetWarnLines <> '' then T := T + '警告:' #13#10 + DetWarnLines;
  MemoStatus.Text := T;
#ifdef DpiTest
  { memo verification: read MemoStatus.Text back IMMEDIATELY after the
    assignment - SAME process, so no cross-process WM_GETTEXT is needed at all. Log the
    actual body, its length, and whether it matches the expected T after newline
    normalization, plus an explicit empty check. This is the authoritative memo-content
    evidence ("DpiTest内でRenderStatusMemo代入直後のMemoStatus.Textを読み戻し、
    実本文・長さ・期待Tとの一致を改行正規化してログに出す"). }
  Back := MemoStatus.Text;
  Log('dpi-test: memo-readback len=' + IntToStr(Length(Back)) + ' expected-len=' + IntToStr(Length(T)));
  Log('dpi-test: memo-readback body=[' + Back + ']');
  if NormNlDpi(Back) = NormNlDpi(T) then
    Log('dpi-test: memo-readback match=MATCHES (newline-normalized)')
  else
    Log('dpi-test: memo-readback match=MISMATCH vs expected');
  if Trim(Back) = '' then
    Log('dpi-test: memo-readback empty=YES - FAIL')
  else
    Log('dpi-test: memo-readback empty=NO');
#endif
end;

procedure RunDetect;
var
  Rc: Integer;
  Arr: TArrayOfString;
  Args: String;
begin
  Args := '-Command detect -OutBase ' + AddQuotes(ExpandConstant('{tmp}\bridge-detect'));
  if EnvBveExOverride <> '' then
    Args := Args + ' -BveExRoot ' + AddQuotes(EnvBveExOverride);
  if EnvBveOverride <> '' then
    Args := Args + ' -BveCandidateDirs ' + AddQuotes(EnvBveOverride);
#ifdef TestBuild
  { TEST-BUILD ONLY: never probe well-known/real locations. The
    test harness MUST supply absolute dummy roots via BRIDGE_BVEEXDIR /
    BRIDGE_BVEDIR (validated in InitializeWizard before this runs). }
  Args := Args + ' -SkipWellKnown';
#else
  Args := Args + ' -UseRegistry';
#endif
  RunBridgeOps(Args, Rc);
  Arr := LoadReportLines('bridge-detect.txt');
  LogReportMsgs('bridge-detect.txt');
  if not HasAllKeys(Arr, 'OK,BVE_FOUND,BVEEX_FOUND') then
    Log('ERROR: detect report incomplete (rc=' + IntToStr(Rc) + ')');
  DetBveFound := KvFirst(Arr, 'BVE_FOUND') = '1';
  DetBveDirStr := KvFirst(Arr, 'BVE_DIR');
  DetBveVersionStr := KvFirst(Arr, 'BVE_VERSION');
  DetBveVerified := KvFirst(Arr, 'BVE_VERIFIED') = '1';
  DetBveExFound := KvFirst(Arr, 'BVEEX_FOUND') = '1';
  DetBveExRootStr := KvFirst(Arr, 'BVEEX_ROOT');
  DetBveExVersionStr := KvFirst(Arr, 'BVEEX_VERSION');
  DetMsgLines := KvAll(Arr, 'MSG');
  DetWarnLines := KvAll(Arr, 'WARN');
  Log('detect: rc=' + IntToStr(Rc) + ' BVE_FOUND=' + IntToStr(Ord(DetBveFound)) +
      ' BVE_DIR=' + DetBveDirStr + ' BVE_VERIFIED=' + IntToStr(Ord(DetBveVerified)) +
      ' BVEEX_FOUND=' + IntToStr(Ord(DetBveExFound)) + ' BVEEX_ROOT=' + DetBveExRootStr);
  if DetBveFound then EditBve.Text := DetBveDirStr;
  if DetBveExFound then EditBveEx.Text := DetBveExRootStr;
  RenderStatusMemo;
end;

{ ------------------------------------------------------------------ browse }

function BrowseFolder(const Caption: String): String;
var
  ShellApp: Variant;
  Folder: Variant;
begin
  Result := '';
  try
    ShellApp := CreateOleObject('Shell.Application');
    Folder := ShellApp.BrowseForFolder(0, Caption, 0, 0);
    if not VarIsNull(Folder) and not VarIsEmpty(Folder) then
      if Folder.Self.Path <> '' then
        Result := Folder.Self.Path;
  except
    Log('BrowseForFolder failed: ' + GetExceptionMessage);
  end;
end;

procedure BtnBveClick(Sender: TObject);
var
  P: String;
begin
  P := BrowseFolder('BVE 5.8 のインストール先フォルダを選択');
  if P <> '' then EditBve.Text := P;
end;

procedure BtnBveExClick(Sender: TObject);
var
  P: String;
begin
  P := BrowseFolder('BveEX のインストール先フォルダを選択');
  if P <> '' then EditBveEx.Text := P;
end;

procedure BtnLicenseClick(Sender: TObject);
var
  Rc: Integer;
begin
  ExtractTemporaryFile('BUNDLE-LICENSES.txt');
  ShellExecAsOriginalUser('open', ExpandConstant('{tmp}\BUNDLE-LICENSES.txt'), '', '', SW_SHOWNORMAL, ewNoWait, Rc);
end;

{ the license file set is VARIABLE and driven SOLELY by
  licenses-list.txt (the single source of truth), extracted to the tmp dir
  just before this runs. Each line is: basename <TAB> relPath <TAB> sha256.
  We extract every listed license into the tmp dir so bridgeops can place
  them from there during PrepareToInstall. The Core re-verifies each file's
  hash against the list before placement, and the list itself is persisted
  to the app tools dir for the uninstaller's allow-list. }
procedure ExtractLicenseFilesFromList;
var
  Arr: TArrayOfString;
  I: Integer;
  TabPos: Integer;
  Base: String;
begin
  if not LoadStringsFromFile(ExpandConstant('{tmp}\licenses-list.txt'), Arr) then begin
    Log('WARNING: licenses-list.txt could not be read from {tmp}; license extraction skipped');
    Exit;
  end;
  for I := 0 to High(Arr) do begin
    if Trim(Arr[I]) <> '' then begin
      TabPos := Pos(#9, Arr[I]);
      if TabPos > 1 then
        Base := Trim(Copy(Arr[I], 1, TabPos - 1))
      else
        Base := Trim(Arr[I]);
      if Base <> '' then
        ExtractTemporaryFile(Base);
    end;
  end;
end;

{ ------------------------------------------------------------------- pages }

procedure InitializeWizard;
var
  Y: Integer;
  Lbl: TNewStaticText;
  BtnW: Integer;
#ifdef TestBuild
  I: Integer;
  P: String;
  DirGiven: Boolean;
#endif
begin
  WizardForm.Caption := '{#AppName} セットアップ';
  GlobalEnableBridge := True;
  SilentMode := WizardSilent;
#ifdef TestBuild
  { TEST-BUILD ONLY overrides: the production build NEVER reads
    these environment variables. TestBuild REQUIRES existing absolute dummy
    roots and NEVER falls back to well-known locations or the default state
    dir — anything missing aborts immediately (before any probing/copying). }
  EnvBveExOverride := GetEnv('BRIDGE_BVEEXDIR');
  EnvBveOverride := GetEnv('BRIDGE_BVEDIR');
  EnvStateOverride := GetEnv('BRIDGE_STATEDIR');
  if (EnvBveExOverride = '') or (not IsAbsPath(EnvBveExOverride)) or (not DirExists(EnvBveExOverride)) then begin
    Log('ERROR: TestBuild requires BRIDGE_BVEEXDIR = an existing ABSOLUTE dummy BveEX root. No fallback to well-known locations.');
    RaiseException('TestBuild: BRIDGE_BVEEXDIR が存在する絶対パスで指定されていません。ダミーの BveEX ルートを指定してください。');
  end;
  if (EnvStateOverride = '') or (not IsAbsPath(EnvStateOverride)) then begin
    Log('ERROR: TestBuild requires BRIDGE_STATEDIR = an ABSOLUTE state dir. No fallback to the default state dir.');
    RaiseException('TestBuild: BRIDGE_STATEDIR が絶対パスで指定されていません。');
  end;
  if (EnvBveOverride <> '') and ((not IsAbsPath(EnvBveOverride)) or (not DirExists(EnvBveOverride))) then begin
    Log('ERROR: TestBuild BRIDGE_BVEDIR is not an existing absolute path.');
    RaiseException('TestBuild: BRIDGE_BVEDIR が存在する絶対パスで指定されていません。');
  end;
  { the TestBuild default app dir looks like the production
    target — require an explicit /DIR= so a test run can NEVER install into
    the production location by omission. (Inno exposes the command line via
    ParamStr/ParamCount — case-insensitive match of the /DIR forms.) }
  DirGiven := False;
  for I := 1 to ParamCount do begin
    P := ParamStr(I);
    if (CompareText(Copy(P, 1, 5), '/DIR=') = 0) or (CompareText(P, '/DIR') = 0) then
      DirGiven := True;
  end;
  if not DirGiven then begin
    Log('ERROR: TestBuild requires an explicit /DIR=<sandbox app> (no production-default fallback).');
    RaiseException('TestBuild: /DIR が指定されていません。隔離試験用インストール先（/DIR=...）を明示してください。');
  end;
#else
  EnvBveExOverride := '';
  EnvBveOverride := '';
  EnvStateOverride := '';
#endif

  ExtractTemporaryFile('bridgeops.ps1');
  ExtractTemporaryFile('BveBridgeCore.ps1');
  ExtractTemporaryFile('package.txt');
  ExtractTemporaryFile('BveResourceBridge.x86.dll');
  ExtractTemporaryFile('NvRemixBridge.exe');
  ExtractTemporaryFile('bridge.conf');
  ExtractTemporaryFile('BveResourceBridge.Extension.dll');
  ExtractTemporaryFile('licenses-list.txt');
  ExtractLicenseFilesFromList;   { extract EVERY license named in the list (variable count) }

  BridgePage := CreateCustomPage(wpSelectDir, 'インストールの準備ができました', 'BVE ResourceBridge セットアップ');

  { page-flow evidence: record the custom page's ID and the
    built-in page IDs this wizard DISABLES, so the Inno log proves the only page
    visited is the custom one (dir/ready/finished/welcome are never shown). }
  Log('pageflow: BridgePage(custom)=' + IntToStr(BridgePage.ID) +
      ' disabled: wpWelcome=' + IntToStr(wpWelcome) +
      ' wpSelectDir=' + IntToStr(wpSelectDir) +
      ' wpReady=' + IntToStr(wpReady) +
      ' wpFinished=' + IntToStr(wpFinished));

  BtnW := WizardForm.CalculateButtonWidth(['参照...']);

  MemoStatus := TNewMemo.Create(BridgePage);
  MemoStatus.Parent := BridgePage.Surface;
  MemoStatus.ReadOnly := True;
  { no scrollbar — the required status lines are kept short
    (RenderStatusMemo omits the redundant detect messages) and the height
    fits them, so nothing is cut off and no scrolling is needed. }
  MemoStatus.ScrollBars := ssNone;
  MemoStatus.Top := 0;
  MemoStatus.Left := 0;
  MemoStatus.Width := BridgePage.SurfaceWidth;
  { parent-clip fix, corrected formula: the non-Memo column below the
    memo occupies exactly the same sum of individually-ScaledY steps that the layout
    adds below it (3*ScaleY(8)+3*ScaleY(20)+3*ScaleY(23)+ScaleY(12)); a single
    ScaleY(165) would NOT match because every step rounds on its own. Give the memo
    the remaining SurfaceHeight minus a small bottom margin so the whole column fits
    inside the page surface. The old ScaleY(120)+SurfaceExtraHeight overflowed the
    surface and pushed the checkbox/license below the notebook page (clipped). }
  MemoStatus.Height := BridgePage.SurfaceHeight
      - (3 * ScaleY(8) + 3 * ScaleY(20) + 3 * ScaleY(23) + ScaleY(12))
      - ScaleY(4);
  if MemoStatus.Height <= 0 then
    Log('WARNING: layout - computed memo height <= 0 (SurfaceHeight=' +
        IntToStr(BridgePage.SurfaceHeight) + '); column may not fit - see capture');

  Y := MemoStatus.Top + MemoStatus.Height + ScaleY(8);

  Lbl := TNewStaticText.Create(BridgePage);
  Lbl.Parent := BridgePage.Surface;
  { short label; do NOT claim "自動検出済み" here (it may be
    undetected). The actual detection state is shown in the status memo. }
  Lbl.Caption := 'BveEX の場所:';
  Lbl.Top := Y;
  Lbl.Left := 0;
  Lbl.Width := BridgePage.SurfaceWidth;
  Y := Y + ScaleY(20);

  EditBveEx := TNewEdit.Create(BridgePage);
  EditBveEx.Parent := BridgePage.Surface;
  EditBveEx.Top := Y;
  EditBveEx.Left := 0;
  EditBveEx.Width := BridgePage.SurfaceWidth - BtnW - ScaleX(8);

  BtnBveEx := TNewButton.Create(BridgePage);
  BtnBveEx.Parent := BridgePage.Surface;
  BtnBveEx.Caption := '参照...';
  BtnBveEx.Top := Y;
  BtnBveEx.Left := BridgePage.SurfaceWidth - BtnW;
  BtnBveEx.Width := BtnW;
  BtnBveEx.Height := ScaleY(23);
  BtnBveEx.OnClick := @BtnBveExClick;
  Y := Y + ScaleY(23) + ScaleY(8);

  Lbl := TNewStaticText.Create(BridgePage);
  Lbl.Parent := BridgePage.Surface;
  Lbl.Caption := 'BVE 5.8 の場所:';
  Lbl.Top := Y;
  Lbl.Left := 0;
  Lbl.Width := BridgePage.SurfaceWidth;
  Y := Y + ScaleY(20);

  EditBve := TNewEdit.Create(BridgePage);
  EditBve.Parent := BridgePage.Surface;
  EditBve.Top := Y;
  EditBve.Left := 0;
  EditBve.Width := BridgePage.SurfaceWidth - BtnW - ScaleX(8);

  BtnBve := TNewButton.Create(BridgePage);
  BtnBve.Parent := BridgePage.Surface;
  BtnBve.Caption := '参照...';
  BtnBve.Top := Y;
  BtnBve.Left := BridgePage.SurfaceWidth - BtnW;
  BtnBve.Width := BtnW;
  BtnBve.Height := ScaleY(23);
  BtnBve.OnClick := @BtnBveClick;
  Y := Y + ScaleY(23) + ScaleY(12);

  ChkEnable := TNewCheckBox.Create(BridgePage);
  ChkEnable.Parent := BridgePage.Surface;
  { short label — the long technical explanation is removed.
    Whether bridge is active depends only on config.txt existing (normal-off). }
  ChkEnable.Caption := 'インストール後に有効化する';
  ChkEnable.Top := Y;
  ChkEnable.Left := 0;
  ChkEnable.Width := BridgePage.SurfaceWidth;
  ChkEnable.Checked := True;
  Y := Y + ScaleY(20) + ScaleY(8);

  BtnLicense := TNewButton.Create(BridgePage);
  BtnLicense.Parent := BridgePage.Surface;
  BtnLicense.Caption := 'ライセンス（同梱）を表示';
  BtnLicense.Top := Y;
  BtnLicense.Left := 0;
  BtnLicense.Width := WizardForm.CalculateButtonWidth([BtnLicense.Caption]);
  BtnLicense.Height := ScaleY(23);
  BtnLicense.OnClick := @BtnLicenseClick;

  RunDetect;
end;

procedure CurPageChanged(CurPageID: Integer);
begin
  { record the page flow in the Inno log (page-log evidence;
    no automated UI/screenshot test). With the dir/ready/finished pages
    disabled, the only page visited is this custom one. }
  Log('wizard page: ' + IntToStr(CurPageID));
  if (CurPageID = BridgePage.ID) and (MemoStatus <> nil) then begin
    RenderStatusMemo;
    { This is the last (only) page before installation — caption the Next
      button "Install" instead of the default "Next >". }
    WizardForm.NextButton.Caption := 'インストール(&I)';
#ifdef DpiTest
    { auto-exit rework: log the wizard handle for the capture harness,
      then RETURN - no Sleep (the UI thread stays free) and no posted cancel message.
      After measuring, the harness posts WM_CLOSE to the validated HWND; the
      CancelButtonClick event below (DpiTest-only) sets Cancel:=True/Confirm:=False so
      the wizard exits with NO confirmation dialog. NextButtonClick is blocked below so
      the install phase is never reached. }
    Log('dpi-test: custom page shown; wizard handle=' + IntToStr(WizardForm.Handle));
#endif
  end;
end;

#ifdef DpiTest
{ auto-exit rework: DpiTest-only - allow the cancel and suppress the
  "Exit Setup?" confirmation dialog. Inno invokes this when the wizard is cancelled
  (Cancel button / window Close / posted WM_CLOSE), so the harness can shut the test
  wizard down cleanly with no dialog residue. Production builds do NOT define it and
  keep the normal confirmation behavior. }
procedure CancelButtonClick(CurPageID: Integer; var Cancel, Confirm: Boolean);
begin
  { harness judgment: log the cancel processing so the harness
    can prove CancelButtonClick ran (DpiTest-only; layout unchanged). }
  Log('dpi-test: CancelButtonClick processed (page=' + IntToStr(CurPageID) + ') - Cancel:=True Confirm:=False (no dialog)');
  Cancel := True;
  Confirm := False;
end;
#endif

{ ---------------------------------------------------------------------------
  Late-failure recovery (成功前にバックアップ破棄しない).
  bridgeops prepare KEEPS its update-backup area and writes a pending marker
  (StateDir\.bridge-update-backup-pending.txt) instead of discarding it.
    - ssDone (whole install succeeded: uninstaller created + registered)
        -> commit-backups discards the area + marker.
    - DeinitializeSetup with the marker STILL present = a LATE Inno failure
      occurred after prepare succeeded -> restore-backups automatically puts
      the previous install's bytes back (byte-exact, map persisted in the area).
  On a normal successful exit ssDone already cleared the marker, so
  DeinitializeSetup is a no-op. }
procedure CurStepChanged(CurStep: TSetupStep);
var
  Rc: Integer;
  MarkerP: String;
begin
  if CurStep = ssDone then begin
    { The whole install succeeded (uninstaller created + registered). Mark it so
      DeinitializeSetup will NOT auto-restore even if the commit below fails —
      a commit failure must NEVER be confused with a failed install (ssDone 到達フラグ /
      commit 失敗を失敗インストールと混同しない). }
    BridgeInstallSucceeded := True;
    MarkerP := StateDirNow + '\.bridge-update-backup-pending.txt';
    if FileExists(MarkerP) then begin
      if not RunBridgeOpsFromApp('-Command commit-backups -MarkerPath ' + AddQuotes(MarkerP) +
          ' -AttemptToken ' + AddQuotes(AttemptToken) +
          ' -OutBase ' + AddQuotes(ExpandConstant('{tmp}\bridge-commit')), Rc) then
        Log('WARNING: commit-backups failed to launch (rc=' + IntToStr(Rc) + ') — backup area may remain in temp (install itself SUCCEEDED)')
      else
        LogReportMsgs('bridge-commit.txt');
    end;
    if not SilentMode then
      MsgBox('インストールが完了しました。', mbInformation, MB_OK);
  end;
end;

procedure DeinitializeSetup;
var
  Rc: Integer;
  MarkerP: String;
begin
  MarkerP := StateDirNow + '\.bridge-update-backup-pending.txt';
  { Restore ONLY when the install did NOT succeed. If ssDone was reached the
    install succeeded — a leftover marker there (e.g. a commit failure) must NOT
    roll back a good install. A foreign-token marker is ignored by bridgeops
    itself (it never touches another attempt's area). }
  if (not BridgeInstallSucceeded) and FileExists(MarkerP) then begin
    Log('DeinitializeSetup: install did not complete — attempting auto-restore from the pending backup (late failure).');
    { pass THIS run's actual roots so the restore scope is
      limited by them (not just the map's self-reported AllowedRoots). }
    if not RunBridgeOpsFromApp('-Command restore-backups -MarkerPath ' + AddQuotes(MarkerP) +
        ' -AttemptToken ' + AddQuotes(AttemptToken) +
        ' -AppDir ' + AddQuotes(ExpandConstant('{app}')) +
        ' -StateDir ' + AddQuotes(StateDirNow) +
        ' -BveExDir ' + AddQuotes(SafeBveExDir) +
        ' -OutBase ' + AddQuotes(ExpandConstant('{tmp}\bridge-restore')), Rc) then
      Log('WARNING: restore-backups failed to launch (rc=' + IntToStr(Rc) + ') — manual recovery may be needed')
    else
      LogReportMsgs('bridge-restore.txt');
  end;
end;

{ Validation failure reporting: interactive -> dialog; SILENT -> log only and
  abort with a non-zero exit code. Automated tests must NEVER depend on a
  manually-clicked dialog. }
procedure FailOrLog(const Msg: String);
begin
  Log('VALIDATION FAILURE: ' + Msg);
  if not SilentMode then
    MsgBox(Msg, mbError, MB_OK);
end;

function NextButtonClick(CurPageID: Integer): Boolean;
var
  Rc: Integer;
  Arr: TArrayOfString;
  Errs: String;
begin
  Result := True;
#ifdef DpiTest
  { auto-exit rework: DpiTest-only - never advance from BridgePage to
    the install step. The harness only measures the page layout, then closes the
    wizard via WM_CLOSE; reaching prepare/install would defeat the test. }
  if CurPageID = BridgePage.ID then begin
    Result := False;
    Exit;
  end;
#endif
  if Assigned(ChkEnable) then
    GlobalEnableBridge := ChkEnable.Checked;

  { the dryrun used to run twice under identical conditions (dir
    page AND custom page, ~17 s total). Validate + dryrun ONCE, on the custom
    page immediately before install. }
  if CurPageID = BridgePage.ID then begin
    if Trim(EditBveEx.Text) = '' then begin
      FailOrLog('BveEX の場所が指定されていません。BveEX をインストールするか、「BveEX の場所」で指定してください。' + #13#10 + '本インストーラーは BveEX 本体を同梱しません。');
      Result := False;
      Exit;
    end;
    if not RunBridgeOps(BuildPrepareArgs('-DryRun'), Rc) then begin
      FailOrLog('bridgeops の実行に失敗しました。PowerShell を実行してください。');
      Result := False;
      Exit;
    end;
    Arr := LoadReportLines('bridge-prepare.txt');
    LogReportMsgs('bridge-prepare.txt');
    Errs := KvAll(Arr, 'ERR');
    if (Rc <> 0) or (Errs <> '') then begin
      if Errs = '' then Errs := '不明なエラー（終了コード ' + IntToStr(Rc) + '）';
      FailOrLog('インストールを続行できません:' #13#10#13#10 + Errs);
      Result := False;
      Exit;
    end;
    Errs := KvAll(Arr, 'WARN');
    if (Errs <> '') and (not SilentMode) then
      MsgBox('警告（続行はできます）:' #13#10#13#10 + Errs, mbInformation, MB_OK);
  end;
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  Rc: Integer;
  Arr: TArrayOfString;
  Errs: String;
begin
  Result := '';
  NeedsRestart := False;
  if not RunBridgeOps(BuildPrepareArgs(''), Rc) then begin
    Result := 'bridgeops の実行に失敗しました（PowerShell 起動エラー）。';
    Exit;
  end;
  Arr := LoadReportLines('bridge-prepare.txt');
  LogReportMsgs('bridge-prepare.txt');
  Errs := KvAll(Arr, 'ERR');
  if (Rc <> 0) or (Errs <> '') then begin
    if Errs = '' then Errs := '不明なエラー（終了コード ' + IntToStr(Rc) + ')';
    Log('PrepareToInstall FAILED: ' + Errs);
    Result := Errs;
    Exit;
  end;
end;

{ --------------------------------------------------------------- uninstall }

function InitializeUninstall: Boolean;
var
  Rc: Integer;
  Arr: TArrayOfString;
  Ans: Integer;
begin
  Result := True;
  { WizardSilent is NOT callable during uninstall (fatal on 6.7.4).
    The standard identifier for this state is UninstallSilent — use it directly. }
  SilentMode := UninstallSilent;
  Log('uninstall: SilentMode=' + IntToStr(Ord(SilentMode)));
#ifdef TestBuild
  { TestBuild uninstall: REQUIRES an absolute state-dir override.
    Anything missing aborts immediately — NEVER fall back to the default state
    dir (%LOCALAPPDATA%) or any well-known location. }
  EnvStateOverride := GetEnv('BRIDGE_STATEDIR');
  if (EnvStateOverride = '') or (not IsAbsPath(EnvStateOverride)) then begin
    Log('ERROR: TestBuild uninstall requires BRIDGE_STATEDIR = an ABSOLUTE state dir. No fallback to the default state dir.');
    Result := False;
    Exit;
  end;
#else
  EnvStateOverride := '';
#endif

  { BVE-running guard: refuse update/removal while BVE or bridge runs.
    NOTE: runs the app tools copy of bridgeops — the tmp tree is empty here. }
  if not RunBridgeOpsFromApp('-Command guard -OutBase ' + AddQuotes(ExpandConstant('{tmp}\bridge-guard')), Rc) then begin
    Log('UNINSTALL: bridgeops execution failed (guard).');
    if not SilentMode then
      MsgBox('bridgeops の実行に失敗しました。', mbError, MB_OK);
    Result := False;
    Exit;
  end;
  Arr := LoadReportLines('bridge-guard.txt');
  LogReportMsgs('bridge-guard.txt');
  if KvFirst(Arr, 'OK') <> '1' then begin
    Log('UNINSTALL guard refused: ' + KvAll(Arr, 'ERR'));
    if not SilentMode then begin
      MsgBox(KvAll(Arr, 'ERR') + #13#10#13#10 + 'アンインストールを中止しました。', mbError, MB_OK);
    end;
    Result := False;
    Exit;
  end;

  { Keep-vs-delete choices. SuppressibleMsgBox returns the DEFAULT answer in
    silent mode (no dialog shown) — automated tests keep config+logs. }
  UnkeepConfig := True;
  UnkeepLogs := True;
  Ans := SuppressibleMsgBox('設定ファイル（config.txt）を保持しますか？' + #13#10#13#10 +
    'はい：保持（推奨）' + #13#10 + 'いいえ：削除' + #13#10#13#10 +
    '※ キャンセルを選んだ場合、アンインストール全体を中止します。',
    mbConfirmation, MB_YESNOCANCEL, IDYES);
  if Ans = IDYES then
    UnkeepConfig := True
  else if Ans = IDNO then
    UnkeepConfig := False
  else begin
    Log('UNINSTALL: user cancelled config keep-choice; aborting uninstall.');
    Result := False;
    Exit;
  end;

  Ans := SuppressibleMsgBox('ログ（BveResourceBridge\logs）を保持しますか？' + #13#10#13#10 +
    'はい：保持（推奨）' + #13#10 + 'いいえ：削除',
    mbConfirmation, MB_YESNO, IDYES);
  if Ans = IDYES then
    UnkeepLogs := True
  else if Ans = IDNO then
    UnkeepLogs := False
  else begin
    Log('UNINSTALL: user cancelled logs keep-choice; aborting uninstall.');
    Result := False;
    Exit;
  end;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  Rc: Integer;
  Arr: TArrayOfString;
  Errs: String;
  Warns: String;
  KeepCfg: String;
  KeepLogs: String;
begin
  if CurUninstallStep = usUninstall then begin
    if UnkeepConfig then KeepCfg := '1' else KeepCfg := '0';
    if UnkeepLogs then KeepLogs := '1' else KeepLogs := '0';
    { UNINSTALL: the app tools copy is used — the tmp tree no longer holds the helpers. }
    if not RunBridgeOpsFromApp('-Command remove -AppDir ' + AddQuotes(ExpandConstant('{app}')) +
        ' -StateDir ' + AddQuotes(StateDirNow) +
        ' -KeepConfig ' + KeepCfg + ' -KeepLogs ' + KeepLogs +
        ' -OutBase ' + AddQuotes(ExpandConstant('{tmp}\bridge-remove')), Rc) then begin
      Log('UNINSTALL: bridgeops execution failed (remove); continuing.');
      if not SilentMode then
        MsgBox('bridgeops の実行に失敗しました。撤去処理を続行します（導入物は残っている可能性があります）。', mbError, MB_OK);
      Exit;
    end;
    Arr := LoadReportLines('bridge-remove.txt');
    LogReportMsgs('bridge-remove.txt');
    Errs := KvAll(Arr, 'ERR');
    Warns := KvAll(Arr, 'WARN');
    Log('UNINSTALL remove: rc=' + IntToStr(Rc) + ' errs=[' + Errs + '] warns=[' + Warns + ']');
    if (Warns <> '') and (not SilentMode) then
      MsgBox('撤去時の注意:' #13#10#13#10 + Warns, mbInformation, MB_OK);
    if Errs <> '' then begin
      Log('UNINSTALL remove ERRORS: ' + Errs);
      if not SilentMode then
        MsgBox('撤去処理でエラーが発生しました（一部が未削除の可能性があります）:' #13#10#13#10 + Errs, mbError, MB_OK);
    end;
  end;
end;
