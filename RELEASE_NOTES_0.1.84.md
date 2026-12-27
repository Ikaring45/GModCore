## 0.1.84　ペイント、トレイル、ロープのたるみ、Workshop

今までの `GarrysPAD_Content_Playable.zip` を展開せずに選んでください。追加の物理マニフェストは不要です。

- **ペイント**　Q で素材を選び、地面や Prop に FIRE または ALT。連続使用時の間隔は標準 Lua の指定どおり 0.05 秒と 0.2 秒です。Prop を動かすと貼った模様も追従します。Prop に RELOAD でその物体のデカールを消せます。
- **トレイル**　Prop に FIRE で取り付けて Physgun で動かすと、色、幅、寿命に応じた軌跡を生成します。ALT で外せます。UNDO にも対応しました。
- **ロープ**　追加長を増やし、両端を FIRE で指定してください。物理拘束の長さから描画用の節を計算し、重力とブラシ面の衝突を反映します。旧操作のロープが直線と二重に出る問題も修正しました。

### Workshop

Home → アドオン → Steam Workshop に公開アイテムの URL または ID を入れ「Workshop を照会」を押します。タイトルを確認して「取得して選択」を押すと、内容を検査してキャッシュに保存します。**自動では実行しません。** 信頼できる場合に「アドオンを有効にする」をオンにしてマップに入り直してください。選択先とコンテンツ ZIP 内の addons の Lua が対象です。

- Steam の公式 API が配布 URL を返す GMod 用の公開単体アイテムに対応します。上限は圧縮時、展開後それぞれ 256 MiB です。GMAD の構造、サイズと CRC を検査します。
- URL がないアイテムは、PC の Steam で取得した `.gma` や `*_legacy.bin` を「ファイル」から選択できます。[Windows 用の書き出し手順](https://github.com/Ikaring45/GModCore/blob/0.1.84/Tools/Workshop/README.md) もあります。コレクションと依存アドオンの自動取得には対応していません。

### GLua と描画の範囲

`util.Decal`、`util.DecalMaterial`、`Entity:RemoveAllDecals`、`util.SpriteTrail`、`util.Compress` と `util.Decompress` を実装しました。JSON と Lua テーブルの相互変換、Base64、CRC にも対応しました。JSON の入出力は 8 MiB までです。

CLIENT / MENU の `steamworks.ShouldMountAddon` と `steamworks.FileInfo` は選択してマウントしたアドオンの情報を使います。アプリが直接取得したファイルでは Steam の公開メタデータも参照します。未登録の ID はコールバックに `nil` を返します。Lua からの任意 ID のネットワーク照会や購読処理は行いません。

- スポーンリスト用の `util.TableToKeyValues`、Steam ID の相互変換、`engine.ActiveGamemode`、`engine.TickInterval` に対応しました。
- `util.AimVector`、`util.DistanceToLine`、平面と向きのある箱へのレイ判定を追加しました。`DistanceToLine` は直線に投影した位置と始点からの符号付き距離を使います。
- エンティティを名前、箱、球で検索できます。`player.GetHumans` と `player.GetBots` を追加しました。サーバー側で設定した名前のクライアントへの同期には未対応です。
- 同一アプリ内の CLIENT と SERVER の間で、`net` の Vector、Angle、Double の読み書きに対応しました。

モデルの取り付け位置には静止姿勢を使います。アニメーション中のボーン追従、すべてのマテリアル表現、すべての GLua API、ネイティブ拡張やマルチプレイの完全互換は未達です。アドオンの取得成功だけでは Lua の動作は保証できません。
