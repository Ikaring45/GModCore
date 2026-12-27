# WindowsでWorkshopのアドオンを取り出す

PowerShellでこのフォルダを開き、例の番号を使いたいアドオンの公開IDに、出力先を自分のフォルダに置き換えます。1回につき1件です。コレクションと依存アドオンは自動取得しません。

## Steamに保存済みの場合

4000フォルダを指定すると、通信せずにその直下のIDフォルダを調べます。

    .\Export-WorkshopAddon.ps1 -WorkshopID 123456789 -WorkshopDirectory 'D:\SteamLibrary\steamapps\workshop\content\4000' -OutputDirectory 'D:\iPad\addons'

## SteamCMDで公開アイテムを取得する場合

明示的に -Download を指定した場合だけ、インストール済みのSteamCMDを匿名で起動します。steamcmd.exe がPATHにあれば -SteamCmdPath は省略できます。匿名取得を許可しないアイテムは、Steamから利用できる状態にして保存済みの手順を使います。

    .\Export-WorkshopAddon.ps1 -WorkshopID 123456789 -Download -SteamCmdPath 'D:\SteamCMD\steamcmd.exe' -OutputDirectory 'D:\iPad\addons'

出力はIDをファイル名にした .gma です。既存の出力は上書きしません。GMAD v3またはLZMA形式とみられる候補が1個だけある場合に、そのままコピーしてSHA-256を表示します。LZMAの場合は圧縮されたままで、解凍後の内容は未確認です。

信頼できるアドオンをiPadの「ファイル」に転送し、アプリのホーム画面で .gma またはアドオンフォルダを指定します。追加のゲーム素材やネイティブ拡張を必要とするアドオンには未対応部分があります。
