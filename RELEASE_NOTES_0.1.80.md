## 0.1.80　メニュー、ロード画面、マップ素材と手持ち武器の復帰

これまで使っていた **`GarrysPAD_Content_Playable.zip` をそのまま使えます**。ゲーム本体の素材はリリースに含まれません。

1. Swift Playgrounds の既存の App では、`https://github.com/Ikaring45/GModCore.git` を **0.1.80** に更新し、製品 `GModApp` を使います。[ContentView.swift](https://github.com/Ikaring45/GModCore/blob/0.1.80/Apps/GarrysPADPlayground/ContentView.swift) が `GModMainView()` を表示していれば、コードの変更は不要です。
2. ▶ を押して、初回は「ファイル」で **`GarrysPAD_Content_Playable.zip` を展開せずに選びます**。保存済みのアクセス権が有効なら自動で開きます。
3. Home から新規ゲームを開き、`gm_construct` または `gm_flatgrass` を選んで開始します。ロード画面を経て、ゲーム内で Q と C を使えます。

新しい App を開く場合は [Swift ソース同梱版](https://github.com/Ikaring45/GModCore/releases/download/0.1.80/GarrysPAD-0.1.80-Sources.swiftpm.zip) か [小容量の GitHub 依存版](https://github.com/Ikaring45/GModCore/releases/download/0.1.80/GarrysPAD-0.1.80-Playgrounds.swiftpm.zip) をダウンロードします。**アプリの .swiftpm.zip だけを展開**し、出てきた .swiftpm を開いて手順 2 に進みます。ソース同梱版なら Git の取得は不要です。

### 修正内容

- ZIP 未選択時の簡易マップ起動と Build / Physics / Grab の独自ツールバーを撤去しました。ZIP 内の `menu.html` と `loading.html` を検証し、以前の Home とロード画面を使います。
- 自動生成していた草、レンガ、水面などの代替素材を外しました。BSP の素材名から、マップ内のファイルと ZIP 内の VPK にある VMT / VTF を読みます。
- 草地の境目で混ぜる2枚目の画像まで保持できるよう、基本素材を先に読み、同じ VTF のデータを共有します。ワールド用画像の保持上限は128 MiBから160 MiBへ変更しました。
- Q / C を開き直した際に、寸法が変わらないメニュー項目を毎フレーム再配置する問題を修正しました。
- プレイヤー生成時のモデル情報の読み取りと武器選択を修正しました。初期装備は以前の画面に合わせて Toolgun に設定しています。武器リストには取り付けたコンテンツの定義を使います。

Windows で実際の Playable ZIP を使い、両マップでプレイヤー生成、13 種類の武器切り替え、Q / C の開閉を確認しました。カメラは選択できますが、手元モデルの頂点データがありません。12 種類で手元のモデルデータを確認しています。水面の UV88 形式は未対応で、ZIP 内の法線マップを使います。今回の iPad 実機での表示と操作は未確認です。
