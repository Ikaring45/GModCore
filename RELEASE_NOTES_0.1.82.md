## 0.1.82　Lua・VGUI とプレイ操作

既存の App ではパッケージ [GModCore](https://github.com/Ikaring45/GModCore.git) を **0.1.82** に更新し、製品 `GModApp` を使います。新規の場合は [Swiftソース同梱版](https://github.com/Ikaring45/GModCore/releases/download/0.1.82/GarrysPAD-0.1.82-Sources.swiftpm.zip) または [GitHub依存版](https://github.com/Ikaring45/GModCore/releases/download/0.1.82/GarrysPAD-0.1.82-Playgrounds.swiftpm.zip) を展開して Swift Playgrounds で開いてください。お手元の `GarrysPAD_Content_Playable.zip` は展開せず、従来どおり指定します。

- 既存の Lua メニューを維持し、パネル診断、引数処理、デバッグフック、GC 登録を軽量化しました。Windows の同条件の計測では、表示後の Q の処理が約65 ms から39 ms、C が約6.9 ms から5.2 ms になりました。iPad 実機のフレーム時間は未測定です。
- Q・C キー、2本指とトラックパッドのスクロール、ホバーに対応。短いタップを次の固定ステップに届けます。
- USE で照準近くの武器を選び、Lua の許可判定を経て拾えるようにしました。SERVER の `Player:StripWeapon` と `Player:StripWeapons` を追加しました。
- 実モデルの手と袖、武器の分割アニメーション、HDR 露出とブルーム、ジャンプ、足場、水際、摩擦と四方向衝突を修正しました。
- [比較資料と残る差](https://github.com/Ikaring45/GModCore/blob/0.1.82/Docs/SourceParity.md) に計測条件と未検証項目を記載しました。全 Prop・Toolgun・アドオン・シェーダー・IVP の完全互換には達していません。標準 Prop の物理マニフェストは別途必要です。

ゲーム本体の素材、Source のソース一式、ネイティブライブラリは配布物に含まれません。
