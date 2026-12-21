# ビルドガイド

## 前提ツール（既存ツールのみ使用。本リポジトリは新規ツールの導入を強制しない）

| ツール | 要件 | 用途 |
|---|---|---|
| Visual Studio 2022 | C++ x86/x64 ツール（vswhere で検出）。検証済み: MSVC 19.44.35226 | MSVC コンパイラ、rc、SDK |
| Meson | PATH 上、または `-MesonExe`。検証済み: **1.5.2**（CI は `meson==1.5.2` に固定） | ネイティブビルド |
| Ninja | PATH 上、または `-NinjaExe`。検証済み: **1.11.1**（CI は `ninja==1.11.1` に固定） | ネイティブビルド |
| Python 3 | PATH 上。検証済み: **3.10** | Meson の vcs_tag / スクリプト |
| .NET Framework 4.0 csc.exe | inbox（`%SystemRoot%\Microsoft.NET\Framework64\v4.0.30319\csc.exe`） | 拡張コンパイル |
| BveEx.PluginHost.dll | 拡張の参照。**リポジトリに同梱しない**。取得方法: BveEX 公式（bveex.okaoka-depot.com）から正当に入手、または同一版の合法なコピーを別途用意し `-PluginHostRef` でパス指定。使用前に SHA-256 の照合を推奨（入手元のハッシュ値と比較）。検証済み参照版: **2.0.50204.1**（参照実績であり固定強制ではない） | 拡張コンパイル時の参照 |
| Inno Setup 6.7.4 | インストーラービルド用（インストーラーのソースは `installer/` に収録・ISCC でビルド） | インストーラー生成（[`installer/README.md`](../installer/README.md) 参照） |

検証済みビルド構成（製品 1.0.0-beta）: MSVC 19.44.35226、meson 1.5.2、ninja
1.11.1、Python 3.10、`--buildtype release`、`-Dwerror=false`、
`enable_multithreaded_device=true`（既定）、`enable_tracy=false`（既定）、
`enable_tests=false`（既定）。CI（`.github/workflows/windows-build.yml`）は
meson/ninja をこの固定版に pinned しており、構成オプションは不整合時に失敗
する静的検査で検証する。

外部参照の版（参照実績・固定強制ではない）: 検証済みビルド/試験では
BveEx.PluginHost.dll **2.0.50204.1**（拡張参照）と **UnembeddedResources
1.0.30529.1**（非干渉試験用）を使用した。いずれもリポジトリに同梱せず、
同一版の合法な別版を `-PluginHostRef` 等で指定してもよいが、互換性は保証しない。

## ワンコマンドビルド

```powershell
.\scripts\build-all.ps1 -PluginHostRef <BveEx.PluginHost.dll のパス>
```

既定の出力先はリポジトリの**外**（`<repo>\..\build-output\`）。内容:

```
build-output\
├─ build-x86\        (meson ビルドツリー: src\client\d3d9.dll 生成)
├─ build-x64\        (meson ビルドツリー: src\server\NvRemixBridge.exe 生成)
├─ staging\
│  ├─ payload\BveResourceBridge.x86.dll
│  ├─ payload\.trex\NvRemixBridge.exe
│  ├─ payload\.trex\bridge.conf
│  └─ extension\BveResourceBridge.Extension.dll
├─ dist-licenses\    (法務文書 10 点)
├─ SHA256SUMS-staging.txt
└─ (verify-version.ps1 の実行結果)
```

 Meson は上流構造どおりソースツリー内に `_output\` と `_vs\` を生成する
（`.gitignore` 済み。製品ターゲットの挙動は変わらない）。

## バージョン識別子の実証

```powershell
.\scripts\verify-version.ps1 -BuildRoot ..\build-output -RepoRoot .
```

- 生成された `version.h`（x86/x64 両方）に `BRIDGE_VERSION "remix-main+19a5cf77"`
  とワイド版が存在すること。
- 両 PE（`d3d9.dll`, `NvRemixBridge.exe`）に識別子文字列（ANSI/UTF-16）が
  存在すること。
- 負チェック: リポジトリ HEAD の短ハッシュ（固定値と異なる場合）が PE に
  埋め込まれていないこと。

詳細な根拠: [version-identity.md](version-identity.md)。

## パッケージ生成

```powershell
.\scripts\assemble-package.ps1 `
  -ClientDll ..\build-output\staging\payload\BveResourceBridge.x86.dll `
  -ServerExe ..\build-output\staging\payload\.trex\NvRemixBridge.exe `
  -ExtensionDll ..\build-output\staging\extension\BveResourceBridge.Extension.dll `
  -PkgDir ..\build-output\package
```

- 新しい固定 PairId（新規 GUID、既存 package.txt との重複拒否）を発行し、
  二段階マニフェスト（トップレベル dist + payload ランタイム）を生成。
- 全 SHA-256 を書き出しファイルから再計算して照合（不一致なら exit 1）。
- 有効化テンプレートと余計なファイルは書き出さない。

## 試験

[testing.md](testing.md) 参照。ユニット試験（98 チェック）は CI でも実行:

```cmd
tests\unit\build-and-run-unit.cmd
```

## 未収録の構成（製品ターゲットの挙動は不変）

- **NvRemixLauncher**: 製品に同梱しない（クライアントが直接サーバーを起動する）。
  `src/Bridge/src/meson.build` で subdir をスキップ。
- **gametargets 構成**: 上流のデバッグ用コピー先設定。製品では未使用で、
  設定ファイルも同梱しない。
- **enable_tests（上流 test/ サブディレクトリ）**: 上流の rtx/unit テストは
  本リポジトリに未収録のため `enable_tests=true` は非対応。独立試験は
  `tests/` 配下のスタンドアロンスクリプトで行う。
- **Tracy 有効ビルド（enable_tracy=true）**: Tracy の条件付き実装ソース
  （`TRACY_ENABLE` 配下の `.cpp`、libbacktrace 等）は未収録のため非対応。
  製品ビルドは `enable_tracy=false`（ヘッダ クロージャのみ収録）。