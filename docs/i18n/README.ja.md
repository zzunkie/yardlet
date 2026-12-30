# Yardlet

[![CI](https://github.com/zzunkie/yardlet/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/zzunkie/yardlet/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/zzunkie/yardlet?label=release)](https://github.com/zzunkie/yardlet/releases/latest)
[![License: MIT](https://img.shields.io/github/license/zzunkie/yardlet)](../../LICENSE)
[![macOS 15+](https://img.shields.io/badge/macOS-15%2B-000000?logo=apple&logoColor=white)](#動作要件)

[English](../../README.md) | [한국어](README.ko.md) | 日本語 | [简体中文](README.zh-CN.md) | [繁體中文](README.zh-TW.md) | [Español](README.es.md) | [Deutsch](README.de.md) | [Français](README.fr.md) | [Português](README.pt-BR.md)

*このドキュメントは日本語訳です。更新の遅れや内容の差異がある場合は、[英語版の README](../../README.md) を正として参照してください。*

**最も軽快なコーディングエージェント デスクトップアプリ。**
Yardlet は、Codex、Claude Code、OpenCode、Antigravity CLI など普段使っている本物のエージェント CLI を、プロジェクトとタスクをまとめた 1 つのウィンドウで並べて動かせるネイティブ macOS 向け Agentic Development Environment（ADE）兼コーディングエージェントマルチプレクサです。各エージェント自身のループ、サインイン状態、セッション履歴をそのまま維持し、デフォルトではフックもラッパーも挟まず、各エージェントの設定ファイルにも一切書き込みません（[デフォルトでオフの設定](#デフォルトでオフの設定)を参照してください）。

```sh
brew install --cask zzunkie/tap/yardlet
```

[Mac 版をダウンロード（Apple シリコン）](https://dl.yardlet.app/readme/arm64) · [Intel（.dmg）](https://dl.yardlet.app/readme/x86_64) · [Web サイト（yardlet.app）](https://yardlet.app/ja/) · [リリース](https://github.com/zzunkie/yardlet/releases/latest)

[![Yardlet 36秒デモを見る（音声あり）](../images/demo-cover.jpg)](https://yardlet.app/ja/?demo=1)

Yardlet は Swift と SwiftUI で書いたネイティブアプリで、Web ビューではありません。メモリ使用量は初回起動後の待機時で 53 MiB、10 件のタスクを同時にストリーミングしている状態で 214 MiB です（各エージェント CLI 自体の分は除く。2026年11月、macOS 15.6 搭載の M1 Pro MacBook Pro 上の Yardlet 0.11.10 で計測）。エージェントを置き換えたりアカウントを中継したりせず、普段使っている CLI をサインイン済みのアカウントのまま起動します。

いずれ多くの開発者が自分専用のエージェント作業環境を持つことになるはずです。Yardlet も複数のエージェントとアカウントを毎日使い分ける作業場として始まり、まだ自分の環境を持っていない人に向けて公開しています。

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../images/main-dark.png">
  <img alt="Yardlet で開いている Codex タスクの画面。会話の横に、変更点、プルリクエストのチェック状況、進行状況、設定が表示されている" src="../images/main-light.png">
</picture>

## できること

- **すべてのエージェントを 1 つのウィンドウで。** Codex、Claude Code、OpenCode、Cursor Agent、Antigravity CLI、Kimi Code、Grok Build、Kiro CLI、Pi などが、同じサイドバー、会話ビュー、入力欄、承認カードを共有します。操作の位置は共通のまま、選べるモデルやオプションには各エージェント本来のものが並びます。
- **セッションは各エージェント本来の場所に残る。** Codex は通常の `CODEX_HOME` を、Claude Code は自身のストアを使うため、Yardlet で始めたセッションを元のアプリや CLI で再開でき、その逆も可能です。Yardlet が保持するのは自身のインデックス、下書き、既読状態だけです。
- **いつでもやめられる。** デフォルトでは、Yardlet は各エージェントの設定ファイルに何も書き込まず、起動時にツールを渡すだけです。終了したり削除したりしても、各エージェント本体・サインイン状態・セッション履歴は元のまま残り、元のアプリや CLI でそのまま続けられます（[アンインストール](#アンインストール)を参照してください）。
- **複数アカウントを並べて管理。** プロバイダごとに複数アカウントを登録し、クォータに余裕のあるアカウントでタスクを始められます。各アカウントのセッション上限と週間上限に加え、手元の Mac 上にある各エージェントのトランスクリプトから集計したトークン数を、日別・モデル別・プロジェクト別・タスク別に表示します（[トークン使用量](../TOKEN_USAGE.md)を参照してください）。
- **会話の横で作業内容をレビュー。** 直前ターンの差分、ファイル復元やフォーク、手元の `gh` でチェック状況を見られるプルリクエストタブ、ターミナル、ファイルペインを備えています。
  ローカルファイルは画像（アニメーションを含む）、PDF、macOS が再生できる動画・音声をプレビューできます。
  動画と音声は一時停止状態で開き、プレビューを閉じると停止します。動画は拡大されずペイン内に収まります。
- **全エージェント共通のコネクタ。** 手元の Mac 上で動く Yardlet 内蔵 MCP サーバー経由の Gmail、Google カレンダー、Google ドライブのほか、GitHub、Slack、1 回のサインインでつながる多数のリモート MCP サービスを使えます。一度設定したコネクタは起動するエージェントへ渡され、タスクごとにオフにもできます。
- **内蔵ブラウザ。** エージェントがブラウザツールで操作する様子を見守りながら使える Chromium パネルです。
- **iOS シミュレーター、Android エミュレーター、Android 実機。** サイドパネルのシミュレータータブに Xcode のシミュレーター、Android SDK のエミュレーター、`adb` で接続した実機をリアルタイム表示します。Simulator.app やエミュレーターウィンドウを開かずに、クリック、トラックパッド、キーボードで直接操作できます（[シミュレーター](../SIMULATOR.md)を参照してください）。
- **パーソナルエージェント。** コーディングタスクと並べて既存の ChatGPT dots とチャットでき、下書き保存やネイティブなファイルプレビューも使えます。アカウントは Codex ランタイム側にとどまるため、ブラウザを開いておく必要はありません（現在の制限は[パーソナルエージェント](../PERSONAL_AGENTS.md)を参照してください）。
- **スケジュールタスク**（Yardlet が開いている間に実行）と、別タスクの内容を読み取ったり、メッセージを送ったり、新しく起動したりできるセッションツールを備えています。
- **別の Mac のタスクを操作。** **設定 > リモート** のリンクで別の Mac の Yardlet と一度ペアリングすれば、同じネットワーク内、Tailscale 経由、またはエンドツーエンド暗号化リレー経由で、その Mac のタスクを専用ウィンドウ（**ファイル > Mac に接続…**）から確認・操作できます。サインイン状態とセッションは実行側の Mac にとどまります。

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../images/review-dark.png">
  <img alt="タスクの変更点のレビュー画面。会話の横のペインにファイルの差分が開いている" src="../images/review-light.png">
</picture>

## デフォルトでオフの設定

以下のオプションは Yardlet が普段触れない領域に踏み込むため、手動でオンにするまでオフになっており、オフに戻すと変更も取り消されます。

- **Antigravity タスクで今すぐ送信（実験的）**（**設定 > 一般**）：実行中の Antigravity タスクへ送ったメッセージを次のステップで届けます。オンの間は `~/.gemini/config/plugins/` 配下にプラグインフォルダが追加され、Yardlet 外を含むすべての会話で `agy` に読み込まれます。オフにするとこのフォルダは削除されます（Yardlet 本体を削除しただけでは消えません）。
- **カバーを閉じたままタスクを実行し続ける**（**設定 > 一般**）：root 権限で動くヘルパーを登録し、タスク実行中に Mac のカバーを閉じてもスリープしないようにします（[アクセス権限](#アクセス権限)を参照してください）。macOS はアプリ削除後もそのバックグラウンド項目を残すため、Yardlet をアンインストールする前にオフにしてください。

## 動作要件

- macOS 15 以降（Apple シリコンまたは Intel）。Intel 版は追加されたばかりのビルドで、固有の制限があります（[既知の制限事項](#既知の制限事項)を参照してください）。
- `codex` や `claude` など、サインイン済みのエージェント CLI が少なくとも 1 つインストールされていること。Yardlet は CLI 本来のサインイン状態をそのまま使い、別アプリからコピーしません。
- Windows（Preview）：x64 PC の Windows 11。
- Linux ホスト（Preview）：glibc 2.35 以降、libcurl、SQLite を備えた x86_64 または aarch64 の Linux。デスクトップアプリはまだなく、タスクは Mac アプリ、Windows アプリ、スマートフォンアプリから操作します。

## インストール

[Apple シリコン（M1 以降）](https://dl.yardlet.app/readme/arm64) または [Intel Mac](https://dl.yardlet.app/readme/x86_64) 向けの公証済みディスクイメージをダウンロードし、開いて Yardlet をアプリケーションフォルダへドラッグします（過去のバージョンやチェックサムは [Releases](https://github.com/zzunkie/yardlet/releases) にあります）。Mac に合うビルドを自動で選ぶ [Homebrew](https://github.com/zzunkie/homebrew-tap) でもインストールできます。

```sh
brew install --cask zzunkie/tap/yardlet
```

どちらの方法で入れても、以降は Yardlet が自動でアップデートします（[アップデート](#アップデート)を参照してください）。

`main` ブランチは最新リリースより先に進んでいる場合があるため、このリポジトリに書かれた機能がインストール済みのアプリにまだ入っていないことがあります。現在のバージョンは **Yardlet > Yardlet について** で確認でき、各バージョンの変更内容は [Releases](https://github.com/zzunkie/yardlet/releases) にまとまっています。

ソースからビルドする場合は、[開発](#開発)を参照してください。

### Windows（Preview）

[リリース](https://github.com/zzunkie/yardlet/releases/latest)から `YardletApp-win-Setup.exe` をダウンロードしてください。管理者権限なしで現在の Windows ユーザーに Yardlet をインストールし、その後は自動でアップデートします。同じページの `YardletApp-win-Portable.zip` はインストール不要です。自分のフォルダにすべて展開し、その中の `Yardlet.exe` を開いてください。こちらも自動でアップデートします。Windows アプリでできることと Mac との違いは [docs/WINDOWS_APP.md](../WINDOWS_APP.md) にあります。

### Linux ホスト（Preview）

Linux では Yardlet は画面なしで動き、デスクトップアプリはまだありません。`yardlet host` がサーバー、仮想マシン、常時稼働のコンピュータにインストールされたエージェント CLI を実行し、そのタスクは Mac アプリ、Windows アプリ、スマートフォンアプリから操作します。root 権限なしで自分のアカウントにインストールされます。

```sh
curl -fsSL https://github.com/zzunkie/yardlet/releases/latest/download/yardlet-host-install.sh | sh
yardlet host service install
yardlet host pair
```

`yardlet host service install` はホストを systemd のユーザーサービスとして動かし続け、`yardlet host pair` はデバイスをペアリングするための QR コードとリンクを表示します。アップデート、削除、その他のコマンドは [docs/LINUX_HOST.md](../LINUX_HOST.md) にあります。

### アップデート

Yardlet は [Sparkle](https://sparkle-project.org) で自動アップデートします。1 日に 1 回 `https://yardlet.app/appcast.xml`（Intel 版では Intel 版へ更新する `appcast-x86_64.xml`）を読み込み、新しいバージョンがあればバックグラウンドでダウンロードして、Yardlet の終了時に適用します。**Yardlet > アップデートを確認…** を選ぶと今すぐ確認でき、**インストールして再起動** を実行できます。実行中のタスクがある場合は、完了を待ってから再起動するか（Restart When Tasks Finish）、今すぐインストールして再起動するか（Install and Restart、続行できるタスクは再起動後に続きから再開します）、キャンセルするかを確認します。待機中は Yardlet メニューに **アップデート待機中** と表示され、**アップデートをキャンセル** を選ぶと次回の終了時まで持ち越されます。**設定 > 一般 > アップデートを自動的に確認** をオフにすると、手動で確認するまで通信しません。

インストールされるのは、Yardlet に組み込まれたリリース鍵と同一の Developer ID の両方で署名されたアップデートのみで、ダウンロードしたファイルは展開前にリリース鍵で検証されます。Sparkle は設定を Yardlet の環境設定内（`SU` で始まるキー）に、ダウンロードファイルを `~/Library/Caches/com.zzunkie.yardlet/org.sparkle-project.Sparkle/` に保存します。ログイン項目、Launch Agent、システムヘルパーはインストールせず、インストーラーは更新の適用中だけ動作します。

### アンインストール

Yardlet を終了してゴミ箱に入れるか、`brew uninstall --cask zzunkie/tap/yardlet` を実行します。各エージェント本体、サインイン状態、セッション履歴は変わりません。**設定 > 一般 > カバーを閉じたままタスクを実行し続ける** がオンなら先にオフにしてください。macOS はアプリ削除後もバックグラウンド項目を残します（本体削除後は何も実行されなくなりますが、**システム設定 > 一般 > ログイン項目と機能拡張** から Yardlet をオフにすることもできます）。**Antigravity タスクで今すぐ送信（実験的）** がオンの場合も、先にオフにすると `~/.gemini/config/plugins/` からプラグインフォルダが削除されます。

Yardlet に保存したパスワードを残したい場合は、**設定 > パスワード** の **書き出す** で、Yardlet に再読み込みできる暗号化バックアップか、他のパスワードマネージャー向けの CSV ファイルとして保存しておけます（パスキーは含まれません）。Yardlet 自身のデータもすべて削除する場合は、以下を消去してください。

- `~/.yardlet`（タスク一覧、下書き、既読状態）と `~/Library/Application Support/Yardlet`（ブラウザプロファイル、ステージ済みのアップデート）。`brew uninstall --zap --cask zzunkie/tap/yardlet` を使うと、これらと Yardlet のキャッシュ・環境設定をまとめて削除できます。
- `~/Library/Logs/Yardlet`（「プライバシー」に記載のハングログ）。
- ユーザーキャッシュフォルダ（`open "$(getconf DARWIN_USER_CACHE_DIR)"`）内の `Yardlet Agents`（エージェントを起動するヘルパーのコピー）。
- キーチェーンアクセス内の、`Yardlet` で始まる項目（コネクタのサインイン、スマートフォンリモート、パスワード保管庫）、および Chromium 自体を使っていない場合は `Chromium Safe Storage`。
- **システム設定 > プライバシーとセキュリティ** にある Yardlet の項目。

## プライバシー

Yardlet にアナリティクスはありません。利用データを収集・送信せず、作業内容がサーバーに送られることもありません。タスクのメタデータ、下書き、既読キャッシュは `~/.yardlet` に保存され、エージェントのセッションは各エージェント自身のストアに残ります。スマートフォンや別の Mac をリモート機能でペアリングし、同じネットワーク外から接続する場合は、エンドツーエンド暗号化されたメッセージが `relay.yardlet.app` の Yardlet リレーを通過します。リレーは内容を読めず、保存もしません（[relay/README.md](../../relay/README.md)）。Mac はより近いことの多い `yardlet-relay-pages.pages.dev` の同一リレーにも接続を試み、先に応答した方を使います。

コネクタのサインイン情報は macOS キーチェーンに保存され、コネクタの通信は Mac から各サービスへ直接送られます。エージェントがコネクタ経由で読み取った内容は、お使いのアカウントのもとでそのエージェントのプロバイダに送られます。1 日 1 回のアップデート確認では、User-Agent に Yardlet と Sparkle のバージョンを含めて `yardlet.app` から appcast を取得しますが、システムプロファイルは送信しません。アップデート本体は GitHub Releases からダウンロードされます。

サーバー側では、到達した通信の件数だけを匿名で集計しています。対象はリレーの接続とプッシュ、リモートのサインインと登録済み Mac 数、Yardlet のバージョン・アーキテクチャ別のアップデート確認数、`dl.yardlet.app` 経由のリンク・アーキテクチャ別ダウンロード数です。これらの集計に IP アドレス、端末、アカウント、ルーム、メッセージは含まれません（[relay/README.md](../../relay/README.md#what-is-counted)）。アプリ内から送ったフィードバックは、送信画面に表示される内容（アプリバージョン、画面、問題報告の場合は macOS バージョン・エージェント・エラーコード）および任意で入力した返信先アドレスとともに、非公開のメールとして Yardlet チームへ届きます。リレーは転送するだけで控えや IP アドレスを保存しません（[relay/README.md](../../relay/README.md#feedback)）。

Yardlet のメインスレッドが 250 ms を超えてビジー状態になると、時刻とスタック（関数名のみ）を `~/Library/Logs/Yardlet/hangs.log`（過去の分は `hangs.1.log` 〜 `hangs.4.log`、合計約 20 MB まで）に書き出します。外部には送信されません。`defaults write com.zzunkie.yardlet Yardlet.debug.hangLog -bool NO` を実行すると次回起動時から無効にできます。詳しくは[プライバシーポリシー](https://yardlet.app/privacy.html)をご覧ください。

## アクセス権限

Yardlet はサンドボックス化されていません。起動したエージェントは、ターミナルで動かしたときと同じくユーザー権限のもとで、それぞれの承認設定やサンドボックス設定に従って動作します。以下のアクセス権限は記載した機能にのみ使い、初回利用時に macOS から許可を求められます。

- **カメラとマイク**：内蔵ブラウザで許可したサイト、またはターミナル内のプログラム。
- **Bluetooth と USB**：内蔵ブラウザでの、スマートフォン・タブレットのパスキーやセキュリティキーの利用。
- **オートメーション（Apple Events）**：ターミナル内のプログラムが他のアプリを制御しようとする場合。
- **カレンダー、リマインダー、連絡先**：Apple カレンダー、リマインダー、連絡先の各コネクタをオンにした場合。
- **ローカルネットワーク**：スマートフォンリモートがオンのときに、同じ Wi-Fi 上のスマートフォンがこの Mac を見つけるため。

エージェントは **Yardlet Agents** として権限を求めます。Claude Code をはじめ Yardlet が起動するエージェントとローカル MCP サーバーは、Yardlet 本体に与えた権限を引き継がず、コマンド向けの同種のアクセス権限を持つ Yardlet Agents として許可を求めます。エージェントが初めて権限を必要とするとき（たとえばデスクトップ上のプロジェクトフォルダへのアクセス）に macOS が確認を出し、**システム設定 > プライバシーとセキュリティ** では Yardlet とは別に Yardlet Agents が表示されます。エージェント CLI が自身をアップデートしても許可は引き継がれます。ターミナルで実行するプログラムは、標準のターミナルと同じく Yardlet として権限を求めます。

アプリバンドル内の 4 つのヘルパーが、メインプロセスの外で処理を担当します。

- **ブラウザホスト**は、内蔵 Chromium（CEF）ブラウザを別プロセスで動かし、プロファイルを `~/Library/Application Support/Yardlet` 配下に保存します。
- **`yardlet-mcp`** は、Yardlet が起動する各エージェントセッションに追加する小型の stdio MCP サーバーです。各エージェントのセッション単位オプション経由で渡され、設定ファイルには書き込みません。エージェントからのブラウザツール、コネクタ、セッションツールの呼び出しを、ローカルソケット経由で実行中の Yardlet へ転送します。
- **Yardlet Agents** はエージェントを起動します（上記参照）。ユーザーキャッシュフォルダ内のコピーから起動し、自身の署名と照合したうえで、呼び出し元の Yardlet が依頼した処理だけを実行します。
- **リッドヘルパー**は、**設定 > 一般 > カバーを閉じたままタスクを実行し続ける** がオンの間だけ動作します（デフォルトはオフ）。カバーを閉じた状態で Mac をスリープさせないシステム設定に root 権限が必要なため、launch daemon として root で動作します。タスク実行中だけその設定を有効にし、タスク終了時、Yardlet の終了・クラッシュ時、Mac の起動時に元へ戻します。オプションをオフにするとヘルパーの登録が解除されます。

## 既知の制限事項

- Intel 版は追加されたばかりのビルドです。実機で確認できたのは macOS 15.8 上の 2018 Mac mini（Intel UHD Graphics 630）1 台のみで、起動、タスクのストリーミング、内蔵ブラウザの描画までは確認していますが、他の Intel GPU（Iris、AMD Radeon）や Intel Mac 上の macOS 26 は未検証です。CI では毎晩およびバンドル生成に影響する変更のたびに Intel の macOS 15 と 26 で起動確認を行っていますが、仮想 GPU のみのため、内蔵ブラウザは描画前に停止することがよくあります。Intel Mac で試した方は、特に内蔵ブラウザが閉じたり真っ白のままになったりした場合に、ぜひ状況をお知らせください。「Intel」を選んだ[バグ報告](https://github.com/zzunkie/yardlet/issues/new?template=bug_report.yml)、または [Discussions](https://github.com/zzunkie/yardlet/discussions) への投稿をお待ちしています。
- Intel Mac では、内蔵ブラウザで H.264 動画や AAC 音声（多くのサイトの MP4 動画など）を再生できません。WebM 動画（VP9、AV1）は再生できます。Intel 版ではこれらのコーデックを含まない CEF 標準の Chromium ビルドを使っているためです（Apple シリコン版には含まれています）。
- コネクタ、ブラウザツール、セッションツールを使えるのは、Codex、Claude Code、および ACP 対応エージェント（OpenCode、Antigravity CLI、Kimi Code、Grok Build、Hermes、Kiro CLI）です。Cursor Agent、Pi、Muse Code には 1 セッション単位で MCP サーバーを追加する手段がないため、これらの機能なしで動作します。
- スケジュールタスクは Yardlet が開いている間だけ実行されます。閉じていた間に予定時刻を過ぎたタスクは、7 日以内にアプリを再び開いたときに 1 回だけ実行されます。1 回限りの継続実行は、対象タスクが実行中の場合、予定時刻から最大 24 時間まで空きを待ちます。繰り返し実行と手動実行では、実行中のタスクはスキップされます。
- 内蔵ブラウザでは iCloud キーチェーンに保存されたパスキーを使えません（[docs/BROWSER_HOST.md](../BROWSER_HOST.md)）。
- パーソナルエージェントには固有の制限があります（[docs/PERSONAL_AGENTS.md](../PERSONAL_AGENTS.md)）。
- Yardlet は 1 人でメンテナンスしており、修正の対象は最新リリースのみです（[SECURITY.md](../../SECURITY.md)）。

## ロードマップとフィードバック

進行中の作業と今後の予定は[ロードマップ](https://github.com/users/zzunkie/projects/1)に、各リリースに含まれる作業は[マイルストーン](https://github.com/zzunkie/yardlet/milestones)にまとめています。バグ報告やアイデアは [Issues](https://github.com/zzunkie/yardlet/issues/new/choose)、質問は [Discussions](https://github.com/zzunkie/yardlet/discussions) へお寄せください。プルリクエストを送る場合は [CONTRIBUTING.md](../../CONTRIBUTING.md) を参照してください。

**ヘルプ > 問題を報告…**（エラー詳細にある同じ項目も含む）を選ぶと、Yardlet・macOS・エージェント CLI の各バージョンと、ホームフォルダ・ユーザー名・メールアドレスを取り除いたエラーメッセージが自動入力された状態で、ブラウザにバグ報告フォームが開きます。GitHub 上で送信するまで何も送られません。**ヘルプ > 診断ログを表示** を選ぶと、添付するログを選べるように Yardlet のログフォルダが開きます。

## ライセンス

[MIT](../../LICENSE) です。同梱するサードパーティ製ソフトウェアや商標は [THIRD_PARTY_NOTICES.md](../../THIRD_PARTY_NOTICES.md) に記載しています。対応エージェントの製品名・ロゴは各所有者に帰属します。Yardlet はこれらと提携しておらず、推奨も受けていません。

## 開発

ビルドには Xcode 27.1 以降（Swift 6.4）が必要です。Xcode 26 では Yardlet をコンパイルできません。

```bash
swift build --build-system native
./scripts/test-fast.sh
swift run --build-system native NativeHarnessClient
```

デフォルトのビルドシステムは SwiftTerm の Metal シェーダーもコンパイルするため、Metal ツールチェーンがない環境では停止します。`--build-system native` を付けると、それなしでビルドできます。`scripts/test-fast.sh` はレンダリング、QA フィクスチャ、パフォーマンス計測を除く全テストを実行します（ドキュメント以外の変更を含む各プルリクエストで CI が実行するものと同じです）。`scripts/test-fast.sh --excluded` は除外分のみを実行し（`main` 上で毎晩 CI が実行）、`swift test --build-system native` は全テストを実行します。除外テストに含まれるドロップテストは Yardlet のタスク型を参照するため、その Mac で一度 Yardlet アプリを開いて Launch Services に登録しておく必要があります。

開発中に通常の登録済み macOS アプリケーションバンドルを作るには、次のように実行します。

```bash
./scripts/build-app.sh
open .build/Yardlet.app
```

インストール済みのアプリを Yardlet 内から更新する（たとえば Yardlet 上のタスクで Yardlet 自体を開発している場合）には、リリースバンドルをビルドしてステージしたうえで **Yardlet > アップデートをインストール…** を選びます。Sparkle のフィードと鍵なしでビルドされたバンドル（[リリース](#リリース)を参照）では、**アップデートを確認…** の代わりにこのメニューが表示され、外部へのアップデート確認は行いません。

```bash
./scripts/build-app.sh release && ./scripts/stage-update.sh
```

ステージングはバンドルを検証して `~/Library/Application Support/Yardlet/Updates/Pending` にコピーするだけで、インストール済みのアプリには一切触れません。**アップデートをインストール…** は確認ダイアログを出し、通常の終了経路（実行中タスクの警告を含む）で Yardlet を終了させたあと、分離されたインストーラーがアプリ終了後にバンドルを入れ替え、前のバンドルを `Updates/Previous` に残して Yardlet を再起動します。タスク、下書き、履歴はバンドルの外に保存されています。インストーラーのログは `Updates/install.log` に出力されます。

**アップデートをインストール…** は新しいビルド、または同じビルド番号（`CFBundleVersion`）の別ビルドのみ適用できます。インストール済みアプリより小さいビルド番号のステージ済みビルドは、ステージ時、案内時、インストーラー実行時のそれぞれで拒否されます。以前のビルドへ戻すには、手動でアプリを差し替えてください（前のバンドルは `Updates/Previous` にあります）。タスク実行中には **タスク完了後に再起動** も選べ、すべてのタスクとサブエージェントが数秒間停止するのを待ってから、ステージ済みビルドが選択時と同じであることを確認し、同じ終了経路でインストールします。待機中は Yardlet メニューにその旨が表示され、**アップデートをキャンセル** で中止できます。

ステージ済みのビルドがあると、Claude アプリがダウンロード済みアップデートを案内するのと同様に、確認操作なしでも通知されます。サイドバー下部のアカウントボタンの上、およびメニューバーの「終了」の上に **再起動してアップデート** が表示され、どちらからも **アップデートをインストール…** を開けます。ウィンドウを開いたとき、Yardlet が最前面になったとき、および 1 分ごとにチェックしますが、確認するのはステージ済みビルドが Yardlet のもので、インストール中のものと異なり、かつ古いビルドではないことだけです。署名はインストール時に検証されます。Sparkle でアップデートするビルドでは、この確認を行いません。

バンドルスクリプトは、既存のリソース配置を維持するため SwiftPM のネイティブビルドエンジンを使います。デフォルトが Swift Build のツールチェーンでは、同じパイプラインを使うために `swift test --build-system native` を指定してください。バンドルスクリプトのエンジンを上書きするには `YARDLET_BUILD_SYSTEM` を設定します。

小さな変更では、`./scripts/test-fast.sh` がウィンドウレス描画、QA フィクスチャ、パフォーマンス計測を除くすべてのテストを実行します（ビルド後およそ 3 分。全スイートを直列実行すると約 15 分）。`swift test --parallel` がテストごとにプロセスを起動するのに対し、このスクリプトは XCTest のテストを最大 64 件のバッチにまとめ、1 バッチを 1 つの xctest プロセスで 4 プロセス並列実行します（`scripts/xctest-batches.py`）。プロセスがクラッシュしたテストは失敗扱いとなり、同じバッチの残りのテストは新しいプロセスで再実行されます。リリース前には全スイートを実行してください。

`scripts/test-fast.sh`、`scripts/build-app.sh`、`scripts/build-cef.sh`、およびパフォーマンスベンチマークは、Mac 上の全チェックアウトで共有されるロック `~/Library/Caches/yardlet-heavy-build.lock` を最初に待ちます。これにより、同時に開始されたビルドやテストが並走せず順番に実行され、ベンチマーク以外はロック保持中に低優先度で動作します（`scripts/heavy-lock.sh`）。CI では待機しません。手動ビルドでも同じ順番待ちに参加するには、次のように実行します。
`nice -n 10 /usr/bin/lockf -t 21600 ~/Library/Caches/yardlet-heavy-build.lock swift build --build-system native`

`./scripts/perf-bench/run.sh --build` はパフォーマンスベンチマークを実行します。画面外の QA 用コピーでアプリ全体の固定シーン（起動、待機、ストリーミング、長い Codex 履歴、長いサイドバー、ブラウザタブ）とテストスイートのベンチマークを計測し、同じ Mac での前回結果と比較します。詳しくは [docs/PERFORMANCE_BENCH.md](../PERFORMANCE_BENCH.md) を参照してください。

シミュレーター周りの QA スクリプトは以下のとおりです。

- `./scripts/simulator-qa/run-check.sh`：実行用に一時作成した iOS シミュレーターをウィンドウなしで起動し、シミュレーターホスト（iOS シミュレーターを表示・操作するヘルパー）を検証して、終了後（失敗時も含む）に削除します。iOS シミュレーターランタイム入りの Xcode が必要で、既存のシミュレーターには影響しません。
- `./scripts/simulator-qa/run-panel-check.sh`：バックグラウンド起動した QA コピーで同様にシミュレータータブを検証し、そのコピーの `yardlet-mcp` 経由でエージェントのシミュレーターツールを呼び出します（[docs/SIMULATOR.md](../SIMULATOR.md) の「Checking it」を参照）。
- `./scripts/simulator-qa/run-android-check.sh` / `./scripts/simulator-qa/run-android-panel-check.sh`：専用フォルダに一時作成した AVD を使って Android エミュレーターの画面表示とシミュレータータブを検証し、終了後に削除します（パネル検証ではネットワーク上の端末として `adb connect` での接続も確認します）。システムイメージ導入済みの Android SDK が必要で、他のエミュレーターや端末、adb サーバーには影響しません。
- `./scripts/simulator-qa/run-android-install-check.sh`：一時ホームへタブ経由で Android SDK を実際にインストールして削除する検証を行います（約 2.3 GB）。
- `./scripts/simulator-qa/run-android-device-check.sh <serial>`：USB 接続され、画面が点灯・ロック解除された実機でタブを検証します（端末上では設定アプリのみを開きます）。

バンドルにはウィンドウ内ブラウザ（別プロセスのブラウザホストで動く Chromium Embedded Framework）が含まれます。スクリプトは `~/Library/Caches/Yardlet/CEF/` にあるアーキテクチャ固定の CEF 配布物を使ってハッシュを検証し、存在しない場合はダウンロードコマンドを表示して停止します。`YARDLET_DOWNLOAD_CEF=1` を指定すると自動でダウンロードします。デバッグバンドルは `YARDLET_WITHOUT_CEF=1` で CEF なしにビルドできます。`swift build`、`swift run`、`swift test` は CEF を必要とせず、WebKit プレビューにフォールバックします。詳しくは [docs/BROWSER_HOST.md](../BROWSER_HOST.md) を参照してください。

バンドルには Android エミュレーターの画面表示に使う scrcpy サーバーも含まれます。スクリプトは初回ビルド時に固定リリースを `~/Library/Caches/Yardlet/scrcpy/` へダウンロードし、毎回のビルドで SHA-256 を検証します（[docs/SIMULATOR.md](../SIMULATOR.md) の「The screen」を参照）。

バンドルはビルドを実行する Mac 向けに作られます。`YARDLET_ARCHS=x86_64` を指定すると Intel 版 CEF を使って Intel Mac 向けにビルドします。`YARDLET_ARCHS="arm64 x86_64"` は各実行ファイルを `lipo` で結合したユニバーサルバンドルを作りますが、CEF ビルドが単一アーキテクチャ専用のため、`YARDLET_WITHOUT_CEF=1` のデバッグバンドルになります。

CI では毎晩 `main` に対して、また手動実行時およびバンドル生成に影響するプッシュ・プルリクエスト時に、各アーキテクチャのリリースバンドルをディスクイメージにしてビルドします。Apple シリコンおよび Intel の macOS 15、さらに Intel の macOS 26 で起動確認を行い、同じアーキテクチャのデバッグバンドルでブラウザパネルを開きます（`.github/workflows/launch.yml`）。Intel では、GitHub の Intel Mac が仮想 GPU で Chromium が描画を始められないことが多いため、ブラウザチェックは結果の報告のみにとどめます。

新しい SDK で追加された API に macOS 15 より新しい旨のマークが付いていないと強リンクされ、その API を持たない macOS 15 リリースでは `main` 到達前にアプリが停止します。`./scripts/check-macos-symbols.sh <app> <SDK>` はバンドルが macOS からインポートするシンボルを古い SDK と照合します。CI の macOS 15 イメージは最新の 15.x で動くため、CI では Xcode 16.0 の macOS 15.0 SDK に対して検証しています。

### iPhoneアプリ

iPhone アプリは `Apps/iOS` にある Xcode プロジェクトで、Mac のリモート機能と同じ `YardletRemote` パッケージターゲットをビルドします。Mac あり・なしそれぞれのビルド方法と実行方法は [Apps/iOS/README.md](../../Apps/iOS/README.md) に記載しています。

### スクリーンショットとデモ動画

デバッグビルドには、公開用のスクリーンショットと動画のためのショーケースシーン（`--ui-fixture=showcase`）が入っています。架空のプロジェクト、人物、アカウント（英語）で構成され、Codex、Claude Code、OpenCode のタスクと、チェックに合格したプルリクエストが表示されます。`--ui-fixture-playback` を付けると録画用に一連の流れを繰り返し再生し、実行中の Claude Code タスクの横で、余裕のあるアカウントから Codex タスクを開始します。`scripts/showcase/capture.sh <folder>` は、独自のバンドル識別子と一時ホームを与えた `.build/Yardlet.app` の QA コピーからライトモード・ダークモード両方の静止画とループ動画を撮影し、終了後にそのコピーをゴミ箱へ移します。画面のロックが解除されており、画面収録の権限が許可されている必要があります。シーンとファイル名はスクリプトのヘッダーを参照してください。

### 署名と公証

macOS ビルドは SDK 経由で SQLite を解決して `/usr/lib/libsqlite3.dylib` にリンクするため、Developer ID のライブラリ検証がローカルの Homebrew パッケージに依存しません。

`build-app.sh` は従来どおりデフォルトでアドホック署名を行います。キーチェーン内の証明書で署名（Hardened Runtime と `Packaging/Entitlements` の各エンタイトルメントを `scripts/sign-app.sh` で内側から順に適用）し、公証するには次のように実行します。

```bash
YARDLET_SIGNING_IDENTITY="Developer ID Application: <name> (<team>)" ./scripts/build-app.sh release
./scripts/notarize.sh --dry-run   # ローカル検証のみ。外部送信は行いません
./scripts/notarize.sh             # 送信・待機・ステープル：アプリ本体、次に .build/Yardlet-<version>.dmg
```

- Mac ごとに 1 回、ターミナルで公証用の認証情報を保存します。`notarytool` が App 用パスワード（appleid.apple.com > サインインとセキュリティ）を求め、ログインキーチェーンに保存します。スクリプト自体はパスワードを扱いません。
  `xcrun notarytool store-credentials yardlet-notary --apple-id <Apple ID email> --team-id <team>`
  別のプロファイル名を使う場合は `--keychain-profile <name>` または `YARDLET_NOTARY_PROFILE` を指定します。
- `notarize.sh` はまずすべての Mach-O について、Developer ID 署名、セキュアタイムスタンプ、Hardened Runtime、`get-task-allow` が付いていないこと、およびプロファイルの存在を確認します。続いてアプリを zip にして提出・ステープルし、ステープル済みアプリと `/Applications` へのリンクをディスクイメージ（`--output <file.dmg>`）にまとめ、アプリと同じ証明書でイメージに署名して提出・ステープルし、両方に対して `spctl` を実行します。
- エンタイトルメント：Renderer と GPU の両ヘルパーには `cs.allow-jit`（Chrome と同様）、ブラウザホストにはパスキー用の Bluetooth と USB を付与します。アプリ本体には起動するホスト向けの Bluetooth に加えて、macOS が Yardlet に帰属させるターミナル内プログラム向けの Apple Events・マイク・カメラ・カレンダー・連絡先を、Yardlet Agents には起動するエージェント向けに同じプライバシーエンタイトルメントを付与します。それぞれ `Info.plist` に用途説明文字列を持ちます。
- Yardlet Agents（`Contents/Helpers/Yardlet Agents.app`）は識別子 `<app identifier>.agents` で署名されます。実行するプログラムとその引数・環境変数・作業フォルダを、起動元の Yardlet からローカルソケット越しに受け取ります。Yardlet は designated requirement によってヘルパー自身のコードを実行しているプロセスにのみ情報を渡し、チーム署名されたヘルパーはその識別子を持ち同じチームで署名されたアプリからの依頼だけを受け付けます。すべてのエージェントは自身の署名にかかわらずこの経路で起動され、ヘルパーは自身のコマンドラインで指定されたプログラムを実行しません。ヘルパーを含まないビルドでは、エージェントは Yardlet の直接の子プロセスとして起動します。
- **設定 > 一般 > カバーを閉じたままタスクを実行し続ける** の背後にあるリッドヘルパー（`Contents/Helpers/yardlet-lid-helper`、launchd プロパティリストは `Contents/Library/LaunchDaemons`）は、ラベル `<app identifier>.lid-helper` を識別子として署名されます。アプリとヘルパーは同じチームで署名されている場合にのみ互いを受け入れ、プロパティリスト内の起動制約（`SpawnConstraint`、チーム ID は `sign-app.sh` が記入）により、launchd が他の実行ファイルを root として起動できないようにしています。アドホック署名のビルドはチームを持たないため、プロパティリストを含まずヘルパーも提供しません。
- シミュレーターホスト（`Contents/Helpers/Yardlet Simulator Host.app`）にはエンタイトルメントがなく、アプリ本体にも `disable-library-validation` は付いていません。実行時に Apple 署名の Xcode の SimulatorKit と CoreSimulator を読み込みます。Yardlet は macOS のプライバシー管理上でこのヘルパーを独立した責任主体として起動するため、Yardlet に与えられた権限は引き継ぎません。デスクトップ・書類・ダウンロード内にある開発ビルドのヘルパーは一時フォルダにコピーしてから起動するため、macOS からフォルダアクセスを求められません。このヘルパーは `AXIsProcessTrusted` を呼び出さないため、プライバシーとセキュリティの「アクセシビリティ」に並ぶこともありません。起動時に `sandbox-exec` でサンドボックス（`SimulatorHostSandbox`）を適用し、読み取りは自身のバンドル、Xcode、CoreSimulator、シミュレーターランタイムのみ、書き込みは Metal のシェーダーキャッシュのみに制限します。Apple の基本プロファイル以外で到達できるのは Yardlet のサーフェスポートのみで、ネットワークアクセスはありません。
- Developer ID 証明書での署名にはセキュアタイムスタンプ（Apple のタイムスタンプサーバー）が付与されます。ローカル確認用の Apple Development などその他の証明書では、`YARDLET_SIGNING_TIMESTAMP=1` を指定しない限りタイムスタンプなしで署名します。公証できるのは Developer ID ビルドのみです。
- `YARDLET_PROVISIONING_PROFILE=<path>` を指定すると、Developer ID プロビジョニングプロファイルがブラウザホスト（`Yardlet Browser Host.app/Contents/embedded.provisionprofile`）に埋め込まれ、許可されたエンタイトルメントが付与されます。プロファイルは App ID `<team>.com.zzunkie.yardlet.browser-host` 用である必要があり、アプリ本体には不要です。標準の CEF ビルドはキーチェーングループにチーム ID を持たないため Touch ID パスキーは無効のままですが、`YARDLET_PATCH_CEF_WEBAUTHN_GROUP=1` を指定すると署名チームの ID を付与します（docs/BROWSER_HOST.md §7）。リリースには両方が含まれ、`release.sh` はプロファイルを必須とします。
- Developer ID ビルドではブラウザの Cookie 鍵をモックキーチェーンではなくログインキーチェーンに保存するため、切り替え後に一度だけ内蔵ブラウザ内の各サイトへ再サインインが必要です。
- インストール済みアプリが Developer ID で署名されている場合、`stage-update.sh` と **アップデートをインストール…** はその designated requirement（同一識別子・同一チーム）を満たすビルドだけを受け付けます。アップデートも同じ証明書でビルドしてください。
- `sign-app.sh` は Sparkle の Developer ID 向けドキュメントに従い、Sparkle フレームワークを内側から外側へ（XPC サービス、`Autoupdate`、`Updater.app`、最後にフレームワーク本体）同じ証明書、Hardened Runtime、タイムスタンプで署名します。公証チェックでは他の Mach-O と同様にこれらも検証されます。

### リリース

`scripts/release.sh` はリリース資材を準備しますが、公開は行いません。

```bash
YARDLET_SIGNING_IDENTITY="Developer ID Application: <name> (<team>)" ./scripts/release.sh \
  --appcast <yardlet-site checkout>/appcast.xml \
  --appcast-x86_64 <yardlet-site checkout>/appcast-x86_64.xml --notes notes.md
```

Apple シリコン向けと Intel Mac 向けに 2 回リリースビルドを作成します。各回で対応アーキテクチャの CEF ビルド、そのアーキテクチャ用の Sparkle フィード（`YARDLET_SPARKLE_FEED_URL`、既定値は `https://yardlet.app/appcast.xml`、Intel 用は `.xml` の前に `-x86_64` を付けた URL）および公開鍵を組み込んでリリースバンドルをビルドし、`notarize.sh` でアプリとディスクイメージ（`Yardlet-<version>.dmg`、Intel 用は `Yardlet-<version>-x86_64.dmg`）を公証します。さらに Sparkle の `generate_appcast` でイメージに EdDSA 鍵で署名し、GitHub リリース `v<version>` 配下のダウンロード URL を指す各アーキテクチャの appcast を書き出します。

続いて、各イメージ内の全実行ファイルが対象アーキテクチャであること、ブラウザホストにプロファイルと Touch ID 用キーチェーングループが入っていること、アプリに組み込んだ鍵で署名を検証できることを確認したうえで、公開手順を表示します。手順は、両イメージを添えた GitHub ドラフトリリースの作成、macOS 15 と 26 でドラフトのイメージを開いてアプリとブラウザホストを起動する "Check a release's disk images" ワークフロー（`.github/workflows/release-check.yml`）の実行、合格後のドラフト公開、サイト上の両 appcast 更新、Homebrew cask の 2 つのハッシュ更新です。成果物はすべて `.build/release-<version>/arm64/` と `.build/release-<version>/x86_64/` に出力されます。

- 先に `Packaging/Info.plist` の `CFBundleShortVersionString` と `CFBundleVersion` を上げてコミットしてください。Sparkle は `CFBundleVersion` で更新順を判定します。
- そのコミットで先にパフォーマンスベンチマークを実行し、すべてのバジェットを満たしていることを確認してください（[docs/PERFORMANCE_BENCH.md](../PERFORMANCE_BENCH.md) の「Before a release」を参照）。
- EdDSA 鍵はメンテナーごとに 1 回作成します。`.build/artifacts/sparkle/Sparkle/bin/generate_keys --account yardlet` を実行するとログインキーチェーンに秘密鍵が作られて公開鍵が表示され、`release.sh` は `generate_keys --account yardlet -p` で公開鍵を読み戻します（または `YARDLET_SPARKLE_PUBLIC_KEY` を設定。別アカウント名は `YARDLET_SPARKLE_ACCOUNT`）。`generate_keys --account yardlet -x <file>` でコピーを 1 つ書き出し、リポジトリには入れずオフラインで保管してください。この鍵を失うと、インストール済みアプリは Sparkle の鍵ローテーション（新しい鍵と同じ Developer ID）経由でしかアップデートできなくなります。
- `build-app.sh` は `YARDLET_SPARKLE_FEED_URL` と `YARDLET_SPARKLE_PUBLIC_KEY` の両方が設定されている場合のみ `SUFeedURL` と `SUPublicEDKey` を書き込みます。`prepare-qa.sh` が作る QA コピーではこれらを除外します。
- `--skip-notarize` を付けるとローカルで手順を試せます（作成されるイメージは公開しないでください）。`--ed-key-file <file>` はキーチェーンの代わりに鍵ファイルで署名します。

Touch ID の QA を行うには、署名チーム配下に明示的な App ID `com.zzunkie.yardlet.browser-host` を登録し、既存の Developer ID Application 証明書を使ってその **Developer ID** プロビジョニングプロファイルを作成します。ダウンロードしたプロファイルはチェックアウトの外（たとえば `~/Library/Developer/Yardlet/` 配下）に保存し、決してコミットしないでください。チームと `com.apple.application-identifier` が署名証明書およびホストと一致し、有効期限が未来であり、`ProvisionsAllDevices` が true である必要があります。また、パッチ済み CEF ビルドが使うキーチェーングループ（`<team>.com.zzunkie.webauthn` および `…webauthn-uvk`、通常は `<team>.*` 経由）を許可している必要があります。現在の Developer ポータルに独立した Keychain Sharing チェックボックスはないため、無関係なケイパビリティを有効にするのではなく、生成されたプロファイルの内容を確認してください。Apple の[キーチェーン共有のドキュメント](https://developer.apple.com/documentation/xcode/configuring-keychain-sharing)も参照してください。

別のワークツリーでビルドし、同じ署名変数を使って QA コピーを用意します。

```bash
export YARDLET_SIGNING_IDENTITY="Developer ID Application: <name> (<team>)"
export YARDLET_PROVISIONING_PROFILE="$HOME/Library/Developer/Yardlet/Yardlet_Browser_Host_Developer_ID.provisionprofile"
export YARDLET_PATCH_CEF_WEBAUTHN_GROUP=1
nice -n 10 ./scripts/build-app.sh debug
nice -n 10 ./scripts/browser-host-qa/prepare-qa.sh .build/Yardlet.app \
  .build/browser-host-qa/YardletPasskeyQA.app com.zzunkie.yardletqa.passkey
./scripts/browser-host-qa/qa-launch.sh .build/browser-host-qa/YardletPasskeyQA.app \
  "$PWD/.build/browser-host-qa/qa-home" "$PWD/.build/browser-host-qa/app.log" -- \
  --ui-fixture=conversation --ui-fixture-surface=browser --ui-fixture-browser-ignore-occlusion
```

プロファイルを指定すると、`prepare-qa.sh` はプロファイルを有効に保つためブラウザホストの元の App ID を維持し、外側のアプリと他のヘルパーのみ QA 用識別子を使います。独立した QA ホームと会話フィクスチャを指定して `qa-launch.sh` から起動してください。Cookie 用キーチェーンはモックのままですが、Touch ID の QA は実際のキーチェーンアクセスグループを使うため本人の認証が必要です。`webauthn.io` のような公開テストサイトで、プラットフォーム認証器による登録と認証の両方を確認してください。署名が有効であることや認証器が利用可能であることだけでは、登録・認証のどちらも成功したとは言えません。
なお、これによって iCloud キーチェーンのパスキーが有効になるわけではありません（docs/BROWSER_HOST.md §7）。

ランタイムのパスはセッションごとに選択でき、ローカルインデックスはどちらのハーネスも先に起動せずに復元されます。

Yardlet が所有するタスクメタデータ、下書き、既読キャッシュは `~/.yardlet` 配下に保存されます。新しいタスクは各ハーネス本来のセッションストアを使います。Codex はネイティブの `CODEX_HOME`（通常 `~/.codex`）に対して動作するため、同じプロバイダセッション ID を Yardlet からでも元の Codex クライアントからでも再開できます。アカウントセンターも同じホームを使い、Yardlet が認証情報、設定、セッション履歴を別のホームへコピーすることはありません。

過去に作成した分離型 Codex タスクは保存済みのスコープを維持し、引き続き `~/.yardlet/harnesses/codex/home` 配下で再開・フォークします。別のセッションへ移動されたり暗黙に紐付け直されたりすることはありません。ネイティブ履歴のインポートでは元の ID が維持され、Yardlet のサイドバーインデックスとローカル UI 状態はプロバイダのストレージとは分離されたまま保たれます。各タスクが何を保存し Yardlet が何を読むかは、[ネイティブセッションストレージ](../NATIVE_SESSION_STORAGE.md)を参照してください。

追加のプロバイダアカウントは **設定 > ハーネスアカウント** で登録できます。新しいタスクでは利用可能なクォータに応じてアカウントを選べ、保存済みタスクは選択した CLI 環境を保持します。対応する境界については[プロバイダ接続](../PROVIDER_CONNECTIONS.md)を参照してください。

Claude は選択した公式 CLI 本来の認証を使います。`claude auth status` が `loggedIn: false` を返す場合は `claude auth login` を実行してください。クライアントが Claude Desktop の認証情報やプロバイダトークンを取り込むことはありません。明示的な Claude ランタイムが保存されていない場合は、古い `PATH` 上のバイナリより Claude Desktop に同梱された最新の実行可能 CLI を優先します。実際に使われるパスは新規セッションシートで確認・選択できます。
