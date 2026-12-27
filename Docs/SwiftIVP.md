# iPad 検証版の Swift 物理エンジン

## 起動手順

1. `GarrysPAD-SwiftIVP.swiftpm.zip` を iPad の「ファイル」に転送し、タップして展開する。
2. 展開した `GarrysPAD-SwiftIVP.swiftpm` を Swift Playgrounds で開く。検証版には既存のパッケージ URL を追加する必要はない。
3. 実行ボタンを押す。起動したら、まず平地で箱の落下と停止を確認する。ログに `Swift IVP integration, fixed step 15 ms` と地形情報が出れば、セッションが Swift の物理実装を選んでいる。

対象は iPadOS 16 以降。アプリの表示バージョンは元の 0.1.77 のままで、作業ブランチは `codex/ivp-swift`。公開タグは変更していない。ZIP には既存のリソースとライセンス表記を収録した。実モデルを使う Windows テストで参照した Steam のモデルは同梱していない。

Windows で ZIP の整合性、SwiftPM の依存関係、共通層の `GModGameSession` のビルドを確認した。SwiftPM の確認時は Windows 用の実行ファイル定義が選ばれる。AppleProductTypes の iOS アプリ定義、SwiftUI、Metal、iPad 実機でのビルド・起動・フレームレートは未確認。

## 実装の範囲

| ファイル | 処理 |
| --- | --- |
| `SourceSwiftIVPCore.swift` | 15 ms の時間管理、重心と姿勢、慣性、重力、空気抵抗、減衰、速度制限、単体のスリープ |
| `SourceSwiftIVPWorld.swift` | BSP の VPHY 読み込み、静的地形、移動・回転・親子ブラシ、液体領域 |
| `SourceSwiftIVPFluid.swift` | 水面で面を切り分けた体積・浮心の計算、流体抵抗、トルク、周囲の水流 |
| `SourceSwiftIVPVehicle.swift` | レイキャスト式サスペンション、左右の荷重調整、操舵、駆動、制動、車輪の回転 |
| `SourceSwiftIVPArticulation.swift` | ラグドールの関節反力、ヒンジ、ねじれと振れの制限、位置ずれの補正 |
| `SourceDeterministicPhysicsEnvironment.swift` | 動体間の相対移動による衝突検出、接触解決、ブラシの補間、状態の巻き戻し |

`GModPlayableSession` は Swift 版でも `supportsStudioPhysics` を使って地形を読み込む。`usesNativeIVP` は C++ が実行されているときだけ真になる。検証用アプリは AppModule、GModApp、GModMetal、GModEngine、GModGameSession、GModGameAssets、GModLua の計 7 ターゲットで、外部パッケージ・C/C++ ターゲット・バイナリターゲットは 0 件。比較用の C++ は Tools 以下に分離してある。

同梱の `gm_construct` で 24 個、`gm_flatgrass` で 17 個の静的ソリッドを読み込んだ。対象 BSP のハッシュが一致しないときは BSP の形状から変換する。親モデル `*3` に追従する `*1` が 3 箱を押した試験では、各箱の動き出しは順に 4、6、9 ステップ目だった。

## C++ 版との比較

Windows で手元の PADIVP をビルドし、同一入力の軌跡を照合した。位置差は同じステップの 3 次元位置の距離で、単位は Source のインチ。姿勢差は符号の異なる同一の四元数を考慮して求めた。下表は各条件での最大値。2,910 は比較したステップ数であり、個々の一致を保証する合格件数には含めない。

| 条件 | ステップ | 最大位置差（インチ） | 観測 |
| --- | ---: | ---: | --- |
| 単体、抵抗、減衰、慣性、速度上限など | 1,440 | 0.015625 | 速度上限の試験を除くと最大 0.000550。静止試験は両方とも 40 ステップ目にスリープ |
| 平面上のレイキャスト車両 3 条件 | 870 | 0.000397 | 全ステップでギアが一致。車輪の荷重差は最大 1.23 N |
| 2 剛体の関節 3 条件 | 120 | 0.0000375 | 姿勢差は最大 0.000182 度。多関節全体の一致は未確認 |
| 床へ箱を落下 | 160 | 6.05583 | 姿勢差は最大 97.12 度。接触数とスリープの時期にも差がある |
| 水中で浮力あり | 160 | 10.7399 | 姿勢差は最大 177.04 度。16 ステップ時の高さは Swift が −174.369、C++ が −174.467 |
| 水中で浮力なし | 160 | 0.000245 未満 | 重力による沈下を確認 |

床に落とした箱の最終中心高さは C++ が約 11.81、Swift が約 8.50。Swift 側では水平に止まった。現在の接触解決には分離軸判定と独自の反力計算を使う。IVP_Mindist、継続的な摩擦接触の管理、回転を含む連続衝突判定、接続された剛体群の休止、Havana のロープ・固定拘束を含む全制約系は未移植部分がある。水中での面の選択と力の積算にも差がある。

## 回帰試験

Windows で物理関連の XCTest 114 件、Swift Testing 106 件、手元の実モデルを使った Studio 10 件が通過した。プロジェクト全体の全テストを表す数ではない。新規の Swift IVP テストは 10 件。既存 9 ファイルの試験では、慣性の kg·m² と距離のインチの換算、空気抵抗などの前提を更新した。床や水中の試験は初期の高さや静止などを確認しており、後半の軌道が異なる場合でも通る。

実モデルはローカルの `models/vehicle.mdl` と `models/player/urban.mdl` を参照した。関節の最大ずれは物理座標で約 1.00 インチ、描画用の骨行列で約 0.002 インチ。画面上の見え方は検証していない。ラグドールを車体に載せた平地試験では制動後も 4 輪が接地。上段から落ちる試験では車体が裏返り、タイヤの接地数は 0、最終速度は約 1.11 インチ毎秒だった。後者の合格条件は前進・落下・減速までで、正立での着地は含まない。

## Windows での再現

Swift 6.4.1、Git、Python 3、C++ 比較時は clang++ と lld を PATH に設定する。リポジトリ直下から実行する。出力先にはチェックアウトの外の新しいフォルダーを指定する。

```powershell
python Tools/IVPReference/playgrounds.py D:/temp/PAD-Test-01
swift-build --package-path D:/temp/PAD-Test-01/GarrysPAD-SwiftIVP.swiftpm --target GModGameSession
swift-test --filter 'SourceSwiftIVPTests|SourceSwiftRuntimeTests|SourceDynamicsTests|SourceBrushHierarchyTests|SourceWorldWalkTests|Source.*Physics.*Tests|Source.*Collision.*Tests|Source.*Constraint.*Tests'
$env:PAD_STUDIO_ROOT = 'E:/SteamLibrary/steamapps/common/GarrysMod'
swift-test --filter SourceStudioDynamicsTests
```

最後の 2 行は実モデルのある環境で使う。C++ との比較には `Tools/SourcePort/check_ivp_windows.py` と `Sources/PADIVP` を含む手元の参照用ソースを指定する。

```powershell
python Tools/IVPReference/run.py D:/path/to/native-checkout D:/temp/IVP-Comparison-01 --jobs 5
python Tools/IVPReference/compare.py D:/temp/IVP-Comparison-01
```

比較用プログラムは参照側の物理ライブラリと 3 個の入力プログラムをビルドして CSV を作り、同条件の Swift 試験を実行する。`compare.py` は重複・非有限値・欠落を検出し、条件別の最大誤差を表示する。検証版の配布フォルダーには `results` 以下に CSV とログ、集計した `comparison.txt` を置いた。
