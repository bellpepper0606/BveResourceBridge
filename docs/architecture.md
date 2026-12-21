# アーキテクチャ

BVE ResourceBridge の構成・データフロー・有効化機構を詳述する。

## コンポーネント

| コンポーネント | ファイル | ビット数 | 役割 |
|---|---|---|---|
| BveEX 拡張 | `BveResourceBridge.Extension.dll` | managed (.NET Framework 4.x, AnyCPU) | BveEX (PluginHost) が BVE 起動時にロードする拡張。当該 Extension のコンストラクタは `MainForm.CreateDirectXDevices` の Harmony prefix 内で実行され、BVE の DirectX デバイス生成前に介入する。ガード通過後にブリッジクライアントを `LoadLibraryW` で別名明示ロード。有効化設定・PairId/SHA 検証・ログリダイレクト。 |
| ブリッジクライアント | `BveResourceBridge.x86.dll`（拡張が LoadLibraryW で別名明示ロード。`d3d9.dll` 名でのロードは試験プローブの経路であり製品経路ではない） | x86 | Detours によるインラインフックで D3D9 API を横取りし、コマンド/データを共有メモリ IPC へ転送。`.trex\NvRemixBridge.exe` を起動（GUID + BRIDGE_VERSION + 親 CommandLine を引数）。 |
| ブリッジサーバー | `.trex\NvRemixBridge.exe` | x64 | 実 D3D9 呼び出しを実行し、状態・結果をクライアントへ返す。親プロセスの環境を継承する（後述）。起動時引数の BRIDGE_VERSION を自ビルドの BRIDGE_VERSION_W と `wcscmp` 照合（不一致なら起動拒否）。 |
| 実行マニフェスト | `package.txt`（payload 内） | — | PairId とクライアント・サーバー・設定の SHA-256 をロード前に検証。 |
| 既定設定 | `.trex\bridge.conf` | — | 製品既定 `client.enableDpiAwareness = False` のみ。他キーは上流既定。 |

## 起動シーケンス

```
BveEX (PluginHost) が BVE 起動時に拡張をロード
  └─ Extension コンストラクタは MainForm.CreateDirectXDevices の Harmony prefix 内で実行
     （BVE 5.8 x86 以外、または版を取得できない場合はここで終了）
       └─ 有効化設定 %LOCALAPPDATA%\BveResourceBridge\config.txt を確認
            ├─ 不在/無効 → ブリッジクライアントをロードしない
            └─ 有効 + PairId 一致
                 └─ 対象 3 ファイルの SHA-256 を再計算し、package.txt と照合
                      └─ LoadLibraryW(BveResourceBridge.x86.dll)（別名明示ロード）
                           └─ クライアントが Detours によりインラインフックを張る
                                └─ 初回 D3D9 使用時に .trex\NvRemixBridge.exe を CreateProcess
                                     (引数: GUID, BRIDGE_VERSION, 親 CommandLine)
                                          └─ サーバーが BRIDGE_VERSION 照合 → 共有メモリ接続
```

- クライアントは自モジュールディレクトリの子として `.trex` を探索するため、
  クライアント（`BveResourceBridge.x86.dll`）は **payload 直下**に、サーバー
  （`NvRemixBridge.exe`）は**その直下の `.trex` 子フォルダ**に配置する。
- サーバーは x64 プロセスとして起動され、**親プロセス（BVE）の環境を継承する**
  （`CreateProcess` の `lpEnvironment=NULL` 動作、`src/util/util_process.cpp`）。
  拡張は `DXVK_LOG_PATH` / `DXVK_CAPTURE_PATH` を**プロセスローカル**
  （`EnvironmentVariableTarget.Process`）で `LoadLibraryW` 前に設定し、
  サーバーのログを `%LOCALAPPDATA%\BveResourceBridge\logs\` へリダイレクトする。

## ガード（Extension 側、介入前の安全条件）

1. x86 プロセスであること（クライアントは x86）。
2. 対象 EXE モジュール名（BveTs）であること。
3. **BVE Trainsim 5.8 のみ**。BVE6 では説明文の表示用にフラグを設定した後、
   ログの出力、設定の読み取り、ブリッジのロードを行わずに終了する。
4. `d3d9.dll` が未ロードであること（二重ロード禁止。既存プロキシの可能性を含む）。
5. プロセスモジュール列挙に失敗し安全性を証明できない場合は介入しない。

## IPC

- 共有メモリチャネル（上流 bridge 設計）: クライアント→サーバー方向のコマンド/
  データキューと、サーバー→クライアント方向のレスポンスキュー。サイズは
  `bridge.conf` の `clientChannelMemSize` 等で調整可能（製品既定は上流既定）。
- 転送サイズ境界: `DrawIndexedPrimitiveUP` は 64bit 演算で overflow を拒否し、
  ライタリング容量（`get_total_size()`）超過を**コマンド構築前**に `D3DERR_INVALIDCALL`
  で拒否する（部分コマンドがキューに残らない）。詳細は `tests/boundary/`。

## 有効化と設定

- 有効化設定ファイル: `%LOCALAPPDATA%\BveResourceBridge\config.txt`
  - `PackageDir=<payload の絶対パス>`
  - `PairId=<GUID>`
- 製品パッケージは有効化テンプレートを**意図的に同梱しない**（デプロイ/セット
  アップ処理が作成する）。
- 拡張による環境変数の変更はプロセス内に限る。本番用インストーラーによる
  アンインストール情報の登録とは別の処理である。

## 上流との関係

クライアント/サーバーは NVIDIA RTX Remix Bridge（bridge-remix）の改変版である。
上流のアーキテクチャ（D3D9 プロキシ + x64 サーバー + 共有メモリ IPC + Tracy
計装）を尊重し、BVE/BveEX 向けの不具合修正とバージョン識別子の固定のみを行う。
上流は deprecated（dxvk-remix の bridge フォルダへ移動済み、上流 README 記載）。
ベースコミットと改変履歴: [provenance.md](provenance.md)。
