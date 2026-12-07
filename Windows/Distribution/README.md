# Kokoro Desktop for Windows

## 起動方法

1. Windows 10 バージョン 1809 以降または Windows 11（x64）を使用してください。
2. [Windows App Runtime 1.7 (x64)](https://aka.ms/windowsappsdk/1.7/1.7.250909003/windowsappruntimeinstall-x64.exe) をインストールしてください。
3. `KokoroDesktop-<version>-windows-x64-setup.exe` を実行するか、ZIP の内容をすべて同じフォルダーへ展開し、`KokoroDesktop.exe` を起動してください。

Swift・Visual Studio のインストールは不要です。Swift ランタイム、Visual C++ ランタイム、
WinRT バインディング、リソースを同梱しているため、EXE だけを移動せずフォルダーごと保存してください。
この Windows 版は未署名です。Windows の SmartScreen などが発行元を確認できない旨を表示する場合があります。

ログイン画面にサーバー URL とアクセストークンを入力してください。
トークンは接続先の `/access_tokens`（例: <https://kokoro.io/access_tokens>）から発行できます。
接続情報は Windows 資格情報マネージャーに保存されます。

## 更新・バージョン確認

WinSparkle が起動中にアップデートを自動確認して通知します。設定の「アップデート」から
手動確認と自動確認の切り替えができます。更新を選ぶと、署名を検証したインストーラーが
現在のフォルダーへ新しいバージョンをインストールし、アプリを再起動します。
未送信の下書き・添付や送信処理がある間は更新のために終了しません。送信または破棄してから更新してください。
インストーラーはユーザー単位で動作します。Windows App Runtime 1.7 は別途必要です。
ZIP から起動した場合も現在のフォルダーへ更新し、アンインストール情報を登録します。
バージョンとビルド番号は `version.json`、依存ライブラリのライセンスは `licenses` にあります。
リリースページの `SHA256SUMS.txt` と、PowerShell の `Get-FileHash -Algorithm SHA256 <配布ファイルのパス>` で
表示されるハッシュを比較してダウンロードを検証できます。

操作方法・ソースコード: <https://github.com/mohemohe/kokoroio-desktop>
