# BVE ResourceBridge

BVE ResourceBridge は BVE Trainsim 5.8 用の BveEX 拡張機能です。風景や運転台の描画を
64 ビットの別プロセスに任せ、BVE 本体が使えるアドレス空間に余裕を持たせます。
車両や保安装置のプラグインはこれまでどおり BVE 本体で動作します。

作者: bellpepper0606 ／ バージョン: 1.0.1-beta ／ 自作部分: MIT License（[LICENSE](LICENSE)）

- [配布ページ](https://bellpepper0606.github.io/bve/ResourceBridge/) ・ [GitHub Releases](https://github.com/bellpepper0606/BveResourceBridge/releases)
- 通常の利用にソースコードのビルドは不要です。配布状況や導入手順は配布ページで確認してください。

## 必要環境

- BVE Trainsim 5.8（x86）
- BveEX 2.0 系（BveEX / BveEx.PluginHost は同梱しません。[動作環境](#動作環境)を参照）
- 64 ビット版 Windows
- BVE6 は対象外です。

## ご注意：ログの保存先

Windows のユーザープロファイルのパスに日本語などが含まれる場合は、ログの保存先を
確認してください。

ログの保存先 `%LOCALAPPDATA%\BveResourceBridge\logs` のフルパスに ASCII 以外の文字
（日本語など）が含まれる場合、または 240 文字を超える場合、描画処理の分離は
有効になりません。[確認方法](docs/known-limitations.md#ログ保存先の制限)

## 導入と撤去

- 通常は[配布ページ](https://bellpepper0606.github.io/bve/ResourceBridge/)の案内に従ってインストーラーを使用してください。
- 旧版インストーラーからの更新では、BVE を終了し、設定を控えてから、旧版を先に削除せず
  同じユーザーで新版を実行してください。有効化を継続する場合はチェックをオンにします。
  既存ファイルや設定の競合を通知されたら、強制上書きせず内容を確認してください。
- 手動で配置する場合は、後述の構成図と `package.txt` の LAYOUT に従ってください
  （拡張 1 DLL を `<BveEx>\2.0\Extensions\` 直下、payload は指定ディレクトリ）。
- 撤去: 通常アンインストーラーは所有する導入物を撤去しますが、**設定（config.txt）
  とログは既定で保持します**（保持の既定は Yes）。詳細は
  [installer/README.md](installer/README.md) を参照してください。

## 既知の制限

- 描画した画像を読み戻す拡張機能を併用すると、表示が乱れる場合があります。
  初回はそのような拡張機能を無効にしてお試しください。
  [1×1 面の読み戻しなど、既知の制限の詳細](docs/known-limitations.md)
- 効果は路線や車両によって異なります。フレームレートの向上や、パソコン全体の
  メモリ使用量の削減を保証するものではありません。
- クライアント/サーバーは**ペアで運用**します。バージョン文字列は全世代で同一
  （`remix-main+19a5cf77`）です。ペアは PairId と SHA-256 で確認してください。
  異なる世代のペア混在は非対応です。
- 境界試験と描画回帰には実際の D3D9 を使用しました。BVE6 非干渉試験は模擬環境で行い、
  自動試験では BVE 本体を起動していません。実機確認（複数の描画先を用いる車両拡張を
  併用した構成での描画確認、製品版の上書き更新と正規導入先からの Loaded 確認）は
  別途ユーザーの実機で実施済みです。
  詳細は[試験ガイド](docs/testing.md)を参照してください。
- Tracy プロファイラー有効ビルド、上流の NvRemixLauncher、gametargets 構成は
  本リポジトリ未収録です（[docs/build.md](docs/build.md)）。

## 不具合報告

画面の乱れや起動時のエラーなどは、**[X の @bellpepper0606](https://x.com/bellpepper0606) 宛ての DM** でお知らせください。
X をお使いでない方は、[お問い合わせフォーム](https://bellpepper0606.github.io/contact.html)もご利用いただけます。

どの場面で、何をしたときに、どうなったかをお知らせください。
分かれば BVE ResourceBridge のバージョンも添えてください。

画像やログを送る前に、**ユーザー名や個人のフォルダー名を伏せてください**。
ログは `%LOCALAPPDATA%\BveResourceBridge\logs\` にあります。該当箇所だけで構いません。
最新の受付案内は[配布ページ](https://bellpepper0606.github.io/bve/ResourceBridge/)をご覧ください。

## ライセンス

- **本プラグインの自作部分**（BveEX 拡張、PowerShell ツール、設定マニフェスト生成、
  独自設定、ドキュメント、および NVIDIA 由来コードへの自作改変分）:
  MIT License、Copyright (c) 2026 bellpepper0606。原文は [LICENSE](LICENSE)。
  作者が権利を有し許諾できる範囲のみ適用。MIT の条件内であれば、本プラグインの
  自作部分の商用利用・改変・再配布・販売を認めます。ResourceBridge 作者への
  個別許諾の申請・事前連絡・報告・料金は不要です。
- **上流・第三者部分**にはそれぞれの原ライセンスが適用されます（NVIDIA Bridge
  MIT、Microsoft Detours MIT、Tracy BSD-3、上流 ThirdPartyLicenses 等）。
  一括再許諾はありません。詳細は [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)
  と [licenses/](licenses/)（同梱するライセンス・通知 10 文書）を参照。
- BveEX / BveEx.PluginHost は非同梱。利用条件は
  [BveEX 公式ライセンス案内](https://bveex.okaoka-depot.com/support/license)
  を参照してください（BveEX 本体の利用条件は BveEX 本体に独立して適用されます）。
- BVE Trainsim 本体も非同梱。公式配布元から別途インストールしてください。
  BVE Trainsim の利用条件は独立して適用されます（BveEX のライセンス案内の
  管轄外）。
- **本プロジェクトの MIT License は、BveEX 本体（BveEx.PluginHost 等）や
  BVE Trainsim 本体の利用を許諾するものではありません。** MIT ライセンスは
  本プラグインの自作部分にのみ適用されます。

## 技術的な構成（開発者向け）

このリポジトリは**公開用ソース**です。製品インストーラーのソースは `installer/`
に収められています。インストーラーの詳細（ビルド手順・成果物・TestBuild）は
[installer/README.md](installer/README.md) を参照してください。

## 製品概要

BVE ResourceBridge は、BVE Trainsim 5.8（x86）の Direct3D9 呼び出しを 64bit の
サーバー（`.trex\NvRemixBridge.exe`）へ中継するブリッジ構成です。BveEX の拡張機能
（`BveResourceBridge.Extension.dll`）が BVE プロセス内に 32bit のブリッジクライアント
（`BveResourceBridge.x86.dll`）を LoadLibraryW で**明示ロード**し、クライアントは
内部で D3D9 API をフック（Microsoft Detours によるインラインフック DetourAttach）し、コマンドを共有メモリ IPC
でサーバーへ転送します。サーバーはクライアントのディレクトリ直下の `.trex` 子フォルダ
に配置します。

### 解決する問題

- BVE Trainsim 5.8 本体は x86（32bit）プロセスであり、32bit プロセスでは使用可能な
  アドレス空間と D3D9 実装が制限されます。本ブリッジは D3D9 API 呼び出しを
  64bit サーバー側へ中継し、32bit 制約の下での D3D9 利用を拡張します。
- 上流の NVIDIA RTX Remix Bridge（非公式・改変版）を、BVE/BveEX 環境向けに
  必要な不具合修正（クエリ処理、リセット時のビューポート復元、
  `DrawIndexedPrimitiveUP` の MinIndex 転送、D3D9 エラー/デバイスロスト意味論等）
  施して同梱します。改変の詳細は
  [licenses/NOTICE-Modifications-Attribution.txt](licenses/NOTICE-Modifications-Attribution.txt)
  と [docs/provenance.md](docs/provenance.md) を参照してください。

## 32/64bit 構成

```
+---------------------------------------------------------------+
| BVE Trainsim 5.8 (x86 プロセス)  +  BveEX (PluginHost)        |
|                                                               |
|  BveResourceBridge.Extension.dll  (managed, .NET Framework)  |
|    └ BveEX 拡張として BVE の DirectX デバイス生成前に介入     |
|    └ LoadLibraryW でブリッジクライアントをロード               |
|                                                               |
|  BveResourceBridge.x86.dll  (x86 クライアント, 別名で明示ロード) |
|    └ 内部で D3D9 API をフック (Detours インラインフック)、コマンドを共有メモリへ転送 |
|    └ .trex\NvRemixBridge.exe を起動 (GUID + BRIDGE_VERSION)   |
+--------------------------|------------------------------------+
                           | 共有メモリ IPC (クライアント→サーバー)
+--------------------------v------------------------------------+
| NvRemixBridge.exe (x64 サーバー)                               |
|    └ 実 D3D9 呼び出しを実行し、状態/結果をクライアントへ返す    |
|    └ payload 直下の .trex 子フォルダ内に配置                   |
+---------------------------------------------------------------+
```

- クライアント（x86、`BveResourceBridge.x86.dll`）は payload ディレクトリの**直下**に、
  サーバー（x64）はその直下の **`.trex` 子フォルダ**に配置します（クライアントは自
  モジュールディレクトリの子として `.trex` を探索します）。試験用プローブは別名
  `d3d9.dll` としてロードする経路を使いますが、製品は上記の別名ロードです。
- 有効化は**既定で OFF（inert）**です。`%LOCALAPPDATA%\BveResourceBridge\config.txt` に
  `PackageDir=<payload 絶対パス>` と `PairId=<GUID>` を明示したときにのみ
  読み込み動作を行います（設定ファイルが存在しない限り干渉しない = no-config 非干渉）。
  ログは `%LOCALAPPDATA%\BveResourceBridge\logs\`。
  なおインストーラーは導入時にこの有効化設定を**既定で ON**（config.txt を生成し
  読み込みを有効化）します。製品の「設定なしなら非干渉（既定 OFF）」と
  インストーラーの「導入時に既定で有効化（ON）」は別概念です。
- 整合性は `package.txt`（マニフェスト）の **PairId + SHA-256** によりロード時に
  検証されます。ブリッジ内部のバージョン文字列は互換識別子であり、製品識別には
  使いません（[docs/version-identity.md](docs/version-identity.md)）。

## 動作環境

- BVE Trainsim 5.8（x86、検証済みターゲット: 5.8.7554.391）
- BveEX 2.0 系（検証済み: 2.1.51225.1、PluginHost 2.0.50204.1）
  - BveEX / BveEx.PluginHost は**同梱しません**。各提供元公式から
    別途インストールしてください。BveEX のライセンスは
    [公式ライセンス案内](https://bveex.okaoka-depot.com/support/license)
    を参照（標準 PolyForm Noncommercial License 1.0.0 と、個別案件の特殊許諾の
    2 体系。詳細は公式案内をご確認ください。BveEX の利用条件は BveEX 本体に
    独立して適用され、本プラグインの MIT ライセンスには影響しません）。
- .NET Framework 4.x（Windows / BveEX 側が提供）
- 64 ビット版 Windows（Windows 11 で試験）、Direct3D9 互換ハードウェア
- x86 クライアントは 32bit プロセス内でのみ動作します（64bit プロセスでは
  読み込みません）。

### BVE6 での動作

- ブリッジの対象は **BVE Trainsim 5.8（x86）のみ**です。BVE6 では拡張の説明文に
  対象外であることを表示し、設定の読み取り・ログ出力・ブリッジのロードは行いません。

## ビルド方法

- 技術詳細: [docs/build.md](docs/build.md)（前提ツール、ワンコマンドビルド、
  バージョン実証、パッケージ生成）、[docs/architecture.md](docs/architecture.md)、
  [docs/provenance.md](docs/provenance.md)（上流ベースコミットと改変履歴）、
  [docs/testing.md](docs/testing.md)（試験手順）。
- クイックスタート（既存ツールのみ使用・新規ツール導入なし）:

  ```powershell
  # 1. ネイティブ両ターゲット + 拡張のビルド（出力はリポジトリ外）
  .\scripts\build-all.ps1 -PluginHostRef <合法入手した BveEx.PluginHost.dll のパス>

  # 2. バージョン識別子の実証（生成 version.h と両 PE に対して）
  .\scripts\verify-version.ps1 -BuildRoot ..\build-output -RepoRoot .

  # 3. 製品パッケージ（マニフェスト + PairId + SHA-256）の生成
  .\scripts\assemble-package.ps1 -ClientDll ..\build-output\staging\payload\BveResourceBridge.x86.dll `
      -ServerExe ..\build-output\staging\payload\.trex\NvRemixBridge.exe `
      -ExtensionDll ..\build-output\staging\extension\BveResourceBridge.Extension.dll `
      -PkgDir ..\build-output\package

  # 4. 試験（ユニット 98 チェック等）
  .\tests\unit\build-and-run-unit.cmd
  ```

- CI: [.github/workflows/windows-build.yml](.github/workflows/windows-build.yml)
  （Windows でのビルド・単体試験・静的構成検査・バージョン識別子検証。実
  GPU/実 BVE を要する試験とは分離。成果物アップロード・自動リリースは行わない）。
