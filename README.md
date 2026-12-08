<p align="center"><img src="docs/images/icon.png" width="96" alt="Crate"></p>

<h1 align="center">Crate</h1>
<p align="center"><b>マイクラ鯖づくりツール（Windows）</b><br>種類とバージョンを選ぶだけで、あなたのPCに起動できるマイクラ鯖を作ります。</p>

<p align="center">
  <a href="../../releases/latest"><b>⬇ ダウンロード（最新版）</b></a>
  ・ <a href="https://soume-yoimio.booth.pm/items/9328892">BOOTHでも配布中</a>
  ・ <a href="https://soume-yoimio.github.io/crate/">紹介ページ</a>
</p>

![コンソール画面](docs/images/console.png)

## できること

- **鯖をつくる** — Paper / Fabric / Forge / NeoForge / Velocity / Vanilla。Modrinth のMODパック、`.mrpack`、CurseForge のサーバーパックからも作れます
- **MOD・プラグイン** — Modrinth で検索して追加。前提MODは自動で入り、クライアント専用MODは知らせてくれます
- **Java は自動** — バージョンに合う Java（8 / 17 / 21 / 25）を自動でダウンロード
- **アプリ内コンソール** — ログ表示・コマンド送信・停止。参加中のプレイヤー、ホワイトリストで弾かれた人の「許可」もワンクリック
- **ワールド管理** — リセット（同じシード／ランダム／指定）、切り替え、シングルのワールドの取り込み、バックアップと復元
- **MODの更新** — 入っているMODの新しい版を確認して一括更新
- **定期メンテナンス** — 毎日決まった時刻に「予告 → 停止 → バックアップ → 再起動」
- **5つのテーマ** — 夜・月白・深海・ブロック・糸

| | |
|---|---|
| ![新しい鯖](docs/images/new-server.png) | ![ワールド](docs/images/world.png) |
| ![プラグイン](docs/images/plugins.png) | ![自動化](docs/images/automation.png) |

## 使い方

1. [Releases](../../releases/latest)（または [BOOTH](https://soume-yoimio.booth.pm/items/9328892)）から `Crate-vX.X.X.zip` をダウンロードして、好きな場所に展開
2. `Crate-setup.bat` をダブルクリック（最初の1回だけ）
   → `Crate.exe` ができて、スタートメニューとデスクトップに「Crate」が追加されます
3. 「Crate」を開いて、鯖の種類とバージョンを選んで「鯖を作る」

**必要なもの：** Windows 10 / 11、インターネット接続。PowerShell と Edge は Windows に最初から入っているので、追加のインストールは不要です。

### 「WindowsによってPCが保護されました」と出たら
ネットから落としたファイルには警告が出ることがあります。「詳細情報」→「実行」で進めます。
または、展開する前に zip を右クリック →「プロパティ」→「許可する」にチェックを入れてから展開してください。

### 友達と遊ぶには
同じ家のネットワーク外から入ってもらうには、ルーターのポート開放と Windows ファイアウォールの許可が必要です（ポート開放ツールなどを使ってください）。

## しくみ

- 画面：HTML / CSS / JavaScript（Edge のアプリウィンドウで表示）
- 処理：Windows PowerShell 5.1（ローカルでだけ動く小さなサーバー）
- `Crate.exe`：セットアップ時に Windows 標準の C# コンパイラでその場で作る小さなランチャー
- 外部サービス：Mojang・PaperMC・Fabric・Forge・NeoForge（鯖本体）、Modrinth（MOD）、Adoptium（Java）、GitHub（更新確認）
- 送信するのは上記へのダウンロード・検索のリクエストだけで、利用状況などの情報は集めていません

## 注意

- **NOT AN OFFICIAL MINECRAFT PRODUCT. NOT APPROVED BY OR ASSOCIATED WITH MOJANG OR MICROSOFT.**
  Minecraft は Mojang Synergies AB の商標です。Crate は個人が制作した非公式ツールです。
- 鯖を起動するには [Minecraft EULA](https://aka.ms/MinecraftEULA) への同意が必要です。
- 使用は自己責任でお願いします。大事なワールドはバックアップを取ってから操作してください。

## 制作

**宵澪 蒼紡（よいみお そうめ）** ・ [BOOTH](https://soume-yoimio.booth.pm/)

ライセンス：[MIT](LICENSE)
