# 既知の制限

本ドキュメントは事実ベースの制限一覧である。完全互換性・安全性・性能に関する
断言は行わない。

## ペア運用

- クライアント（x86）とサーバー（x64）は**必ずペアで**運用する。ブリッジ内部の
  バージョン文字列（`remix-main+19a5cf77`）は開発史上の全世代で同一であり、
  version guard だけでは世代を区別できない。ペアの同一性は `package.txt` の
  **PairId + SHA-256** でのみ識別・検証できる。
- 異なる世代のペア（例: 修正前クライアント + 修正後サーバー）の混在は非対応。
  検証済みペアはマニフェストの SHA-256 で特定する。

## 検証状態

- 凍結時点の検証は独立試験スイートで実施: 模擬判定 127/127・IL ゲート 14、実 D3D9
  合成描画回帰 52 ケース（S14 含む）・転送サイズ境界 8 を実行済み。実 BVE 本体の
  起動確認は行っていない。単体 98 は presparam 往復を含み CreateQuery 実経路は対象外。
- 描画回帰の「全一致」は**フルピクセル比較**である: 各ケースの `<case>.rgba`
  （w*h*4 バイト）を両側で同一座標・同一チャンネル数で比較する。RT フォーマット
  によりチャンネル数が変わる: X8R8G8B8 は未定義の α を持たないため RGB 3
  チャンネルのみ、A8R8G8B8 は α を含め 4 チャンネル（+ α のみ差分の再検査）。
  比較前に構造検証（ケース集合の一致・寸法・ファイル長）が行われ、不一致は
  FATAL。詳細は `tests/render-regression/render_regression.cpp` の compare モード
  と README を参照。

## ビルド構成の制限

- **Tracy 有効ビルド（`enable_tracy=true`）は非対応**: Tracy の条件付き実装
  ソース（`TRACY_ENABLE` 配下の `.cpp`・libbacktrace 等）は未収録。製品ビルドは
  `enable_tracy=false`。
- **上流 NvRemixLauncher は非収録**: 製品に同梱しない（クライアントが直接
  サーバーを起動）。
- **gametargets 構成は非対応**: 上流デバッグ用コピー先設定。製品では未使用。
- **上流 `enable_tests` は非対応**: 上流 rtx/unit テストは未収録。独立試験は
  `tests/` のスタンドアロンスクリプトで行う。

## ランタイム

- 有効化は既定 OFF（製品パッケージは有効化テンプレートを同梱しない）。
  `%LOCALAPPDATA%\BveResourceBridge\config.txt`（PackageDir + PairId）を明示するまで
  クライアントはロードされない（inert）。インストーラー導入時は設定を生成し既定で有効化。
- クライアントは 32bit プロセス内でのみ動作する。64bit プロセスでは
  LoadLibrary しない（ガード）。
- ログは `%LOCALAPPDATA%\BveResourceBridge\logs\`（プロセスローカル
  `DXVK_LOG_PATH` によるリダイレクト）。ログローテーションは上流挙動に従う。
- BVE6 系（`BveVersion.Major == 6`）では拡張は介入しない（load-only、
  no side effects）。BVE6 でのブリッジ機能はない。

## 配布・インストーラー

- インストーラーのソースは `installer/` に収録（Inno Setup 6.7.4 の ISCC でビルド）。
  隔離環境で通常の TestBuild を使い、新規導入・同版再導入・撤去を確認した。
  本番用インストーラーは実行していない。生成した実行ファイルは同梱しない。
- 法務バンドル（同梱 10 文書）は `licenses/` に収録。
- バイナリ配布は当面無償。MIT ライセンスの対象は作者が権利を持ち許諾できる自作部分のみ。

## 第三者

- BveEX / BveEx.PluginHost / BVE Trainsim は非同梱。利用条件は
  [bveex-runtime.md](bveex-runtime.md)（BveEX 公式ライセンス案内参照）。
- 上流 bridge-remix は deprecated（dxvk-remix の bridge フォルダへ移動済み）。
  上流ベースコミット `7dbbd371` 以降の上流追跡は本リポジトリの範囲外。
