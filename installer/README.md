# BveResourceBridge インストーラ

BVE ResourceBridge 1.0.1-beta の Windows インストーラ（Inno Setup 6）に関する
使い方。インストーラはブリッジ製品（x86 クライアント `BveResourceBridge.x86.dll`
+ x64 サーバー `.trex\NvRemixBridge.exe` + 設定 `.trex\bridge.conf` + 拡張
`BveResourceBridge.Extension.dll`）を配布するためのパッケージング手段である。

## 構成（このディレクトリ）

| ファイル | 役割 |
|---|---|
| `BveResourceBridge.iss` | Inno Setup スクリプト（製品ロジック・AppId・DPI テストゲート） |
| `bin\bridgeops.ps1` | インストール/アンインストール時のブリッジ操作スクリプト |
| `lib\BveBridgeCore.ps1` | コアロジック（ライセンス照合・ペア検証・配置/復元） |
| `languages\Japanese.isl` | 日本語メッセージ（公式 Inno Setup 言語ファイル・無変更） |

ライセンス原文はリポジトリ直下の `licenses\`（10 点）にあり、インストーラは
ビルド時に `licenses-list.txt`（basename・相対パス・SHA-256 一覧）を生成して
同梱する。詳細は `licenses\BUNDLE-LICENSES.txt`。

## ビルド手順（独立ビルドからの接続）

インストーラは **`scripts\assemble-package.ps1` の出力**を入力にする。手動では
次の順で実行する（生成された Setup EXE は自動実行しない）。

1. **製品パッケージ Assemble**（`scripts\assemble-package.ps1`）
   - 入力: クライアント DLL / サーバー EXE / 設定 / 拡張 DLL。
   - 出力: 二階層マニフェスト（`package.txt` + `payload\package.txt`）+ `payload\`
     + `extension\` を持つパッケージディレクトリ。`payload\package.txt` が実行時
     （ロード時照合）マニフェスト。
2. **インストーラビルド**（`scripts\build-installer.ps1`）
   ```powershell
   # 製品ビルド（ISCC は candidate\ へ出力）
   .\scripts\build-installer.ps1 `
       -PackageDir  <assemble-package の出力ディレクトリ> `
       -IscPath     "C:\Program Files (x86)\Inno Setup 6\ISCC.exe" `
       -OutputRoot  <まだ存在しない出力ディレクトリ> `
       -Mode Prod

   # 通常テストビルド（ISCC は output\ へ出力・AppId に -TestBuild 接尾）
   .\scripts\build-installer.ps1 `
       -PackageDir  <...> -IscPath <...> -OutputRoot <新ディレクトリ> `
       -Mode TestBuild
   ```
   - `-OutputRoot` は**存在しないこと**を要求（既存成果物の流用・上書き・削除を
     行わない）。ビルド専用ツリーをその配下に新規作成する。
   - 両マニフェストの必須キー（重複なし）・固定パス・対象版・PairId・4 ファイルの SHA-256
     （client/server/conf/extension）を**コピー前に**検証する。不一致なら中止。
   - 配置対象は **インストーラ 4 点 + パッケージ 5 点 + `licenses\` 10 点のみ**。
     余剰・不足は拒否する。
   - `licenses-list.txt` はビルド専用ツリー内で新規生成（basename・TAB・
     `licenses\basename`・TAB・小文字 SHA-256、明示固定順（Microsoft→MIT）、UTF-8 BOM
     なし・CRLF・末尾改行含む）。旧版成果の流用はしない。
   - **Prod と通常 TestBuild は明確に分離**する。生成 EXE はこのスクリプトでは
     実行しない。スクリプトの記録（`_buildlogs\`）は EXE 出力フォルダ
     （`candidate\` / `output\`）とは別に置く。ISCC の失敗は成功としない。
3. **成果物**
   - Prod: `<OutputRoot>\installer-tree\candidate\BVE-ResourceBridge-1.0.1-beta-Setup.exe`
   - TestBuild: `<OutputRoot>\installer-tree\output\BVE-ResourceBridge-1.0.1-beta-Setup-Test.exe`

## DPI テストビルド（テスト専用）

`-Mode TestBuild` かつ `-DpiTest` を指定すると `/DDpiTest` でコンパイルする。
DPI 自動終了コードはテスト専用であり、製品ビルドには一切含まれない（.iss 側で
`/DDpiTest` 単独コンパイルを fail-closed で拒否）。テストビルドはダミーの
絶対パス（`BRIDGE_BVEEXDIR` / `BRIDGE_STATEDIR` 等）を必須とし、実在の
インストール先を探索しない。

## 注意

- このインストーラは BVE 本体・BveEX・PluginHost を同梱しない。それらは
  ユーザーが公式ソースから別途インストールする（`licenses\BUNDLE-LICENSES.txt`
  [4] 参照）。
- 導入時の有効化チェックは既定でオン。アンインストール時は、設定（`config.txt`）と
  ログの両方を既定で保持する。
