## Studioモデルと車両データ

Studioのメッシュ、ボーン、PHY形状、車両スクリプトを読み込みます。Xcode版はIVPの車輪とラグドールをStudioの姿勢に反映します。

### iPadのSwift Playgroundsで試す

1. [Playgrounds用のアプリZIP](https://github.com/Ikaring45/GModCore/releases/download/0.1.71/GarrysPAD-0.1.71-Playgrounds.swiftpm.zip) を「ファイル」で展開します。
2. `GarrysPAD-0.1.71-Playgrounds.swiftpm` をSwift Playgroundsで開いて実行します。初回はインターネットから `GModCore` の `0.1.71` を取得します。
3. 追加のゲーム素材が必要な場合は、手元の正規インストールから用意したコンテンツを選びます。PCのVPKやアドオンは同梱していません。

既存のAppを使う場合は、旧 `GarrysPAD-Source` 依存を外して `https://github.com/Ikaring45/GModCore.git` を追加し、バージョンを `0.1.71` に固定します。製品は `GModApp` です。MyApp.swiftはそのままで、ContentView.swiftを[こちら](https://github.com/Ikaring45/GModCore/blob/0.1.71/Apps/GarrysPADPlayground/ContentView.swift)に置き換えます。

### 実行環境と確認範囲

- iPad向けのパッケージはSwiftターゲットのみを使用します。車両とラグドールのIVPシミュレーションはXcode版で利用できます。Swift Playgrounds版では車両とラグドールの操作を隠しています。
- [Xcode用のSource・IVP版](https://github.com/Ikaring45/GModCore/releases/download/0.1.71/GarrysPAD-0.1.71-Xcode-Source-IVP.swiftpm.zip) は、Source 5198d80と対応するIVPをC++からビルドします。このZIPを開くにはMacのXcodeが必要です。
- 実機での動作、表示、操作と性能は未確認です。[チェックサム](https://github.com/Ikaring45/GModCore/releases/download/0.1.71/SHA256SUMS.txt) は両ZIPのSHA-256です。
