# 0.1.82　Source 物理・衝突判定の比較

比較対象は提供された Source 1.16（`nillerusr-source-engine-5198d80`）と Swift 版のプレイ経路。以下の `E/` は `Sources/GModEngine/`、`S/` は `Sources/GModGameSession/`、`A/` は `Sources/GModApp/` を指す。行番号は調査時点の目安。

## 実測できた範囲

Windows の既存テスト実行ファイルで `SourceWorldWalkTests` 全47件が成功。提供されたコンテンツ ZIP を読み込んだ `SourceCanonicalPlayerMovementIntegrationTests.testMountedSandboxWalkSprintAndJumpReplicateToClient` も成功した。Flatgrass で通常歩行16ティック後の前進速度は200、続く走行16ティック後は400。立ちジャンプ直後の鉛直速度は182で、位置と速度が CLIENT にも反映された。速度の単位は Source 単位毎秒。

`game/shared/gamemovement.cpp` の `CheckParameters`（984）、`FullWalkMove`（2025）、`CheckJumpButton`（2354、2498）を照合。重力800、刻み15 ms、ジャンプ力200の場合、立ち姿勢は半ステップ重力6を3回差し引く。しゃがみ時は最初の減速をジャンプ力の代入で上書きするため188になる。Swift のテストで両姿勢、斜め移動の上限、四分割接地、上昇中の摩擦、水辺の乗り越えを確認した。

## プレイ中に残る差

| 領域 | 現在の経路と制限 | 根拠 |
|---|---|---|
| プレイヤー・可動床 | 歩行、梯子、泳ぎ、ノークリップ、可動ブラシの押し出しを扱う。水からの乗り越えはワールドの壁に限定。任意の動的床が与える基底速度、動く水域、全移動種別には対応していない。 | `E/SourceWorldWalk.swift` 373、994、2007、`S/GModPlayableSession.swift` 2028、原典 `gamemovement.cpp` 1272、3591、3711 |
| トレース | 歩行は BSP と動的剛体のヒットを統合。GLua の線判定は対象モデルの初期姿勢のヒットボックス、ハル判定は照合済み Prop の形状に依存する。全エンティティの動く骨姿勢は追跡しない。地形三角形の個別の歩行可否・表面タグも保持しない。 | `E/SourceIVPWalkProvider.swift` 25–36、`S/GModCanonicalDynamicTraceSource.swift` 52–81、`E/SourceBSPDetailedWorldCollisionProvider.swift` 13–22、原典 `engine/enginetrace.cpp` 1160、1418 |
| マップ・流体 | VPHY の直接利用はハッシュが一致する同梱2地図。別ハッシュでは BSP から変換した衝突形状を使う。Swift のマップ取込は流体最大1個で、水面は形状上端の水平面。複数の液体や傾斜水面をこの経路では表現できない。 | `S/GModBundledWorldPhysics.swift` 18–43、`E/SourceSwiftIVPWorld.swift` 51–55、104–117、原典 `vphysics/physics_fluid.cpp` 54–92 |
| 剛体の連成 | 接触、摩擦、回転辺の衝突、連成を Swift で解く。接触行が150超または冗長な同一平面では反復回数を制限する。ペアの衝突イベント処理にも8回の上限がある。多段積みや高速連鎖で元の IVP との誤差上限は未確定。 | `E/SourceSwiftIVPImpact.swift` 239–288、`E/SourceSwiftIVPPairs.swift` 779、`E/SourceSwiftIVPIslands.swift` 573 |
| 拘束・破断 | Weld、Rope、NoCollide、Ballsocket、Axis、Pulley、Slider、AdvBallsocket を個別の経路で扱う。GLua の Weld はワールド端点および有効な nocollide・deleteonbreak 指定を拒否する。Rope の物理拘束に対応する描画エンティティは返さない。独立したスプリングや汎用の拘束グループと同等の公開操作も未確認。 | `E/SourceCanonicalWeldConstraintGLuaBridge.swift` 322、410–450、584、`E/SourceCanonicalRopeConstraintGLuaBridge.swift` 294–300、`E/SourceSwiftIVPConstraints.swift` 428、原典 `vphysics/physics_environment.cpp` 1429–1482 |
| 車両・ラグドール | `pad_vehicle` と `pad_ragdoll` は実モデルと PHY を要求。車両1台と人形1体の保持枠、車両は2軸4輪、ラグドールは2～32剛体の木構造。操縦入力を専用経路に切り替える。複数台、一般の乗降処理、任意モデル、他の車種は別途対応が必要。 | `S/GModPlayableSession.swift` 700–734、1938、`S/GModStudioDynamics.swift` 106–125、`E/SourceDynamics.swift` 125–131、`E/SourceStudioRig.swift` 76–88、原典 `vphysics/physics_vehicle.cpp` 1521、1536、`game/shared/ragdoll_shared.cpp` 406 |
| 物体操作 | 通常の Prop は別途指定した物理マニフェストの収録モデルに限られる。Physgun の取得も `propPhysics` と有効な物理ボーンを確認する。ZIP のみで起動した歩行テストから、全 Prop の生成・把持・溶接の可否は判定できない。 | `A/GModMainView.swift` 1233、1451、`S/GModPlayableSession.swift` 898–923、`S/GModAttestedPropPhysicsAssetResolver.swift` 154–162、`E/SourceCanonicalPhysgunGameplay.swift` 789–805 |

## 確認方法と次の検証

- 提供 ZIP 内の7個の VPK 索引を読み、`garrysmod_dir.vpk` に `models/vehicle`、`models/player/urban` の MDL・PHY・VVD・DX90.VTX と `scripts/vehicles/jalopy.txt` があることを確認。索引確認だけでは実機での読み込み、描画、走行の証明にならない。
- まず同じモデルと物理マニフェストでスポーン、トレース、Physgun、溶接、破断まで通し、次に乗車・車体接触・降車とラグドール接触を比較する。車両用の一部テストは `PAD_STUDIO_ROOT` 未設定時にスキップされる（`Tests/GModEngineTests/SourceStudioDynamicsTests.swift` 131、170、253）。
- `Tools/SourceOracle` の既存結果には今回の移動軌跡を直接照合できる記録がない。今回のプレイヤー移動の比較は提供ソースの静的照合と Windows での Swift テスト。実際の GMod 本体との同一入力照合と iPad 実機確認は残る。
