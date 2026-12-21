# バージョン識別子（BRIDGE_VERSION）と製品アイデンティティ

## 2 種類の「バージョン」

本製品では、目的の異なる 2 種類の識別子を使う。

1. **ブリッジ互換識別子 `BRIDGE_VERSION`**（ネイティブクライアント/サーバー内部）
   - 値: `remix-main+19a5cf77`（x86/x64 両ターゲット、**.git やタグの有無に関
     わらず固定**）。
   - 役割: クライアントとサーバーの**プロトコル互換**の最低限の担保。サーバー
     は起動時引数の BRIDGE_VERSION（クライアントが渡す）を自ビルドの
     `BRIDGE_VERSION_W` と `wcscmp` 照合し、不一致なら起動を拒否する
     （`src/server/main.cpp`）。
   - **出自（provenance）ではない**。上流ベースコミット・改変履歴・製品版は
     [provenance.md](provenance.md) とマニフェストが管理する。
2. **製品アイデンティティ PairId + SHA-256**（二段階マニフェスト）
   - **実行時マニフェスト（payload 直下の `package.txt`）**: ロード時に
     `BridgeLoaderCore` が PairId 一致と **クライアント/サーバー/設定（conf）の
     全 SHA-256 再計算照合**を行う。拡張 DLL 自体はこの実行時マニフェストの
     対象外である。
   - **上位マニフェスト（パッケージ直下の `package.txt`）**: 拡張 DLL の
     SHA-256（`Sha256Extension`）を含む。インストーラーのビルド時に照合する。
     この上位マニフェストはインストール先に配置しない。
   - バージョン文字列は全世代で同一であり得るため、ペアの世代識別は SHA-256
     でのみ行える（履歴上、version guard は世代を区別できないことが実測された）。

## なぜ固定なのか（ビルド設定変更の根拠）

上流の `meson.build` は、ソースツリーに `.git` がある場合は
`git rev-parse --short=8 HEAD` のハッシュをバージョンに埋め込み、タグが
あればタグを使う動的ロジックだった。本リポジトリ（公開用・Git あり）でそのまま
使うと、**ビルドリポジトリ自身のコミット ID が製品識別子に埋め込まれ**、
コミットごとに値が変わってしまう。これを防ぐため、次のように設定した。

- `src/Bridge/meson.build`: `full_version = meson.project_version() + '+19a5cf77'`
  を無条件とし、`git rev-parse` / `git describe` / CI タグ参照の分岐を除去。
- 生成される `version.h`（`vcs_tag` 経由）と両 PE への実在を
  `scripts/verify-version.ps1` で実証する（負チェック: リポジトリ HEAD の短
  ハッシュが PE に無いこと）。
- 固定値 `19a5cf77` は queryfix 基底のローカルコミット由来の**互換識別子**で
  あり、検証済み 1.0.0-beta バイナリとのペア互換のために保持する。変更する
  場合はペア全体（クライアント・サーバー・マニフェスト）の更新と連動が必要。

## Git の有無による違いの確認

- `.git` のある作業ツリーと、`.git` を含まないコピーの両方でビルドし、
  `version.h` と両 PE の識別子が `remix-main+19a5cf77` で一致することを確認した。
- `verify-version.ps1` は、HEAD を解決でき、かつその短縮ハッシュが固定値と異なる場合に、
  そのハッシュが PE に埋め込まれていないことも確認する。

## 関連

- 改変履歴・世代: [provenance.md](provenance.md)
- 実証スクリプト: `../scripts/verify-version.ps1`
- CI: `../.github/workflows/windows-build.yml`（ビルド後に検証を実行）
