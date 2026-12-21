# BveEX ランタイムとライセンス

## ランタイム

- 本製品は **BveEX（2.0 系）** の拡張機能として動作する。検証済みターゲット:
  BveEX 2.1.51225.1（PluginHost 2.0.50204.1）、BVE Trainsim 5.8.7554.391（x86）。
- 拡張 DLL（`BveResourceBridge.Extension.dll`）は `<BveEx>\2.0\Extensions\`
  **直下**に 1 つの managed DLL として配置する。
- 拡張のビルドには参照 DLL `BveEx.PluginHost.dll` が必要。これは**本リポジトリ
  に同梱しない**（第三者アセット）。合法に入手した参照 DLL のパスを
  `scripts/build-all.ps1 -PluginHostRef <path>` で指定する。
- .NET Framework 4.x は Windows / BveEX 側が提供する（csc.exe は inbox）。

## BveEX のライセンス（本製品の MIT 許諾とは独立）

- BveEX 公式ライセンス案内では、BveEX および BveEx.PluginHost 本体の標準ライセンスは
  **PolyForm Noncommercial License 1.0.0 に基づく**。
- 本ソフトウェアは BveEX / BveEx.PluginHost の**いかなる部分も同梱しない**。
  それらは各提供元の商品であり、ユーザーが公式ソースから別途インストールする。
- BveEX 公式ライセンス案内には標準（PolyForm Noncommercial License 1.0.0）と
  特殊（個別の案件による使用許諾）の 2 体系が示されています。詳細・商用利用は
  公式案内をご確認ください。BveEX の利用条件は BveEX 本体に独立して適用され、
  本プラグイン自作部分の MIT ライセンスには影響しません。
- 必要に応じて BveEX 公式窓口へお問い合わせください。
  - 公式ライセンス案内: https://bveex.okaoka-depot.com/support/license
  - PolyForm 原文: https://polyformproject.org/licenses/noncommercial/1.0.0
- **BveEX の条件は本プロジェクトの MIT License とは独立している。**
  本プロジェクトの MIT License は本プラグインの自作部分にのみ適用され、
  **BveEX 本体（BveEx.PluginHost 等）の利用を許諾するものではありません。**
- 本プラグインの自作部分については、ResourceBridge 作者への個別許諾の申請は
  不要です（MIT の条件内）。

## BVE Trainsim

- BVE Trainsim 5.8（x86）も非同梱。ユーザーが公式ソースからインストールする。
- 拡張のガードにより、BveVersion.Major == 6（BVE6 系）環境では介入せず
  load-only・no side effects となる（BVE6 非干渉）。