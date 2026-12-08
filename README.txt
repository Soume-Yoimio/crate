Crate ― マイクラ鯖づくりツール（Windows用）
===========================================

■ はじめに（1回だけ）
1. この「Crate」フォルダを好きな場所に置く（あとで動かすときはもう一度 2 を実行）
2. Crate-setup.bat をダブルクリック
   → Crate.exe ができて、スタートメニューとデスクトップに「Crate」が追加されます
3. 以降は「Crate」アイコンから起動（タスクバーにピン留めもできます）

■ 使い方
- 新しい鯖：種類とバージョン（または MODパック）→ MOD → 設定 → 鯖を作る
- 作った鯖：起動すると、コンソール・ワールド・MOD（プラグイン）・自動化 のタブで管理できます
- 終わるとき：左下の「Crate を終了」（ウィンドウを閉じるだけでも、少しすると裏の処理が終わります）
- 定期メンテナンスがオンのときは、ウィンドウを閉じても裏で動き続けます

■ インストールは不要です
- Windows に最初から入っている PowerShell と Edge で動きます
- Java は鯖のバージョンに合わせて自動でダウンロードし、Crate\runtime に置きます
  （1.16以前→8、1.17〜1.20.4→17、1.20.5以降→21、26.x→25）
- 前提MODは自動で追加し、クライアント専用MODは鯖に入れずに知らせます

■ フォルダ
  Crate.exe           … 起動（Crate-setup.bat で作られます）
  Crate-setup.bat     … Crate.exe とショートカットを作る
  Crate-uninstall-shortcuts.bat … ショートカットを消す
  Crate.bat           … Crate.exe を作る前の起動用（予備）
  Crate-debug.bat     … うまく開かないとき用（黒い画面にエラーが出ます）
  app\                … 本体（server.ps1 / builder.ps1 / ui\index.html）
  runtime\            … 自動で入れたJava（消すと次回また落とします）
  data\servers.json   … 作った鯖の一覧
  data\crate.log      … 動作ログ

■ 注意
- 作った鯖の crate-start.bat は Crate\runtime の Java を使います。Crate フォルダを
  移動したら、Javaが見つからない場合は PC に入っている java を使おうとします。
- ウィンドウを閉じると、2〜3分後に裏の処理も自動で終わります。
- 同じネットワーク外の友達と遊ぶときは、ルーターのポート開放や Windows ファイアウォールの許可が別途必要です。

■ 制作・ライセンス
  制作：宵澪 蒼紡（よいみお そうめ）
  ライセンス：MIT（LICENSE を参照）

NOT AN OFFICIAL MINECRAFT PRODUCT. NOT APPROVED BY OR ASSOCIATED WITH MOJANG OR MICROSOFT.
Minecraft は Mojang Synergies AB の商標です。Crate は個人が制作した非公式ツールです。
