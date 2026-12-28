# GModCore 0.1.88

**[iPad 用アプリをダウンロードする](https://github.com/Ikaring45/GModCore/releases/download/0.1.88/GarrysPAD-0.1.88-Playgrounds.swiftpm.zip)**　iPadOS 26 以降の Swift Playgrounds 向けです。初回は GitHub への接続が必要です。

1. 「ファイル」でアプリの ZIP だけを新しいフォルダに展開します。同名の書類を上書きしないでください。
2. `Garry's PAD.swiftpm` を Swift Playgrounds で開きます。GModCore 0.1.88 の取得後、▶ を押します。
3. コンテンツ選択で、手持ちの `GarrysPAD_Content_Playable.zip` を**展開せずに**選びます。

Git の取得でエラーが出る場合は [Swift ソース同梱版](https://github.com/Ikaring45/GModCore/releases/download/0.1.88/GarrysPAD-0.1.88-Sources.swiftpm.zip) を使えます。こちらを展開した書類名は `Garry's PAD Local.swiftpm` です。どちらにも同じ 0.1.88 の修正が入ります。ゲームのコンテンツ ZIP は別途必要です。

## 変更点

- iPad 上で作成された App と同じ配置に戻しました。起動ファイルとアイコンは書類の直下に置き、GitHub 依存版には Playgrounds の書類情報と 0.1.88 を指定した `Package.resolved` を同梱しています。
- Q メニューの色選択パネルが幅 0 のまま配置され、`DockMargin` で止まる問題を修正しました。
- 地表の2枚目のテクスチャ、反射マスク、SSBump、水面の UV と屈折、手元モデルと動的 Prop の材質・切り抜き影を更新しました。
- 車両の操舵・制動・変速・ブースト、流体の水面・流速・減衰、複数物体の接触・摩擦、横転した複合車体の挙動を修正しました。

## 既存のアプリを更新する場合

Swift Playgrounds で GModCore の依存を 0.1.88 に更新し、製品 `GModApp` を使います。パッケージ自体は iOS 16 以降が対象です。GitHub 依存版の書類は、初回の依存先を 0.1.88 に指定しています。後から依存の更新を手動で行うと、書類の指定範囲内で 0.1.88 より新しい版が選ばれることがあります。

## 確認範囲

Windows でゲーム側204件と描画の CPU 側15件を確認しました。C++ 版との軌跡比較は9群17,284点です。滑走時の接触タイミングなどに差が残ります。[比較結果と制限](https://github.com/Ikaring45/GModCore/blob/0.1.88/Docs/SourceParity.md) を参照してください。

物理 iPad の Swift Playgrounds 上での書類認識、初回の依存取得、実機での画面表示と操作感は未確認です。
