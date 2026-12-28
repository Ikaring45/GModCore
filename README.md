# Garry's PAD / GModCore

Garry's Mod の Lua とゲーム素材を、iPad の Swift / Metal 上で動かすための実験的な互換ランタイムです。原版の MENU / CLIENT / SERVER Lua、Derma / VGUI、Source 形式のアセットに対応する実装を進めています。

<p align="center">
  <a href="Docs/Screenshots/loading.jpg"><img src="Docs/Screenshots/loading.jpg" width="32%" alt="gm_construct を Sandbox モードで読み込んでいる画面"></a>
  <a href="Docs/Screenshots/toolgun.jpg"><img src="Docs/Screenshots/toolgun.jpg" width="65.7%" alt="Toolgun のモデルと、左下の移動スティック、右側の操作ボタン"></a>
</p>

**開発中の iPad 版**　左は `gm_construct` のロード画面、右は Toolgun とタッチ操作用のボタンです。画像をタップすると拡大できます。

<details>
<summary>メインメニューやマップ、スポーンメニューを見る（5枚）</summary>

<p align="center">
  <a href="Docs/Screenshots/home.jpg"><img src="Docs/Screenshots/home.jpg" width="44.7%" alt="Start New Game や Addons が並ぶメインメニュー"></a>
  <a href="Docs/Screenshots/corridor.jpg"><img src="Docs/Screenshots/corridor.jpg" width="35.5%" alt="明るい壁から奥の暗がりへ続くマップ内の通路とタッチボタン"></a>
  <a href="Docs/Screenshots/pause.jpg"><img src="Docs/Screenshots/pause.jpg" width="16.7%" alt="マップに重ねて表示したポーズメニュー。Resume Game と Disconnect が選択肢に加わる"></a>
</p>

画面右上の **Q** で開くスポーンメニューです。左は武器一覧と風船ツールの設定、右は **Vehicles** タブの座席一覧です。

<p align="center">
  <a href="Docs/Screenshots/weapons.jpg"><img src="Docs/Screenshots/weapons.jpg" width="48.3%" alt="武器の一覧と Balloons ツールのロープの長さ、力、色の設定"></a>
  <a href="Docs/Screenshots/seats.jpg"><img src="Docs/Screenshots/seats.jpg" width="49.5%" alt="Chairs に並ぶ車両用シートやオフィスチェアなど10種類の座席"></a>
</p>

</details>

## 0.1.87　Q / C の切り替え、オプション、ロードと Sandbox

