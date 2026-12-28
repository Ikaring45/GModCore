# Garry's PAD / GModCore 0.1.87

## iPad で試す

初めて試す場合は [ソース同梱版](https://github.com/Ikaring45/GModCore/releases/download/0.1.87/GarrysPAD-0.1.87-Sources.swiftpm.zip) を推奨します。「ファイル」でアプリの ZIP を展開し、出てきた .swiftpm を Swift Playgrounds で開きます。▶ を押し、お手持ちの GarrysPAD_Content_Playable.zip は圧縮したまま選択してください。

[GitHub 依存版](https://github.com/Ikaring45/GModCore/releases/download/0.1.87/GarrysPAD-0.1.87-Playgrounds.swiftpm.zip) は GModCore の 0.1.87 を指定します。既存の App では https://github.com/Ikaring45/GModCore.git のバージョンを 0.1.87 に更新して GModApp を使用できます。ゲーム本体のインストールやユーザーのコンテンツ ZIP は配布物に含めていません。

## 操作と表示

- Q / C を続けて押すと最後に選んだメニューが開きます。開いている途中で同じボタンをもう一度押せば閉じます。ポインターの移動中は連続する描画処理をまとめます。
- 設定は初回画面の歯車、Home、ポーズから開けます。ゲーム、キーボード、マウス、オーディオ、ビデオの各タブで、ヒント、NPC の AI、キー割り当て、視点、音量、視野角などを調整できます。
- 日本語と英字の基準線を揃え、改行を含む文字列の行ごとに描画範囲を制限しました。ロード画面はページを再読み込みせずに進捗を更新し、.res と scheme の枠、配色、翻訳を反映します。
- Home のボタン音が画面遷移で途切れる問題と、歩行・水中・はしごの足音、スティック入力を修正しました。ほかのアプリと音声をミックスし、端末の消音モード中にも再生できる設定です。
- 視点のある領域で水中かどうかを判定し、離れた場所の水面の高さで 3D skybox が隠れる問題を修正しました。

## Sandbox

- プレイヤーの手を専用の生成処理に戻しました。AR2 の副攻撃は溜め中の持ち替えで弾だけを失うことを防ぎます。
- 対応する Studio 車両とラグドールを複数同時に扱い、関節、車輪、運転入力、表示、Undo をエンティティ単位で管理します。
- 予測履歴で重複入力、訂正、古い応答、コマンド番号上限を扱います。
- 手元の Steam Workshop の 4000 フォルダから対応ファイルを取り込み、公開 ID を維持したまま Lua に渡します。

## 制限

iPad 実機での操作遅延、最終的な表示、スピーカー出力は未確認です。Options はホスト側の実装です。PC 版の全設定・素材・マップ・DSP、一般的な VPhysics、任意の武器・Toolgun・Physgun・車両・骨格、GLua の全 API との完全互換はありません。PC サーバー参加、Steam ログインや Steam クライアント専用のダウンロードは未対応です。
