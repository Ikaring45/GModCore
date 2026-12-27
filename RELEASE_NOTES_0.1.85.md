# GModCore 0.1.85

## iPad から Workshop を使う

1. Home の「アドオン」で Steam Workshop に公開アイテムまたはコレクションの URL / ID を入力します。空白やカンマで複数指定できます。例として `104818321, 106944414` を入力すると、Buoyancy Tool と RT Camera を照会できます。
2. 「Workshop を照会」を押して取得元と対象を確認し、必要な項目だけを選んで「選択した…件を取得」を押します。重複する ID はまとめます。
3. 信頼できるアドオンだけを手動で有効にしてマップを開き直します。取得したファイルはキャッシュにあり、OS が削除する場合があります。

Steam から本体の公開配布 URL が返るアイテムを直接取得できます。コレクションの表紙を本体と誤認しないよう、URL とコンテンツ ID を検査します。コレクションを含む最大 256 ID、入れ子は 8 段、展開後の選択合計は 256 MiB までです。取得失敗時は未完了の一式を破棄します。依存関係の自動補完はありません。

[Wiremod](https://github.com/wiremod/wire) と [PAC3](https://github.com/CapsAdmin/pac3) は配布 URL がない場合に作者の GitHub 版も選べます。これは作者の開発版で、Workshop 版と内容が異なる可能性があります。その他の Steam クライアント専用配信、非公開アイテムは直接取得できません。第三者のアドオン本体は同梱していません。

## GLua

前回同梱 Lua から抽出した 364 関数のうち、CLIENT と SERVER の双方で見つからなかった 109 関数を再調査しました。標準構成では CLIENT / SERVER のいずれかで 98 関数、MENU 専用で 3 関数を確認しました。残る 8 関数はアカウント連携先を接続した場合だけ登録します。これは関数の存在確認で、GLua 全体の網羅性や動作の完全一致を保証しません。

- `render` の 61 関数を追加し、描画命令を Metal に渡します。ビーム、スプライト、箱、モデル、描画状態、画面の読み出しなどを扱います。
- `gui`、`surface`、`vgui`、`net` の 12 関数を追加しました。メニューの開閉、カーソル、クリップ、行列の送受信に対応し、外部リンクを開く前に確認します。
- `engine` の 9 関数と `util` の 11 関数、`game.CleanUpMap`、`ents.CreateClientProp` を追加しました。ゲームモード列挙、Dupe とセーブの書き出し、トレース、視認判定などが対象です。
- `steamworks` の 6 関数を追加しました。ユーザーが選択したファイルやプレビューを扱い、`ApplyAddons` はクライアントのファイル検索を更新します。新しい Lua の起動にはマップの再読込が必要です。
- `FileUserInfo`、`GetList`、`IsSubscribed`、`Publish`、`RequestPlayerInfo`、`SetFavorite`、`Unsubscribe`、`Vote` は `GMLuaRuntime.connectWorkshopAccount` による接続が必要です。同梱アプリに認証済みの Steam 接続はありません。取得済みと購読済みは区別します。

## 残る制約

`render.Capture` は一致する GPU 読み出し結果が届くまで `nil` を返します。`Spin` は次の描画機会から順に表示し、`Model` は静止姿勢を使います。`RenderView` の設定、レンダーターゲットと HUD の合成は一部のみです。`PixelVisible` は 16 本の視線、`TraceEntity` は未回転の外形で判定します。クライアント小物の物理、マップ由来の動的エンティティの再生成、ネイティブ拡張、任意のアドオンの動作互換は未対応です。