青地に白い「i」のアイコンは、[ソース同梱版](https://github.com/Ikaring45/GModCore/releases/download/0.1.87/GarrysPAD-0.1.87-Sources.swiftpm.zip) と [GitHub 依存版](https://github.com/Ikaring45/GModCore/releases/download/0.1.87/GarrysPAD-0.1.87-Playgrounds.swiftpm.zip) に設定済みです。既存の App はパッケージの更新で新しい画面を利用できます。ホーム画面のアイコンは、その App 自身の設定に従います。

起動直後は歯車から、Home とポーズ中は「オプション」からゲーム、キーボード、マウス、オーディオ、ビデオなどの設定を開けます。変更は保存されます。Q / C を連続して押したときは最後の操作を反映します。

gm_construct と gm_flatgrass の空には各マップの色と雲を反映します。gm_construct の遠景では ZIP の Studio モデルを読み込みます。地上から水面を見たときも、視点が水中にない限り遠景を表示します。

ホーム右上の「コンテンツ」から ZIP の切り替えや全件検証ができます。アドオンの選択と有効化は「アドオン」で行います。

これまで使っていた **`GarrysPAD_Content_Playable.zip` をそのまま使えます**。物理 JSON の追加は不要です。

1. Swift Playgrounds の既存の App では、`https://github.com/Ikaring45/GModCore.git` を **0.1.87** に更新し、製品 `GModApp` を使います。[ContentView.swift](https://github.com/Ikaring45/GModCore/blob/0.1.87/Apps/GarrysPADPlayground/ContentView.swift) が `GModMainView()` を表示していれば、コードの変更は不要です。
2. ▶ を押して、初回は「ファイル」で **`GarrysPAD_Content_Playable.zip` を展開せずに選びます**。保存済みのアクセス権が有効なら自動で開きます。
3. Home から新規ゲームを開き、`gm_construct` または `gm_flatgrass` を選んで開始します。ロード画面を経て、ゲーム内で Q と C を使えます。

新しい App を開く場合は [Swift ソース同梱版](https://github.com/Ikaring45/GModCore/releases/download/0.1.87/GarrysPAD-0.1.87-Sources.swiftpm.zip) か [小容量の GitHub 依存版](https://github.com/Ikaring45/GModCore/releases/download/0.1.87/GarrysPAD-0.1.87-Playgrounds.swiftpm.zip) をダウンロードします。**アプリの .swiftpm.zip だけを展開**し、出てきた .swiftpm を開いて手順 2 に進みます。ソース同梱版なら Git の取得は不要です。

### Sandbox

Q の **Weapons** から武器を装備できます。**NPCs** や **Vehicles** を選ぶと、その種類のアイコンから生成できます。既定リストのない ZIP では Props 内に **Ragdolls** も表示されます。車体に近づいて USE で乗り降りします。Toolgun の装置は左上のテンキーから操作できます。Q の Saves にローカルのセーブとロードを追加しました。

[0.1.87 の操作と対応範囲](RELEASE_NOTES_0.1.87.md) ・ [複製と保存](Docs/SandboxSaves.md)

### Prop と Physgun

1. コンテンツを選び直す場合は **Playable 版 ZIP だけ** を選びます。独立した物理 JSON を明示した場合は、従来どおりそのリストを優先します。
2. 地面に照準を向けて Q を開き、Props の木箱などのモデルをタップしてから Q を閉じます。描画用の MDL・VVD・DX90.VTX と、チェックサムの合う単一剛体の PHY が必要です。複数の凸形状を含んだ椅子やテーブルも扱えます。
3. 左上の丸いボタンから Physgun を装備します。物体に照準を合わせ、FIRE を押したまま視点を動かすと物体が追従します。保持中は「近く」「遠く」、回転パッド、左右のロールを使えます。
4. FIRE を離すと放します。保持中に ALT を押すと固定し、固定した物体に照準を合わせて RELOAD を押すと解除できます。直前の生成は UNDO で取り消せます。

付属のスポーンリストがない場合は、ZIP 内のファイル名から先頭の Props とフォルダ別の候補を作ります。画像には同じモデル、スキン、ボディグループの PNG を使います。画像がないモデルではプレビューが空欄になります。候補ごとの物理形状は生成時に検証するため、破損したモデルは生成できません。複数剛体の人形は Ragdolls から選べます。

### Toolgun

左上のメニューからツールを選びます。

- 溶接、ロープ、ボールソケット、スライダーは物体、地面の順に FIRE で指定します。物体を狙い RELOAD で拘束を外せます。
- 回転軸は FIRE で物体を選ぶと半透明の仮配置モデルが作られます。もう一度 FIRE で配置します。物体を今の位置に残して軸を付ける場合は ALT を2回押します。
- 「色と材質」には色、材質、物理特性があります。設定は Q のツールパネルで選び、物体に FIRE で適用します。
- 削除ツールは FIRE で衝突を切り、標準 Lua のタイマーで1秒後に削除します。

- **ペイント**　Q で素材を選び、地面や Prop に FIRE または ALT。連続使用時の間隔は標準 Lua の指定どおり 0.05 秒と 0.2 秒です。Prop を動かすと貼った模様も追従します。Prop に RELOAD でその物体のデカールを消せます。
- **トレイル**　Prop に FIRE で取り付けて Physgun で動かすと、色、幅、寿命に応じた軌跡を生成します。ALT で外せます。UNDO にも対応しました。
- **ロープ**　追加長を増やし、両端を FIRE で指定してください。物理拘束の長さから描画用の節を計算し、重力とブラシ面の衝突を反映します。旧操作のロープが直線と二重に出る問題も修正しました。

### Workshop

1. Home の「アドオン」で Steam Workshop に公開アイテムまたはコレクションの URL / ID を入力します。空白やカンマで複数指定できます。例として `104818321, 106944414` を入力すると、Buoyancy Tool と RT Camera を照会できます。
2. 「Workshop を照会」を押して取得元と対象を確認し、必要な項目だけを選んで「選択した…件を取得」を押します。重複する ID はまとめます。
3. 信頼できるアドオンだけを手動で有効にしてマップを開き直します。取得したファイルはキャッシュにあり、OS が削除する場合があります。

Steam から本体の公開配布 URL が返るアイテムを直接取得できます。コレクションの表紙を本体と誤認しないよう、URL とコンテンツ ID を検査します。コレクションを含む最大 256 ID、入れ子は 8 段、展開後の選択合計は 256 MiB までです。取得失敗時は未完了の一式を破棄します。依存関係の自動補完はありません。

[Wiremod](https://github.com/wiremod/wire) と [PAC3](https://github.com/CapsAdmin/pac3) は配布 URL がない場合に作者の GitHub 版も選べます。これは作者の開発版で、Workshop 版と内容が異なる可能性があります。その他の Steam クライアント専用配信、非公開アイテムは直接取得できません。第三者のアドオン本体は同梱していません。

### 手元のアドオン

Home 右上の「アドオン」から展開済みのアドオン、複数のアドオンを入れたフォルダ、または単独の `.gma` を選択します。選択後に「アドオンを有効にする」をオンにし、マップを開始します。次の起動では信頼できるものだけを有効にしてください。アドオンの Lua が実行されます。選択したフォルダの中身はアプリが読み取り専用でマウントします。

- 物理形状から `PhysObj:GetMesh()`、`GetMeshConvexes()`、`GetVolume()`、`GetSurfaceArea()` を使えます。アドオン名を指定したファイル検索にも対応しました。
### GLua と描画の範囲

[0.1.85 の対応関数と制約](RELEASE_NOTES_0.1.85.md) に render、VGUI、行列通信、ゲームプレイと Steam 連携の範囲をまとめました。配布版で使える関数とホスト連携を必要とする関数を区別しています。

`util.Decal`、`util.DecalMaterial`、`Entity:RemoveAllDecals`、`util.SpriteTrail`、`util.Compress` と `util.Decompress` を実装しました。JSON と Lua テーブルの相互変換、Base64、CRC にも対応しました。JSON の入出力は 8 MiB までです。

CLIENT / MENU の `steamworks.ShouldMountAddon` と `steamworks.FileInfo` は選択してマウントしたアドオンの情報を使います。アプリが直接取得したファイルでは Steam の公開メタデータも参照します。未登録の ID はコールバックに `nil` を返します。Lua からの任意 ID のネットワーク照会や購読処理は行いません。

- スポーンリスト用の `util.TableToKeyValues`、Steam ID の相互変換、`engine.ActiveGamemode`、`engine.TickInterval` に対応しました。
- `util.AimVector`、`util.DistanceToLine`、平面と向きのある箱へのレイ判定を追加しました。`DistanceToLine` は直線に投影した位置と始点からの符号付き距離を使います。
- エンティティを名前、箱、球で検索できます。`player.GetHumans` と `player.GetBots` を追加しました。サーバー側で設定した名前のクライアントへの同期には未対応です。
- 同一アプリ内の CLIENT と SERVER の間で、`net` の Vector、Angle、Double の読み書きに対応しました。

モデルの取り付け位置には静止姿勢を使います。アニメーション中のボーン追従、すべてのマテリアル表現、すべての GLua API、ネイティブ拡張やマルチプレイの完全互換は未達です。アドオンの取得成功だけでは Lua の動作は保証できません。

[0.1.87 の変更](RELEASE_NOTES_0.1.87.md) ・ [0.1.85 の変更](RELEASE_NOTES_0.1.85.md) ・ [0.1.84 の変更](RELEASE_NOTES_0.1.84.md) ・ [0.1.83 の変更](RELEASE_NOTES_0.1.83.md) ・ [0.1.82 の Lua とプレイ操作](RELEASE_NOTES_0.1.82.md) ・ [Source との比較](Docs/SourceParity.md)

### カメラの操作

- 武器選択で Camera を選び、**ALT を押しながら視点パッドを上下**に動かすとズーム、**左右**に動かすとロールが変化します。RELOAD で元に戻せます。
- FIRE はカメラの撮影要求を送り、Metal のフレームをアプリの `Documents/screenshots` に JPEG で保存します。SwiftUI のタッチボタンは写りません。ファイルアプリでの保存先の見え方はホストによって異なります。
- 旧版の「カメラの頂点データが不足」という説明を訂正します。使用パックの一人称用 `c_arms_animations.mdl` は描画用の部品を持たないリグです。カメラ使用中は手と手元のモデルを描画せず、三人称用モデルの指定は保持します。

### 水面と水中

- 水上と水中で `$bumpmap` の符号付き UV88 と法線を別々に読み、VTF のミップを保持します。通常の Water は `$scroll1` と `$scroll2` を使って法線を3回サンプルします。Water_DX80 の変位には DuDv を使います。
- `gm_construct` の水中では、指定された Refract 素材でワールドの映像に歪みとぼかしを適用し、その後に一人称モデルと HUD を描きます。

Windows でカメラの入力、撮影要求、実 ZIP の水関連 VTF 4枚の全9ミップ、水中ポリゴン68面の重心判定を検査しました。iPad 実機の Swift Playgrounds での表示と JPEG 保存、Source との画素単位の一致は未確認です。

### コンテンツ ZIP の作成（Windows）

リポジトリのルートで PowerShell 7 から実行します。パスは自分の環境に置き換えてください。

~~~powershell
pwsh -NoProfile -File .\Tools\ContentPack\New-GarrysPADContentPack.ps1 -GModInstallRoot 'D:\SteamLibrary\steamapps\common\GarrysMod' -OutputPath 'D:\GarrysPAD_Content_Playable.zip' -Profile Playable
~~~

作成前の確認には同じコマンドに -PlanOnly を付けます。作成後の検査:

~~~powershell
pwsh -NoProfile -File .\Tools\ContentPack\Test-GarrysPADContentPack.ps1 -Path 'D:\GarrysPAD_Content_Playable.zip'
~~~

**通常の起動には Playable プロファイルを推奨します。** 小さい Playground プロファイルはメニュー・BSP・転送の診断用です。VPK 群を含まないため、実際のテクスチャや UI 音を揃えられません。

ZIP は複数 GB になります。ZIP64 と内部 VPK の必要範囲を直接読み、iPad に全体を展開する構成ではありません。古いパックに .res や背景画像が入っていない場合は、最新版の作成ツールで作り直してください。

指定したベースゲーム素材と gm_construct / gm_flatgrass が対象です。個人設定・セーブ・キャッシュ・Workshop/addon は自動で取り込みません。[パック仕様と詳細](Tools/ContentPack/README.md)

## 操作・ログの記録

左スティックで移動、右パッドで視点操作、Q が Spawnmenu、C が Context Menu、ポーズから Home / Resume / Disconnect を操作する構成です。ただし、下記の実機不具合が残っています。

0.1.66 以降では Lua の print / Msg とエラー、ゲーム側で検出した失敗が Playgrounds のコンソールへ出ます。ログの目印は [GarrysPAD] と MENU / CLIENT / SERVER です。永続的なクラッシュログ保存機能ではありません。

開発版では `[Session]` にローカルサーバー起動条件・接続・切断・停止、`[Loading]` に実際の読み込み段階、`[Startup]` に SERVER / CLIENT の初期化結果と直接読み込んだ Lua ファイル名も出力します。Lua セッション準備完了と Metal の表示準備完了は別扱いです。原版エンジンの全コンソール出力との完全一致を意味するものではありません。

不具合報告にはパッケージ版、マップ名、押したボタンと順序、直前からのログ、画面写真を添えてください。ログにはサーバー名や Lua が出力した文字列も含まれるため、公開前に個人情報を確認してください。

## 現在の制限・報告されている不具合

- Q / C の切り替え中も入力を受け付けます。ポインターの再描画をまとめました。実機での初回待ち時間と長時間プレイ時の安定性は引き続き確認が必要です。
- VGUI は同じフォントの英字と日本語で基準線を共有し、Windows の改行を扱います。iPad 実機での最終表示や全アドオンのフォントは未確認です。
- タブ式の設定は iPad ホストの実装です。PC 版の全設定や外部デバイス固有の操作には対応しません。
- ロード画面では元の HTML に差分を送り、.res の枠、配色、言語、表示領域を反映します。すべてのカスタム HTML や scheme は保証できません。
- Home 効果音、足音、歩行入力と、乾いた場所で遠くの水面に隠れていた空の判定を修正しました。実機での音量、操作感、全マップの空の見え方は未確認です。
- 対応する車両とラグドールは複数同時にシミュレートできます。一般的な VPhysics、全武器・全ツール、任意の車両や骨格との完全互換には至っていません。
- 予測履歴の訂正・再送を修正しました。PC サーバーへの参加、Steam ログイン、Steam クライアント限定の Workshop 配信は未対応です。手元の Workshop フォルダ（4000 以下）と GMA を取り込めます。

未対応 API・不足アセットを成功したダミーとして隠さず、診断として残す方針です。

## 実装の構成

| モジュール | 担当 |
| --- | --- |
| GModApp | SwiftUI ホスト、Home、入力、設定ストア、診断 |
| GModMetal | ワールド・モデル・Surface の描画、文字の画像化 |
| GModGameSession | SERVER / CLIENT セッション、マップ、固定 tick |
| GModGameAssets | マニフェストで指定したベースコンテンツ |
| GModEngine | GLua / Source API、VFS、Entity、net、VGUI、衝突 query |
| GModLua | pure-Swift Lua 5.1 互換 VM |

Home は原版 HTML を WKWebView でホストし、ゲーム内メニューやユーティリティは Lua / Derma → Surface → Metal の経路を使います。一部の設定・接続処理はホストが担当します。シミュレーションの固定間隔は 0.015 秒で、描画クロックとは分離しています。

BSP、Studio モデル、VMT / VTF、Entity 複製、地形衝突、水・太陽・3D skybox 等には実装があります。**コードの存在は、すべてのマップ・素材・実機で正しく動く証明ではありません。**

## 開発・検証

Windows の Swift では移植可能なランタイム部分を検証できます。Visual Studio Build Tools と Windows SDK が利用できる開発環境で実行してください。

~~~powershell
swift test --jobs 2 --filter 'GMLuaMenuSessionTests|GMLuaVGUIResourceInstanceTests'
swift build --product GModLuaConformance
swift run GModLuaConformance --eval 'print(table.getn({10, 20, 30}))'
swift run GModLuaConformance --trace-file .\path\to\test.lua
~~~

SwiftUI / Metal / CoreText は Windows の成功だけでは検証できません。[iPadOS CI](.github/workflows/validate-ipados.yml)と[Xcode アプリホスト](Apps/GarrysPAD/README.md)を使用します。実機インストールには開発チームと署名の設定が必要です。

Lua 5.1 の公式 basic corpus を完走した記録はありますが、GLua API や GMod 全体の互換性とは別です。CLI/process、PUC 内部 C API、PUC バイナリチャンク互換は同じ結果に含めません。[正確な Lua 検証範囲](LUA51_CONFORMANCE_STATUS.md)

テスト結果は対象コミットと実行条件に限定されます。構文解析、Windows テスト、Apple ビルド、Simulator、物理 iPad の操作・性能は別々に扱います。部分的な成功を全体の PASS とせず、過去の件数を最新版の成功件数として引き継ぎません。

## 技術資料

- [起動順序](GMOD_BOOT_SEQUENCE.md)
- [GameUI / .res の対応状況](GAMEUI_PARITY_2026-10-16.md)
- [Lua 5.1 検証状況](LUA51_CONFORMANCE_STATUS.md)
- [GLua 調査資料](Docs/GLuaAnalysis/01_BOOTSTRAP_MODULES.md)
- [ローカル corpus の扱い](Tests/GModCorpus/README.md)
- [リリース一覧](https://github.com/Ikaring45/GModCore/releases)

## 権利・位置づけ

独立した互換性研究であり、Facepunch Studios、Valve Corporation、Garry Newman の公式製品・公認移植ではありません。Garry's Mod / Source / Steam 等の名称と権利は各権利者に帰属します。

利用者の正規インストールから作るコンテンツ ZIP は GitHub に含めません。リポジトリに含むベースコンテンツは指定マニフェストの範囲に限定されます。独自コードと同じライセンスでゲーム素材まで再配布できることを意味しません。エンジンの非公開バイナリ・流出ソース・無制限なゲーム一式のコピーを配布するプロジェクトではありません。
