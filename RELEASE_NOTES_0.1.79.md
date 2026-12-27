## 0.1.79　iPad の Swift Playgrounds でのビルド修正

`0.1.78` で表示された `The package access level ... requires a package name` の原因となる宣言10か所を修正しました。コンパイラに `-package-name` を渡せない環境でも、エンジンからゲームセッションへ必要な情報を渡せます。アプリ側でのフラグ設定は不要です。

### 既存の App を更新する場合

1. 追加済みの `GModCore` を **0.1.79** に更新します。古い版に固定されている場合は依存関係の `GModCore` だけを外し、`https://github.com/Ikaring45/GModCore.git` をバージョン `0.1.79` で追加します。
2. 製品は `GModApp` です。[ContentView.swift](https://github.com/Ikaring45/GModCore/blob/0.1.79/Apps/GarrysPADPlayground/ContentView.swift) が `GModMainView()` を表示する構成ならコードの変更は不要です。

### 新しく開く場合

- [同梱版 ZIP](https://github.com/Ikaring45/GModCore/releases/download/0.1.79/GarrysPAD-0.1.79-Offline.swiftpm.zip) は Git の取得もパッケージの追加も不要です。iPad の「ファイル」で展開し、`GarrysPAD-0.1.79-Offline.swiftpm` を Swift Playgrounds で開きます。
- [小容量版 ZIP](https://github.com/Ikaring45/GModCore/releases/download/0.1.79/GarrysPAD-0.1.79-Playgrounds.swiftpm.zip) は初回ビルド時に GitHub から `GModCore` の `0.1.79` を取得します。
- ▶ → **gm_flatgrass → ゲームを開始 → 組み立て → ドミノ** で試せます。[工作の操作ガイド](https://github.com/Ikaring45/GModCore/blob/0.1.79/Docs/SwiftSandbox.md)も参照できます。

物理演算、描画、同梱マップは 0.1.78 と同じです。Windows の Swift コンパイラでパッケージ名を指定せず、修正前のエラー10件を再現し、修正後のエンジンが型検査を通ることを確認しました。iPad 実機の Swift Playgrounds での動作は未確認です。
