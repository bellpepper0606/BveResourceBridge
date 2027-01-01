# 試験ガイド

実装済み・収録済みの試験一覧と実行手順。境界試験と描画回帰はそれぞれ実 D3D9 /
実 GPU を要するため CI と分離しており、参照機でローカル実行済み（境界 8・描画
S14 含む 52）。これらの自動試験では実 BVE 本体を起動していない。候補ペアの
実機確認は別途ユーザーの実機で実施済み（第 6 節末尾参照）。ここで記載する手順は
各試験の実行方法を示す。

## 1. 単体回帰（共有ヘッダ・98 チェック）— CI 実行可

`tests/unit/qfix_unit4.cpp` — 実 D3D9 ランタイム・ブリッジ起動・実デバイスなしで、
サーバー側 QueryRegistry（未登録クエリの NULL 挿入によるクラッシュを防ぐ find
ベース実装）、クライアント/サーバー共通の GetData ペイロードゲーティング
ヘルパ、presparam（D3DPRESENT_PARAMETERS）書戻し往復を決定表として検証する。
テスト用の `IDirect3DQuery9` を使用する。実際の CreateQuery 呼び出しと HRESULT の伝播は対象外。

```cmd
cd tests\unit
build-and-run-unit.cmd        :: x64 MSVC /MT でビルドして実行
```

- 期待: 98 チェック / 0 失敗、exit code 0。
- 期待チェック数は 98。本リポジトリでは全チェックの PASS/FAIL とチェック数
  を stdout に出力する。

## 2. 転送サイズ境界試験（境界プローブ）

`tests/boundary/boundary_probe.cpp` — `DrawIndexedPrimitiveUP` の境界動作を
検証する（x86、実 d3d9 が必要）:

- 過大頂点スパン積（>UINT32_MAX）、`PrimitiveCount > 0x55555554`、
  リング容量超過の要求がそれぞれ `D3DERR_INVALIDCALL` で**読み出し前に**
  拒否されること。
- 拒否直後の通常ドローが正しく描画されること（キュー整合）。
- 有効な大容量 INDEX32 転送が受け入れられ end-to-end で描画されること。

```cmd
cd tests\boundary
build-boundary.cmd            :: boundary_probe.exe をビルド
pwsh -File run-boundary.ps1 -ClientDll <d3d9.dll> -ServerExe <NvRemixBridge.exe> -ExpectClientSha <sha256> -ExpectServerSha <sha256>
```

- 実行にはビルド済みクライアント+サーバーのペアと実 D3D9 が必要。
  修正版クライアントのみで意味を持つ（固定設定）。Stock d3d9 では過大ケースを
  実行しない（範囲外読み出しになるため）。
- 入力は実行前に SHA-256 検証（`-ExpectClientSha` / `-ExpectServerSha` は
  両方必須の指定で固定一致）、コピー後・実行後の再照合、実行元ファイル不変性を無条件検証。
- 判定: stdout の `RESULT: ALL-PASS` + exit 0。

## 3. 自動描画回帰（52 ケース）— 実 GPU が必要

`tests/render-regression/render_regression.cpp` は同じ実行ファイルを使って、
標準 D3D9 とブリッジの描画結果を比較する。頂点とインデックスは全ケースで
テスト内で合成する。BVE の呼び出し方に合わせ、FVF 0x112・stride 32・INDEX16/32・
UP ドローの `MinIndex=FaceStart*3` などを試す。`d3dx9_43.dll` は実行時にのみ必要。

```cmd
cd tests\render-regression
pwsh -File run-render-regression.ps1 -Gen4PayloadDir "..\..\..\build-output\package\payload" -SkipGen3
```

