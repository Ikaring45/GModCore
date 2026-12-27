## 0.1.81　カメラと水面・水中の描画

これまで使っていた **`GarrysPAD_Content_Playable.zip` をそのまま使えます**。ゲーム本体の素材はリリースに含まれません。

1. Swift Playgrounds の既存の App では、`https://github.com/Ikaring45/GModCore.git` を **0.1.81** に更新し、製品 `GModApp` を使います。[ContentView.swift](https://github.com/Ikaring45/GModCore/blob/0.1.81/Apps/GarrysPADPlayground/ContentView.swift) が `GModMainView()` を表示していれば、コードの変更は不要です。
2. ▶ を押して、初回は「ファイル」で **`GarrysPAD_Content_Playable.zip` を展開せずに選びます**。保存済みのアクセス権が有効なら自動で開きます。
3. Home から新規ゲームを開き、`gm_construct` または `gm_flatgrass` を選んで開始します。ロード画面を経て、ゲーム内で Q と C を使えます。

新しい App を開く場合は [Swift ソース同梱版](https://github.com/Ikaring45/GModCore/releases/download/0.1.81/GarrysPAD-0.1.81-Sources.swiftpm.zip) か [小容量の GitHub 依存版](https://github.com/Ikaring45/GModCore/releases/download/0.1.81/GarrysPAD-0.1.81-Playgrounds.swiftpm.zip) をダウンロードします。**アプリの .swiftpm.zip だけを展開**し、出てきた .swiftpm を開いて手順 2 に進みます。ソース同梱版なら Git の取得は不要です。

### カメラの操作

- 武器選択で Camera を選び、**ALT を押しながら視点パッドを上下**に動かすとズーム、**左右**に動かすとロールが変化します。RELOAD で元に戻せます。
- FIRE はカメラの撮影要求を送り、Metal のフレームをアプリの `Documents/screenshots` に JPEG で保存します。SwiftUI のタッチボタンは写りません。ファイルアプリでの保存先の見え方はホストによって異なります。
- 旧版の「カメラの頂点データが不足」という説明を訂正します。使用パックの一人称用 `c_arms_animations.mdl` は描画用の部品を持たないリグです。カメラ使用中は手と手元のモデルを描画せず、三人称用モデルの指定は保持します。

### 水面と水中

- 水上と水中で `$bumpmap` の符号付き UV88 と法線を別々に読み、VTF のミップを保持します。通常の Water は `$scroll1` と `$scroll2` を使って法線を3回サンプルします。Water_DX80 の変位には DuDv を使います。
- `gm_construct` の水中では、指定された Refract 素材でワールドの映像に歪みとぼかしを適用し、その後に一人称モデルと HUD を描きます。

Windows でカメラの入力、撮影要求、実 ZIP の水関連 VTF 4枚の全9ミップ、水中ポリゴン68面の重心判定を検査しました。iPad 実機の Swift Playgrounds での表示と JPEG 保存、Source との画素単位の一致は未確認です。
