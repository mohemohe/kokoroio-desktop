# Kokoro Desktop

[kokoro.io](https://kokoro.io) 用のデスクトップクライアントです。macOS は SwiftUI、Windows は [swift-winrt](https://github.com/thebrowsercompany/swift-winrt) で生成した WinUI 3 バインディングを使用します。左にチャンネル一覧、右にチャットタイムラインと入力欄を置いた 2 ペイン構成です。

Windows 版のビルド・起動・対応機能は [docs/windows.md](docs/windows.md) を参照してください。`pwsh` で `./scripts/build-windows.ps1 -Test -Run` を実行するとビルドして起動します。以下は macOS 版の説明です。

## 必要環境

- macOS 15 以降
- Xcode 16 以降（Swift 6 ツールチェーン。ソースは Swift 5 言語モード）
- 接続先の kokoro.io アカウントとアクセストークン

Markdownの描画に[Textual](https://github.com/gonzalezreal/textual)を使用します。初回ビルド時はSwift Package Managerが依存ライブラリをダウンロードします。API モデル・HTTP 通信・Action Cable 接続をローカル Swift Package の `KokoroCore` に分離しています。

## ビルド・起動

リポジトリのルートで実行します。

```sh
./scripts/build-app.sh --run
```

生成先は `.build/xcode/Build/Products/Debug/KokoroDesktop.app` です。開発用の ad-hoc 署名でローカル起動できます。

Xcode からは `KokoroDesktop.xcodeproj` を開き、プロジェクト側の **KokoroDesktop** scheme と **My Mac** を選択して Run してください。コマンドを直接実行する場合は次のとおりです。

```sh
xcodebuild \
  -project KokoroDesktop.xcodeproj \
  -scheme KokoroDesktop \
  -configuration Debug \
  -destination 'platform=macOS' \
  -derivedDataPath .build/xcode \
  build
open .build/xcode/Build/Products/Debug/KokoroDesktop.app
```

Release ビルドは `CONFIGURATION=Release ./scripts/build-app.sh` で作成できます。生成先は `build/Release/KokoroDesktop.app` です。スクリプトは依存パッケージとアプリのビルド成果物の出力先をそろえます。`xcodebuild -configuration Release` を直接実行する場合は、リポジトリのルートで `CONFIGURATION_BUILD_DIR="$PWD/build/Release"` を追加してください。GitHub Actions での Developer ID 署名・公証・配布手順は [リリース手順](docs/releasing.md) を参照してください。

システム通知には正規のアプリバンドルが必要なため、起動には上記の `.app` を使用します。

## GitHub Actions

- **Build and Test**: ブランチへの push、PR、手動実行でテストと Universal（Apple Silicon / Intel）ビルドを実行し、開発用の ZIP・DMG を artifact に保存します。署名用 Secrets は不要です。
- **Windows Build and Test**: ブランチへの push、PR、手動実行で Swift 6.4 / MSVC x64 によるテストと Release ビルドを行い、ランタイム同梱の Windows ZIP、更新用インストーラー、チェックサムを artifact に保存します。
- **Release**: `v1.2.3` などのタグを push すると、同じコミットから macOS / Windows をビルドし、macOS の署名・公証済み ZIP・DMG、Windows x64 ZIP とインストーラー、共通のチェックサムを GitHub Release の下書きに添付します。既存タグを指定した手動実行にも対応します。
- **Update Appcast**: 通常版 Release の公開後に更新ファイルを Ed25519 署名し、`gh-pages` の macOS / Windows 用 appcast を更新して GitHub Pages へ公開します。draft とプレリリースは更新通知に含めません。

macOS の配布には署名・公証用 Secrets 7 個、自動更新には両 OS 共通の `SPARKLE_ED25519_PRIVATE_KEY` を設定してください。Windows 版は Authenticode 未署名ですが、更新時には Ed25519 署名を検証します。設定内容・タグの形式・公開方法は [docs/releasing.md](docs/releasing.md) に記載しています。

## 接続

1. ブラウザで接続先の `/access_tokens`（例: `https://kokoro.io/access_tokens`）を開き、ユーザーのアクセストークンを作成します。
2. アプリのサインイン画面でサーバー URL とトークンを入力します。
3. システム通知を使う場合はアプリの通知設定から許可してください。macOS 側の「システム設定 → 通知 → Kokoro Desktop」でも変更できます。

認証情報は macOS の Keychain に保存され、次回起動時に復元されます。サインアウトすると保存した認証情報を削除します。HTTPS 接続が基本です。ローカル開発用に `http://localhost`、`http://127.0.0.1`、`http://[::1]` も受け付けます。App Sandbox の送信ネットワーク権限を有効にし、ATS の例外をローカルネットワークに限定しています。

開発用ad-hoc署名で再ビルドすると、KeychainへのアクセスにmacOS側の確認が必要になる場合があります。自動復元できない場合はログイン画面で案内します。配布時には安定したDeveloper ID署名を使用してください。

## 対応機能

- チャンネル一覧、チャンネル検索、未読件数と未読絞り込み
- `/` 区切りのチャンネル名を折りたたみ可能なツリーで表示（先頭の `/` は空欄の親階層）
- チャット表示、過去のメッセージ読み込み、メッセージ投稿
- メッセージの絵文字リアクション表示、既存リアクションのクリックによる追加・再クリックによる取り消し、絵文字ピッカーからの追加（macOS / Windows）
- TextualによるMarkdown表示（見出し・リスト・引用・コードブロック・表・リンク・文字選択）
- 添付画像・解決済み画像の固定サイズサムネイル（180×140、横スクロール）と、URLのタイトル・説明・プレビュー画像
- チャンネルごとの入力中の下書き保持
- 設定の「フォントサイズ」で、サイドバー・チャットのヘッダー・名前・本文・投稿欄などの文字サイズを変更（50%、66%、75%、80%、90%、100%、110%、120%、130%、140%、150%、166%、175%、200%。初期値は100%、選択は保存され即時反映）
- Action Cable による新着・更新の反映、切断時の再接続
- 表示中のチャンネルの既読反映
- macOS のシステム通知、通知からのチャンネル移動、通知音の設定
- Sparkle によるアップデートの自動確認・ダウンロード・インストール、メニューと設定からの手動確認

通知はアプリが起動し、サーバーと接続している間に受信した新着メッセージが対象です。自分の投稿や、アクティブなアプリで末尾を読んでいるチャンネルの投稿は通知しません。チャンネルの通知設定も考慮します。アプリ終了中のプッシュ通知には対応していません。

この版はチャンネル閲覧・チャット・通知に範囲を絞っています。画像以外のファイルアップロード、メッセージ編集・削除、チャンネル管理、複数アカウントの同時利用は未対応です。

画像添付は kokoro.io の公式 API（[サーバー PR #724](https://github.com/supermomonga/kokoro-io/pull/724)）を使用します。画像選択・貼り付け・ドラッグで `POST /api/v1/image_uploads` にアップロードし、返された `signed_id` を `image_signed_ids` に指定して投稿します。投稿前のプレビューの並び替えは添付 ID の順番に反映されます。画像だけの投稿にも対応し、追加の API キー設定は不要です。アップロード中や失敗した画像が残っている間は送信できません。投稿前に削除した画像は送信対象から外れ、未添付のアップロードはサーバー側で定期削除されます。送信に失敗した場合は本文と添付を保持し、同じ本文・添付順での再送には同じ冪等キーを使用します。

Markdown内の画像は本文ではリンクとして表示し、画像プレビューは以下のメディア表示に集約します。センシティブなメディアは表示ボタンを押すまで読み込みません。

メディア表示にはAPIの`embed_contents`を使用します。APIがアップロード画像のURLやMixedContentの展開本文を返さない場合は、既存の認証済みWebSocket接続からWeb版のHotwire復帰処理（`ChatChannel#resume`）を呼び出して不足分を補完します。HTMLは実行せず、チャンネル・投稿ID・リンク先を照合し、kokoro.ioが展開した画像URLとカード情報だけを抽出します。リンク先への独自のメタデータ取得は行いません。APIが必要な情報を返す場合は補完通信を行いません。Web版の復帰処理に対応しないサーバー、削除済みの画像などは「画像を読み込めません」と表示されます。補完通信が15秒で完了しない場合、その接続では再試行を止め、次の再接続時に再試行します。URLカードの本文は改行を保持して全文表示し、Web版で著者画像に分類されたサムネイルは48×48で表示します。`message_updated`による後からの解決結果も反映します。サムネイルやカードをクリックすると元の画像・ページを開きます。

## テスト

```sh
swift test
```

`KokoroCoreTests` では API リクエスト、JSON モデル、リアルタイムイベント処理などを検証します。実サーバーへの接続や macOS の通知配信は、アプリを起動して別途確認してください。

ローカルで実際のHTTP/WebSocket通信を試すためのfixtureも付属しています（Python 3、追加依存なし）。

```sh
python3 scripts/mock-server.py
```

サーバーURL `http://127.0.0.1:8765`、公開テスト用トークン `test-token` で接続できます。公開・非公開・DMと125件の履歴を用意しています。このサーバーはメモリ上のサンプルデータだけを使用します。

`python3 scripts/mock-server.py --channel-tree` で、`OS/Linux` と `OS/Linux/Ubuntu`、`/dev/null` などの階層表示を確認するサンプルも追加できます。公開・非公開チャンネルは階層化し、DMの名前はそのまま表示します。検索・未読絞り込み中は該当チャンネルの階層を展開し、解除すると通常表示の開閉状態に戻ります。

`python3 scripts/mock-server.py --legacy-images` は、画像URLのない旧APIとHotwire差分による補完を再現します。単一画像・複数画像・センシティブ画像・API解決済み画像・過去ログの画像を用意し、画像取得を含むHTTP/WebSocket通信をローカルで確認できます。

```sh
# 別ユーザーからの新着を発生させる
curl -X POST -H 'X-Access-Token: test-token' \
  -H 'Content-Type: application/json' \
  -d '{"channel_id":"CHAN00002","content":"通知のテスト"}' \
  http://127.0.0.1:8765/test/publish
# 接続を切り、自動再接続を確認する
curl -X POST -H 'X-Access-Token: test-token' http://127.0.0.1:8765/test/disconnect
```

2026-09-22にXcode 27でDebugビルドと32件の自動テストが成功しました。macOSアプリと上記fixtureで、接続、投稿、下書き復元、履歴読み込み、既読更新、新着受信、自動再接続を確認しています。通知はmacOSの配信ログで成功を確認していますが、画面共有による表示抑制があり、バナーの目視と通知クリックの実操作は未確認です。本番kokoro.ioへのアカウント接続は未検証です。

サーバーのREST APIは既読位置を更新しても`unread_count`をリセットしないため、既読位置以降の他者の投稿を取得して表示件数を再計算します。再接続時はRESTで確認済みの末尾まで履歴を補完し、既に読み込んだ過去ログを保持します。

## 構成

```text
Sources/KokoroCore/        API、データモデル、リアルタイム通信
Sources/KokoroDesktop/     SwiftUI 画面、状態管理、Keychain、通知
Tests/KokoroCoreTests/     通信・モデル・イベントのテスト
KokoroDesktop.xcodeproj/   macOS アプリのプロジェクトと共有 scheme
Resources/                Info.plist、entitlements、独自アイコン
scripts/                  ビルド・アイコン生成
```

API は `supermomonga/kokoro-io` のサーバー実装を参照しています。アプリアイコンはこのクライアント用の独自図案です。再生成はリポジトリのルートで次を実行してください。

```sh
swift scripts/generate-icon.swift
iconutil -c icns Resources/KokoroDesktop.iconset -o Resources/KokoroDesktop.icns
```
