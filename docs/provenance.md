# 出自（Provenance）— 上流ベースと改変履歴

## 上流

- **上流リポジトリ**: NVIDIA RTX Remix Bridge —
  https://github.com/NVIDIAGameWorks/bridge-remix （MIT License、
  Copyright 2022-2023 NVIDIA CORPORATION & AFFILIATES）
- **ベースコミット**: `7dbbd371cb0bb92276f59536ef5f12b489b73550`
  （上流 `main`、2025-05-02、"Merge branch 'markh/deprecation' into 'main'"）
- 上流は deprecated であり、コードは dxvk-remix リポジトリの bridge フォルダ
  へ移動済みである旨が上流 README に記載されている。本リポジトリは上流の最終
  `main`コミットを改変基底とする。
- 本ソフトウェアは NVIDIA により公式に配布・推奨・提携されたものではない。
  NVIDIA の名称/商標は出所表示（attribution）目的でのみ使用する。

## ローカル系譜（検証済み世代）

公開リポジトリの `src/Bridge/` ツリーは、次の系譜の **gen4 検証済みソース状態**
（x86 正本）に対応する。コミットハッシュは開発履歴側の識別子であり、製品の
互換識別子（`remix-main+19a5cf77`）や製品アイデンティティ（PairId/SHA-256）
とは別物である。

| 段階 | 内容 |
|---|---|
| `7dbbd37` | 上流 bridge-remix `main` ベースライン |
| `aadb3eb` | ベースライン: windowed + vbmapped パッチ適用後の作業ツリー |
| `83eab16` | D3D9 エラー/デバイスロスト意味論の修正（P1-P5） |
| `5c61456` | const 正しさ・UID 修飾などの修正 |
| `19a5cf77` | queryfix: D3D9 クエリ NULL 参照修正 + 実 HRESULT 伝播（queryfix ペア専用プロトコル） |
| （作業状態） | gen2: resolved-presparam blob（`D3DPRESENT_PARAMETERS` 書戻し含む）、gen3: Reset/ResetEx 時のビューポート/シザース復元、gen4: `DrawIndexedPrimitiveUP` MinIndex 転送サイズ修正 |

- `19a5cf77` は**上流には存在しないローカルコミット**である（上流
  `bridge-remix` の object DB には存在しないことを実測確認）。
- gen4 検証済みソース状態には、上記の gen2/gen3/gen4 修正がすべて含まれる
  （各マーカーをソース実コンテンツで確認）。
- gen4 以降の観測専用（observation-only）診断コード（OBS 行列キャッシュ等）は
  **必要性が証明されていないため収録しない**（公開リポジトリの gen4 ツリーに
  含まれない）。機能変更と整理を混在させないため、製品動作には影響しない
  診断は製品ビルドに入れない。

## 主要な挙動修正（製品ターゲット）

1. **クエリ処理（queryfix）**: クエリレジストリの NULL 挿入によるクラッシュを
   防ぐ find ベース実装 + 実 HRESULT 伝播。未登録クエリの扱い。
2. **リセット時のビューポート/シザース復元（gen3）**: `Reset`/`ResetEx` 成功時
   にクライアント側暗黙 viewport/scissor をフルバックバッファへ復元。
3. **`DrawIndexedPrimitiveUP` MinIndex 修正（gen4）**: 配列先頭から
   `(MinIndex + NumVertices) * stride` バイト転送。64bit overflow ガードと
   ライタリング容量チェックを**コマンド構築前**に実行（拒否時に部分コマンドが
   キューに残らない）。空ドローは NumVertices サイズ転送を維持。
4. **D3D9 エラー/デバイスロスト意味論（P1-P5）**、const 正しさ修正。
5. **バージョン識別子の固定**: `remix-main+19a5cf77`（両ターゲット、.git/タグ
   有無不問）。根拠: [version-identity.md](version-identity.md)。

## 第三者成分（収録・非収録）

- **収録**: NVIDIA bridge-remix 改変（MIT）、Microsoft Detours 4.0.1 src
  （MIT、上流サブモジュールピン `734ac64899c44933151c1335f6ef54a590219221`、
  サンプル/テスト除外）、Tracy ヘッダークロージャ（BSD-3）、moodycamel
  ConcurrentQueue、SPSCQueue、DXVK 由来 config（zlib/libpng）、Boost 由来
  hash_combine（BSL-1.0）。詳細: [../THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md)。
- **非収録**: LZ4/rpmalloc/libbacktrace の実装（`TRACY_ENABLE` 条件付きで製品
  ビルドに未コンパイル）、上流サンプル/テスト/生成物、開発用診断コード。

## 再現実証

公開用ソースから独立してビルドした結果を、1.0.0-beta の配布候補（RC）と比較した。
クライアントとサーバーのコードセクション（`.text`）は、それぞれバイト単位で一致した。
ファイル全体ではクライアントに 9 バイト、サーバーに 8 バイトの差があり、いずれも
タイムスタンプとチェックサムに限られた。拡張 DLL の差はタイムスタンプと
.NET モジュール ID（MVID）に対応する計 19 バイトだった。

`bridge.conf` は RC が 324 バイト、独立ビルドが 316 バイトで、差は UTF-8 BOM の有無と
コメント 1 行のみ。設定キーと値は同じだった。インストーラーにはコメントを整理した
スクリプトや別のマニフェストも含まれるため、実行ファイル全体の一致は前提としない。

PairId と SHA-256 は各パッケージ内の組み合わせと内容を確認するためのもので、
異なるビルド間での動作の一致を保証するものではない。確認範囲は[試験ガイド](testing.md)を参照。