- `-Gen4PayloadDir`（必須）はパッケージの `payload\` ディレクトリを指す:
  package.txt・クライアント DLL・`.trex\{NvRemixBridge.exe, bridge.conf}` が
  **直下**に存在する（`payload\` / `extension\` サブフォルダを持つパッケージ
  ルートではない）。組み込み既定なし。任意で SHA-256/PairId の固定一致可
  （`-Gen4ClientSha` 等）。比較用の旧世代ペアは同梱しないため、上の例では
  `-SkipGen3` で旧世代との比較だけを省略する。試験用プログラムは自動でビルドされる。
- マトリックス: stock 2 回キャプチャ+安定性比較 → ブリッジペアキャプチャ+
  stock 比較（52 ケース全一致ゲート）→ コンパレータ健全性ネガティブ試験。
- 実 GPU を要するため CI からは除外（実行は行わない）。
- 実 BVE 実体・参照 DLL・実機ログはリポジトリの試験に入れない。

## 4. BVE6 非干渉

`tests/bve6-neutral/Invoke-Bve6Neutral.ps1` は、対象 DLL の SHA-256 を照合し、
拡張の中間言語（IL）を検査した上で、模擬ホストなどを隔離プロセスで実行する。
実際の `%LOCALAPPDATA%\BveResourceBridge` は、試験前後に変更がないことを確認するため
読み取りのみ行う。外部参照の準備と引数は[非干渉試験の手順](../tests/bve6-neutral/README.md)を参照。

模擬試験は 127 項目、IL 検査は 14 項目すべて合格し、18 プロセスが正常終了した。
**BVE 本体は起動していない**ため、実際の BVE6 での動作確認とは区別する。

## 5. バージョン識別子実証

`scripts/verify-version.ps1`（生成 version.h + 両 PE + 負チェック）。
CI のビルドジョブで実行する。

## 6. D3D9 互換回帰（16 ケース）

`tests/d3d9-compat/d3d9_compat.cpp` は新規の自己完結型互換回帰スイート。1 つの
x86 試験プログラムから実際の `IDirect3D9`/`IDirect3DDevice9` API を直接駆動し、
D3D9 置換実装が再現すべきリソース管理セマンティクス（テクスチャ自動段数と
レベル別寸法、レンダーターゲット保持、カメラ監視スタイルの RT+DSS 入れ替え
フロー、RT 切替後のビューポート状態（シザーは記録のみ）、クリア/トランスフォーム往復）を
検証する。BVE ではなく BVE/プラグインコードはロードせず、第 3 節の 52 ケース
自動描画回帰とは独立している。

```powershell
cd tests\d3d9-compat
.\build-d3d9-compat.cmd <builddir>   # x86 MSVC ビルド（出力は指定 builddir の下のみ）
.\run-d3d9-compat.ps1 -Exe <builddir>\bin\d3d9_compat-x86.exe -Stock   # 標準 d3d9.dll 基準
.\run-d3d9-compat.ps1 -Exe <builddir>\bin\d3d9_compat-x86.exe `
    -ClientDll <d3d9.dll> -ServerExe <NvRemixBridge.exe> `
    -ExpectClientSha <sha256> -ExpectServerSha <sha256>
