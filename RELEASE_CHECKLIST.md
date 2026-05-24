# GitHub公開チェックリスト

GitHubで新規公開するとき、または公開済みリポジトリを更新するときに確認すること。

## 配布物

`Start-AIUsageGauge-hidden.vbs` だけを配布しない。

ランチャーファイルは、同じフォルダにある本体のPowerShellスクリプトを呼び出すだけ。
少なくとも次のファイルを同じフォルダに入れて配布する。

```text
README.md
LICENSE
Start-AIUsageGauge.ps1
Start-AIUsageGauge.cmd
Start-AIUsageGauge-hidden.vbs
```

任意だが、同梱推奨:

```text
.gitignore
RELEASE_CHECKLIST.md
docs/README-detailed.md
```

公開しないもの:

```text
private/
.codex/
.claude/
auth.json
.credentials.json
.env
.env.*
*.log
*.sqlite
Cache/
Local Storage/
Session Storage/
Cookies
Cookies-journal
screenshots/
個人情報が写ったスクリーンショット
```

## 動作条件

- Windows。
- PowerShell 7 for Windows が入り、`pwsh` コマンドで起動できること。
- Codexゲージを使う場合、Codex Desktopがインストール済みでログイン済みであること。
- ペット追従を使う場合、Codexのpet/avatar overlayが有効であること。
- Claudeゲージを使う場合、Claude Codeがインストール済みでOAuthログイン済みであること。
- スクリプトが使う現在のCodex/Anthropicエンドポイントへネットワーク接続できること。

## 既知の制約

- これは非公式の補助ツール。
- Codex使用量は、内部的なChatGPT/Codexエンドポイントに依存している。
- ペット追従は、Codex Desktopが `.codex-global-state.json` に `electron-avatar-overlay-bounds` を書き込むことに依存している。
- Claude使用量は、最小のMessages APIリクエストに返ってくるAnthropicのrate-limitヘッダーから推定している。
- Claude側の確認は、小さなClaude使用量としてカウントされる可能性がある。
- Claude Code、Codex Desktop、またはAPI側の変更で、予告なくゲージが動かなくなる可能性がある。

## 初回起動の推奨手順

公開先の利用者には、次の順番をすすめる。

1. リポジトリ一式、またはrelease ZIP全体をダウンロードする。
2. すべてのファイルを1つのフォルダに展開する。
3. まず `Start-AIUsageGauge.cmd` を実行し、不足している前提条件があれば見えるようにする。
4. 動作確認できたら、ターミナルを出さずに起動する用途で `Start-AIUsageGauge-hidden.vbs` を使う。

## 公開前チェック

プロジェクトフォルダで次を実行する。

```powershell
pwsh -NoProfile -Command "$tokens=$null; $errors=$null; [System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path -LiteralPath .\Start-AIUsageGauge.ps1).Path, [ref]$tokens, [ref]$errors) | Out-Null; if ($errors.Count) { $errors | ForEach-Object Message; exit 1 } else { 'PowerShell parse OK' }"
rg -n "sk-ant-[A-Za-z0-9_-]+|Bearer [A-Za-z0-9_-]{20,}|access[_-]?token[\"']?\s*[:=]\s*[\"'][A-Za-z0-9_.-]{20,}|refresh[_-]?token[\"']?\s*[:=]\s*[\"'][A-Za-z0-9_.-]{20,}" .
```

1つ目はPowerShellスクリプトの構文チェック。
2つ目は、公開ファイルにAPIキーやトークンらしき文字列が混ざっていないかの簡易チェック。

このフォルダをGitリポジトリ化している場合は、あわせて次も実行する。

```powershell
git status --short
git diff --check
```

`private/`、`.codex/`、`.claude/`、ログ、キャッシュ、スクリーンショット、認証ファイルが差分に入っていないことを確認してから公開する。
