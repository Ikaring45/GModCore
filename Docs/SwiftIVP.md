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
| `SourceSwiftIVPContacts.swift` | ワールド面への接触時刻、頂点の切り替え、接触圧、滑り量の保持、圧力仕事の補正 |
| `SourceSwiftIVPImpact.swift` | 接触点の有効質量、圧縮・反発時の力積、離脱時の回転応答、摩擦の上限 |
| `SourceSwiftIVPPairs.swift` | 凸形状同士の移動・回転を含む衝突探索、連続衝突、接触履歴の保持 |
| `SourceSwiftIVPFluid.swift` | 物体座標での水面による面の分割、浸水体積・浮心、流体抵抗、トルク、入水と再入水 |
| `SourceSwiftIVPVehicle.swift` | レイキャスト式サスペンション、左右の荷重調整、操舵、駆動、制動、車輪の回転 |
| `SourceSwiftIVPArticulation.swift` | ラグドールの関節反力、ヒンジ、ねじれと振れの制限、位置ずれの補正 |
| `SourceDeterministicPhysicsEnvironment.swift` | 動体間の相対移動による衝突検出、接触解決、ブラシの補間、状態の巻き戻し |

`GModPlayableSession` は Swift 版でも `supportsStudioPhysics` を使って地形を読み込む。`usesNativeIVP` は C++ が実行されているときだけ真になる。検証用アプリは AppModule、GModApp、GModMetal、GModEngine、GModGameSession、GModGameAssets、GModLua の計 7 ターゲットで、外部パッケージ・C/C++ ターゲット・バイナリターゲットは 0 件。比較用の C++ は Tools 以下に分離してある。

同梱の `gm_construct` で 24 個、`gm_flatgrass` で 17 個の静的ソリッドを読み込んだ。対象 BSP のハッシュが一致しないときは BSP の形状から変換する。親モデル `*3` に追従する `*1` が 3 箱を押した試験では、各箱の動き出しは順に 4、6、9 ステップ目だった。

## C++ 版との軌跡比較

Windows で手元の PADIVP をビルドし、同じ初期条件を Swift 側にも与えた。計 4,564 サンプルは比較の対象数。1 サンプルは 1 ステップでの 1 剛体の状態を表す。動体間の試験では両方の剛体を数えた。15 ミリ秒刻みの各時点で、位置・速度・角速度には差ベクトルの長さを、姿勢には四元数の符号を考慮した回転角を用いた。

| 試験区分 | サンプル | 最大位置差（インチ） | 観測 |
| --- | ---: | ---: | --- |
| 単体、抵抗、減衰、慣性、速度上限など | 1,440 | 0.015625 | 速度上限の試験を除くと最大 0.000550 未満 |
| 平面上のレイキャスト車両 | 1,740 | 0.000428 未満 | 標準、追加重力、操舵、後退、低摩擦、96 インチからの落下。全ステップでギアが一致し、全車輪の合計荷重差は最大 1.23 N 未満 |
| 2 剛体の関節 3 条件 | 120 | 0.000038 未満 | 姿勢差は最大 0.000182 度未満 |
| 床へ箱を落下 | 160 | 0.02282 未満 | 最大姿勢差 0.066 度未満。両方とも 2 点で接地し、最終中心高さは約 11.81351 |
| 水中で浮力あり | 160 | 0.0000162 未満 | 最大姿勢差 0.000079 度未満。最終高さは C++ が −156.412018、Swift が −156.41203 |
| 水中で浮力なし | 160 | 0.000245 未満 | 16 ステップ目で高さ −264.37314 まで沈下 |
| 摩擦なしの床に斜めに落下 | 160 | 0.01347 未満 | 水平方向の速度を保持 |
| 摩擦係数 0.9 の床に斜めに落下 | 160 | 0.38470 未満 | 接触点数が 2 ステップで異なる |
| 回転しながら落下 | 160 | 0.15195 未満 | 最大姿勢差 0.400 度未満 |
| 高さ 9、初速 180 インチ毎秒で滑走 | 160 | 1.30834 | 最大姿勢差 9.52 度、接触点数が 48 ステップで異なる |
| 箱同士の高速正面衝突 | 48 | 0.000506 未満 | 1 ステップ目に 2 点で衝突、左右の運動量を確認 |
| 箱同士の低速正面衝突 | 48 | 0.007604 未満 | 10～13 ステップ目の接触点数はいずれも 2、2、1、0 |
| 重心移動のない棒の回転衝突 | 48 | 0.000014 未満 | 衝突した相手の速度と、次ステップまで遅延する位置更新を確認 |

比較ファイルの `world-swift.csv` の条件 2、13、14、15 では、Swift 版が順に 12、9、9、42 ステップ早くスリープした。最大差は滑走時の 0.63 秒。最大位置差だけでは静止タイミング、各接触点の摩擦力、過渡的な速度差を評価できないため、`comparison.txt` に最大速度差、最大角速度差、接触点数とスリープの不一致件数も記録した。

## 実装上の制限

- 静的な面との接触には頂点の軌道を使う。有限面の辺同士、複数物体が絡む拘束、移動ブラシでは、既存の分離軸判定と接触解決も使う。自由剛体同士の継続的な接触は 1 物体あたり 1 組まで。イベント探索と反復回数には上限がある。
- 摩擦の圧力解法は順番に補正する反復方式。IVP の全接触系の行列解法、結合した物体群の休止処理、Havana の全拘束、複雑な流体境界は移植が残っている。水中試験は水平な水面と箱での比較。
- 車両の C++ 比較には同じ箱形の試験車と平らな路面を用いた。Steam の実モデル試験は Swift 版の挙動を独立に確認する。車両全種や実ゲームとの一致、端末のフレームレートは未確認。

## 回帰試験

Windows の物理関連 XCTest 115 件、Swift Testing 106 件、ローカルのモデルを使う Studio 試験 11 件が通過した。計 232 件の内訳には上記の軌跡比較用テスト 5 件が含まれる。全プロジェクトを網羅するテストではない。別にビルドした C++ 版との照合と、回帰試験で生成した 9 ファイルの CSV はバイト単位で一致した。

- `gm_construct` と `gm_flatgrass` の実マップで、箱の落下と停止を確認した。`gm_construct` の水面は高さ −160。高さ −240 から 16 ステップで、自動浮力の箱は −174.46701、浮力ゼロでは −264.37314 になった。
- 実モデルは手元の `models/vehicle.mdl` と `models/player/urban.mdl` を参照。関節の最大ずれは物理座標で約 0.4395 インチ、描画用の骨行列で約 0.002 インチだった。画面表示は未確認。
- ラグドールを載せて平地で 450 ステップ駆動し、続く 220 ステップの制動後に 4 輪が接地、速度は毎秒 1.873 インチだった。判定基準は 220 ステップ目に毎秒 5 インチ未満。判定後の継続静止は確認していない。
- 上段からの落下試験では車体が裏返り、駆動開始から 450 ステップ目の落差は約 463.82 インチ。制動後は車輪の接地数 0、速度は毎秒 0.0762 インチだった。この試験は前進、落下、減速を確認する。正立での着地は判定に含まない。
- 最初から車体を逆さにして落とす試験では、最後の 31 ステップでの最大速度が毎秒 0.134 インチ未満だった。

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

比較用プログラムは参照側の物理ライブラリと 4 個の入力プログラムをビルドして CSV を作り、同条件の Swift 試験を実行する。`compare.py` は重複・非有限値・欠落を検出し、条件別の最大誤差を表示する。検証版の配布フォルダーには `results` 以下に CSV とログ、集計した `comparison.txt` を置いた。