```

`-Exe` は省略するとスクリプトと同一ディレクトリの exe を探索するが、ビルド出力は
`<builddir>` 配下にあるため、上記のように明示指定するのが確実である。

16 ケースすべては**標準 D3D9 の実測基準**で判定する（自動段数は
`floor(log2(max(w,h))) + 1`、RT 切替でビューポートは新ターゲット全幅へ、
元の面への復帰時はフルバックバッファ等）。実測値は常に出力され、乖離はケース単位で
報告され黙認されない。各実行は新しい `d3d9-compat-run-<timestamp>`
ディレクトリに書き出す。

実測結果: 旧 1.0.0-beta ペアは 6 ケースが FAIL = 生成系 4（tex-np-320x240 /
tex-np-240x320 / tex-pre-p2-511（511x511）の CreateTexture が 0x8876086C、
cam-flow も同じ段のテクスチャ生成で停止）+ viewport 判定 2（same-rt /
vp-custom: RT 切替後のビューポートが未追従）。シザーは記録のみで判定には
含めない。新 1.0.1-beta ペアは 16/16 PASS・標準との差分 0。スイートは
`SetRenderTarget(0, NULL)` を呼び出さず、復元は `GetRenderTarget(0)` で事前に保存した面に対して行う。

実機確認（上記自動試験とは別にユーザーの実機で実施）:

1. 初回: BVE Trainsim 5.8 で既存導入済みの 1.0.0-beta 拡張を据え置き、payload だけを
   1.0.1-beta の候補ペアに差し替えた構成で、複数の描画先を用いる車両拡張を併用して
   正常動作の報告があり、拡張ログで `status=Loaded`（候補クライアント/サーバーの SHA-256
   と PairId 完全一致）を確認。
2. その後の製品版確認: 製品インストーラー（完了ダイアログ追加前のビルド）による
   1.0.0-beta から 1.0.1-beta への上書き更新で、インストーラーの完了、設定の引き継ぎ
   （バックアップ保持）、新版拡張（バージョン 1.0.1.0）、正規の導入先からの `Loaded`、
   BVE/ブリッジの正常終了を確認。
3. 最後にインストーラーへ完了通知ダイアログを追加し、最終 Setup を再ビルド。同梱の
   配布入力 18 点が検証済みビルドと一致すること、サイレント実行時は条件分岐でダイアログが
   抑制されることを確認した。最終 Setup（ダイアログ付き）自体は実行していない。

ケース表・判定規則・範囲外は `tests/d3d9-compat/README.md` を参照。

## 7. 大容量サーフェス転送（17 ケース）

`tests/large-transfer/` は、通信リング（既定 96 MiB）を超える大きさのサーフェスを
正しく転送できるかを確認する独立スイートである。描画面のデータは `UnlockRect` で
サーバーへ送られ、READONLY の `LockRect` で読み戻されるが、どちらも固定長のリングを
通るため、1 コマンドで運べる量には上限がある。

```powershell
cd tests\large-transfer
.\build-large-transfer.cmd <builddir>   # x86 MSVC ビルド（出力は指定 builddir の下のみ）
.\run-large-transfer.ps1 -Exe <builddir>\bin\large_transfer-x86.exe -Stock
.\run-large-transfer.ps1 -Exe <builddir>\bin\large_transfer-x86.exe `
    -ClientDll <d3d9.dll> -ServerExe <NvRemixBridge.exe> `
    -ExpectClientSha <sha256> -ExpectServerSha <sha256>
```

判定は**バイト単位の比較**である。32/64/128/256 MiB の 4 サイズに加え、単一ブロブ
上限の前後、分割境界の余り、部分矩形、オフスクリーンサーフェス、ブロック圧縮、
`D3DLOCK_DISCARD` の連続、リング折り返し、連続生成・解放・再生成、通常サイズの
性能を確認する。全サーフェスの応答が応答リングに収まらない場合は、サーバー側で
64×64 の領域を小さなサーフェスへ `StretchRect` で写してから読み戻し、その内容を
比較する。

実測: 製品ペア・標準 D3D9 の双方で 17/17 PASS。旧ペアでは 128 MiB のケースで
`clientChannelMemSize` のバッファ超過メッセージが出てホストが停止することを再現し、
本版で解消することを確認した（`tests/large-transfer/README.md`）。

## 試験に含めないもの

- 配布候補のバイナリ、試験出力、実機ログは同梱しない。
- インストーラーは隔離したダミー環境で、旧版で通常の TestBuild を用いて新規導入・同版再導入・撤去を確認した。
  この検証は 1.0.0-beta から 1.0.1-beta への更新試験ではない。完了ダイアログ追加後の最終
  Setup は実行していない（実機での製品インストーラーの実行確認は第 6 節を参照）。
