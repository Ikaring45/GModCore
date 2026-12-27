## Swift版の車両とラグドール、複数鏡面、親子ブラシ

「物理」から車両やラグドールを配置できます。手元のゲームコンテンツに含まれるStudioモデルとPHY形状を読み込み、車輪の接地、サスペンション、変速、関節の動きをSwiftで計算します。

反射面ごとにカメラを分け、親子ブラシ、GLuaの描画命令、展開済みアドオンと非圧縮GMAD v3を扱います。Swiftでカメラ行列、視錐台、照明、衝突グループ、VGUIクリッピングを処理します。

### iPadのSwift Playgroundsで試す

1. [Playgrounds用のアプリZIP](https://github.com/Ikaring45/GModCore/releases/download/0.1.77/GarrysPAD-0.1.77-Playgrounds.swiftpm.zip) を「ファイル」で展開します。
2. `GarrysPAD-0.1.77-Playgrounds.swiftpm` をSwift Playgroundsで開いて実行します。初回はインターネットから `GModCore` の `0.1.77` を取得します。
3. 車両とラグドールを試す場合は、正規インストールの `garrysmod` と `sourceengine` を含む親フォルダをiPadに用意します。初期画面でマップを選び、「GarrysMod フォルダを選択」で親フォルダを指定します。PCのVPKやアドオンは同梱していません。

既存のコンテンツZIPを使う場合は、「ファイル」からZIPを選択します。アプリのZIPと違い、コンテンツZIPは展開せずに選びます。

既存のAppを使う場合は、旧 `GarrysPAD-Source` 依存を外して `https://github.com/Ikaring45/GModCore.git` を追加し、バージョンを `0.1.77` に固定します。製品は `GModApp` です。MyApp.swiftはそのままで、ContentView.swiftを[こちら](https://github.com/Ikaring45/GModCore/blob/0.1.77/Apps/GarrysPADPlayground/ContentView.swift)に置き換えます。

### 実行環境と確認範囲

- iPad向けのパッケージはSwiftターゲットのみを使用します。Swift版は独自の接触ソルバーを使うため、C++のIVP/Havanaと衝突結果や挙動に差があります。
- [Xcode用のSource・IVP版](https://github.com/Ikaring45/GModCore/releases/download/0.1.77/GarrysPAD-0.1.77-Xcode-Source-IVP.swiftpm.zip) は、Source 5198d80と対応するIVPをC++からビルドします。このZIPを開くにはMacのXcodeが必要です。
- [GitHub ActionsのXcode 16.4](https://github.com/Ikaring45/GModCore/actions/runs/51976892288) で、同一のSwiftソースを使ったiOS arm64向けホストの署名なしビルド、iPhoneOS向けMetalのコンパイルとリンク、Macの仮想GPUでの21個のパイプライン作成に成功しました。
- iPadのSwift Playgroundsでの読み込み、表示、操作と性能は未確認です。[チェックサム](https://github.com/Ikaring45/GModCore/releases/download/0.1.77/SHA256SUMS.txt) は両ZIPのSHA-256です。

Windowsのテストで、手元の `models/vehicle.mdl` で四輪の接地と変速、`models/player/urban.mdl` で14関節の動きを確認しました。これらのモデルは同梱していません。

信頼できるアドオンだけを有効にしてください。圧縮GMA、バイナリモジュール、Workshopの自動取得には対応していません。
