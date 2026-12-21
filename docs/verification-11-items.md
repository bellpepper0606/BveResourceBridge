# 保持項目（11 項目）の検証台帳

本リポジトリのソースが保持する 11 の挙動項目と、実装箇所・検証手段・状態の
一覧。検証状態は **静的確認**（コード・テストの存在と構造）と **実行確認**
を区別して記載する。「実行確認は実機要」は実 D3D9 ハードウェア/実 BVE での
確認を指し、本リポジトリの自動検証（CI・単体回帰）では行わない。

| # | 項目 | 実装箇所 | 検証手段 | 状態 |
|---|---|---|---|---|
| 1 | PrivateData 参照寿命 | `src/Bridge/src/client/d3d9_privatedata.h`（`PrivateDataFactory`: move-only エントリ・単一 GUID キーマップ。D3DSPD_IUNKNOWN 設定時にファクトリが自前参照を保持（AddRef）し、上書き/解放時に **exactly-once Release** されるため二重解放/dangling が起きない）、`d3d9_resource.h` / `d3d9_volume.cpp`（Set/Get/FreePrivateData がファクトリ経由） | 静的確認（AddRef/Release 所有権セマンティクス・コード構造） | 静的確認済み。実行確認は実機要 |
| 2 | CreateQuery 能力照会・生成結果伝播 | `src/Bridge/src/client/d3d9_device.cpp`（CreateQuery フック）、`src/Bridge/src/server/main.cpp`（クエリ生成と HRESULT 伝播） | 単体回帰 `tests/unit/qfix_unit4.cpp` は **QueryRegistry（find ベース）とGetData ペイロードゲーティング補助**を最小の偽 `IDirect3DQuery9` で検証する。**CreateQuery の実経路／HRESULT 伝播そのものは単体98では対象外**（静的確認のみ） | 静的確認済み。CreateQuery 実経路/HRESULT は単体対象外＝実機確認対象 |
| 3 | 未登録クエリの扱い | `src/Bridge/src/server/main.cpp`（クエレジストリの find ベース実装、未登録時 NULL 挿入防止） | 単体回帰（未登録クエリの決定表） | 静的確認 + 単体試験 |
| 4 | D3DPRESENT_PARAMETERS 書戻し | `src/Bridge/src/client/d3d9_device.cpp`（Reset 時の書戻し） | 単体試験でパラメーターの往復を確認。描画回帰で Reset 系列（S14 群）を実行 | 単体・合成描画で確認。実 BVE は未確認 |
| 5 | hDeviceWindow サイズ | `src/Bridge/src/client/d3d9_device.cpp`（hDeviceWindow からのクライアント矩形） | 静的確認 | 静的確認済み |
| 6 | Reset 後 Viewport | `src/Bridge/src/client/d3d9_device.cpp`（Reset/ResetEx 成功時の暗黙 viewport/scissor 復元、gen3） | 描画回帰 S14 系列 | 標準 D3D9 の描画結果と一致 |
| 7 | DrawIndexedPrimitiveUP MinIndex | `src/Bridge/src/client/d3d9_device.cpp`（配列先頭から `(MinIndex+NumVertices)*stride` 転送、gen4） | 描画回帰・境界試験（大容量 INDEX32 を含む） | 合成描画で確認 |
| 8 | 転送サイズ境界 / overflow | `src/Bridge/src/client/d3d9_device.cpp`（コマンド構築前に 64bit 演算で容量を確認） | 過大スパン積・PrimitiveCount 上限・容量超過の拒否と直後の通常描画 | 境界試験 8 件合格 |
| 9 | DPI awareness | `client_options.h` の既定は true。`d3d9_lss.cpp` では PerMonitor（値 2、PerMonitorV2 ではない）を要求する。`shcore.dll` が読み込め、関数が見つからない場合だけ `SetProcessDPIAware` を使う。 | `scripts/package-templates/bridge.conf` は `client.enableDpiAwareness = False` のため、この機能からプロセスの DPI 設定を変更しない | 静的確認済み |
| 10 | BVE6 非干渉 | `src/Extension/ExtensionMain.cs` で BVE 5.8 x86 以外はログ・設定処理の前に終了。BVE6 では説明文の表示用にフラグを設定 | [模擬ホストでの試験と IL 検査](testing.md) | 127 項目と IL 14 項目合格。実 BVE6 は未確認 |
| 11 | PairId / hash 検証 | `src/Extension/BridgeLoaderCore.cs` は実行時に PairId と client/server/conf の SHA-256 を照合。不一致ならロードを中止する。[上位マニフェスト](version-identity.md)はインストーラーのビルド時に照合する | 静的確認 + パッケージ生成時の再計算照合（`assemble-package.ps1`） | 静的確認 + 生成時照合済み |

## 固定値と外部参照の確認

公開リポジトリに以下が残っていないことを走査で確認した（パターン:
個人パス・SID・旧世代ハッシュ・研究ディレクトリ参照・外部プロジェクト
資料参照・外部ソース行引用）:

- 個人名・ユーザー名・SID・個人クラウド同期パス: **なし**（残留走査 0 hit）。
- 旧世代の固定ハッシュ（旧クライアント/サーバー/拡張の SHA-256・旧 PairId）:
  **なし**。試験ランナーの固定値はパラメータ化され、境界試験は `-ExpectClientSha` /
  `-ExpectServerSha` の両指定が必須。
- 研究ディレクトリ・実行ログ・凍結アーティファクトへの参照: **なし**。
- 外部プロジェクト資料（レビューコメント・非収録ドキュメントパス・外部ソース
  行引用）への参照: **なし**（コメントから除去済み、走査 0 hit）。
- 製品既定設定 `bridge.conf` には `client.enableDpiAwareness = False` のみ
  （他は上流既定）。固定ハッシュ・固定パスなし。
- バージョン識別子 `remix-main+19a5cf77` は意図的な固定値（互換識別子。
  根拠は [version-identity.md](version-identity.md)）。

## 実機試験との分離

実 GPU / 実 BVE を要する項目は CI の自動検証では実行しない。ただし境界試験（8）と
描画回帰（S14 含む 52）は参照機でローカル実行済みであり、実 BVE 本体（BVE6 含む）の
起動確認は行っていない。本ドキュメントの
「静的確認済み」はコード・テストの存在と構造の確認までを意味し、実機での
実行確認を代替しない。
