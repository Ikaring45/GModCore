## 0.1.78　iPadで遊ぶ工作サンドボックス

[**iPad 用の同梱版をダウンロード**](https://github.com/Ikaring45/GModCore/releases/download/0.1.78/GarrysPAD-0.1.78-Offline.swiftpm.zip)

1. iPad の「ファイル」で上の ZIP をタップして展開し、`GarrysPAD-0.1.78-Offline.swiftpm` を Swift Playgrounds で開きます。アプリに必要な Swift ソースと同梱マップが入っています。パッケージ URL の追加は不要です。
2. ▶ を押して **gm_flatgrass → ゲームを開始 → 左上の「組み立て」→ ドミノ**。英語なら右上の「日本語」で切り替えられます。
3. 戻る矢印で撤去し、次は「3段積み」にブロックを投げてみてください。フォルダボタンからマップごとに1作品を保存できます。

### 今回の変更

- 木箱、板、鉄骨、パネル、ブロック、ドラム缶を生成し、移動、回転、固定、投擲、複製、削除できます。
- 溶接、ロープ、回転軸、球関節、スライド、角度制限、滑車で組み立てられます。上限は32パーツ、64接続です。
- 物体をつかんだときの回転と追従、同時衝突、転がり、接触の安定性、浮力や拘束の処理をSwiftで更新しました。追加コンテンツなしで `gm_flatgrass` と `gm_construct` を開始できます。
- [操作ガイド](https://github.com/Ikaring45/GModCore/blob/0.1.78/Docs/SwiftSandbox.md)に、振り子の作り方、保存と復元、設置条件をまとめました。

### GitHub からパッケージを取得する場合

[小容量の App Playground](https://github.com/Ikaring45/GModCore/releases/download/0.1.78/GarrysPAD-0.1.78-Playgrounds.swiftpm.zip) は初回ビルド時に `GModCore` の `0.1.78` を取得します。既存の App の場合は旧 `GarrysPAD-Source` を外し、`https://github.com/Ikaring45/GModCore.git` を追加してバージョンを `0.1.78` に固定し、製品 `GModApp` を選択します。[ContentView.swift](https://github.com/Ikaring45/GModCore/blob/0.1.78/Apps/GarrysPADPlayground/ContentView.swift) を使用できます。Git の取得エラーが出た場合は上の同梱版で試せます。

### 検証と制限

Windows で2マップのゲームセッションを起動し、選択した274件のテストが通りました。Apple 向けの構成から C/C++ ターゲットを除いています。iPad 実機での Swift Playgrounds の起動、描画、操作、性能は未確認です。

建材と不足時の代替素材は独自作成です。車両やラグドールの実モデルには手元の正規ゲームデータが必要です。Steam の VPK やモデルは含みません。物理挙動には元の IVP との差が残ります。
