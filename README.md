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

## 0.1.79　iPad の Swift Playgrounds でのビルド修正

`0.1.78` で表示された `The package access level ... requires a package name` の原因となる宣言10か所を修正しました。コンパイラに `-package-name` を渡せない環境でも、エンジンからゲームセッションへ必要な情報を渡せます。アプリ側でのフラグ設定は不要です。

### 既存の App を更新する場合

1. 追加済みの `GModCore` を **0.1.79** に更新します。古い版に固定されている場合は依存関係の `GModCore` だけを外し、`https://github.com/Ikaring45/GModCore.git` をバージョン `0.1.79` で追加します。
2. 製品は `GModApp` です。[ContentView.swift](https://github.com/Ikaring45/GModCore/blob/0.1.79/Apps/GarrysPADPlayground/ContentView.swift) が `GModMainView()` を表示する構成ならコードの変更は不要です。

### 新しく開く場合

- [同梱版 ZIP](https://github.com/Ikaring45/GModCore/releases/download/0.1.79/GarrysPAD-0.1.79-Offline.swiftpm.zip) は Git の取得もパッケージの追加も不要です。iPad の「ファイル」で展開し、`GarrysPAD-0.1.79-Offline.swiftpm` を Swift Playgrounds で開きます。
- [小容量版 ZIP](https://github.com/Ikaring45/GModCore/releases/download/0.1.79/GarrysPAD-0.1.79-Playgrounds.swiftpm.zip) は初回ビルド時に GitHub から `GModCore` の `0.1.79` を取得します。
- ▶ → **gm_flatgrass → ゲームを開始 → 組み立て → ドミノ** で試せます。[工作の操作ガイド](https://github.com/Ikaring45/GModCore/blob/0.1.79/Docs/SwiftSandbox.md)も参照できます。

物理演算、描画、同梱マップは 0.1.78 と同じです。Windows の Swift コンパイラでパッケージ名を指定せず、修正前のエラー10件を再現し、修正後のエンジンが型検査を通ることを確認しました。iPad 実機の Swift Playgrounds での動作は未確認です。

## 0.1.78　工作サンドボックス（旧版）

Swift Playgrounds では上の 0.1.79 を使用してください。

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

- Q/C の起動・操作遅延、再表示できない状態、不安定さが実機で報告されています。対策は追加していますが、解消確認は未完了です。
- VGUI 文字の上下反転・配置崩れを調査中です。Apple の画素検証と実機表示を別々に確認する必要があります。
- 設定は限定的なホスト設定用 Derma ウィンドウです。**原版の Game / キーボード / マウス / オーディオ等のタブ付き Options は未完成です。** 設定が開けない報告も残っています。
- ロード画面は原版 HTML と .res への対応途中です。分割バーは実装していますが、配色の上書き・比例サイズ・枠・翻訳を含む完全一致ではありません。
- Home の効果音が再度鳴らない、足音が鳴らない、歩行感が Source と異なるという報告があります。
- 3D skybox のコードはありますが、実機で境界外の拡大背景が見えないという報告は未解決です。
- 物理・武器・Toolgun / Physgun は部分的な実装です。一般的な VPhysics 互換、全ツール、ragdoll、車両、マルチプレイ予測、Steam / Workshop 互換は完成していません。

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
