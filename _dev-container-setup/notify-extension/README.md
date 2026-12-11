# dcs 通知（Claude Code の承認待ち・完了）

dev-container-setup で作った開発環境（Dev Container）の窓でだけ働く、Windows の VS Code の拡張です。コンテナの中の Claude Code の会話が、承認待ち・回答待ち・完了・エラーになったら知らせます。

- その窓を見ていないときは Windows のトースト、見ているときは右下の通知とステータスバーで知らせます。トーストやステータスバーから、その会話のターミナルへ移れます。
- 入れ方・使い方・制限は、ツールの README の 6.8 にあります。入れるときは、ツールのフォルダ（`setup-wizard.cmd` と同じ場所）の `install-notify.cmd` をダブルクリックします。
