# AI Usage Gauge

Unofficial always-on-top usage gauge for Codex and Claude Code on Windows.

Languages: [English](#english) | [日本語](#日本語)

---

## English

### What It Does

AI Usage Gauge is a small overlay that stays on your desktop and shows:

- Codex: remaining 5-hour and 7-day usage (only the 7-day window when the plan returns only that), plus the plan name (Plus, Business, ...)
- Claude Code: remaining 5-hour and 7-day usage

Values are remaining percent of each usage window (`100 - used percent`), not token counts.

### What's New in v2

- The Codex pet-following mode is gone. The gauge is a standalone desktop overlay, and its dragged position is saved for the next start.
- The Codex plan name is shown next to "Codex rate", so you can tell which account's limits you are looking at when you switch between accounts.
- Claude usage is read from the same endpoint Claude Code's `/usage` uses. The gauge no longer sends a model request, so checking does not use Claude quota.
- The gauge never refreshes or rewrites Claude Code's credentials. Claude Code refreshes its own tokens. When the login has expired, double-click the Claude section to open `claude auth login` (browser sign-in).
- Scripts to register and remove a logon auto-start task.
- The `-Placement` option was removed. When upgrading from v0.1.0, replace every file; an old `Start-AIUsageGauge-hidden.vbs` still passes `-Placement` and v2 then fails to start without a visible error.

### Requirements

- Windows
- PowerShell 7 for Windows (`pwsh`)
- For the Codex gauge: Codex (Desktop or CLI) signed in with a ChatGPT account
- For the Claude gauge: Claude Code signed in with a Claude account (Pro, Max, ...). API-key-only setups cannot show the Claude gauge.

### How To Run

Download the whole repository or release ZIP and keep every file in one folder.

First run, with a terminal so missing prerequisites are visible:

```powershell
.\Start-AIUsageGauge.cmd
```

Without a terminal window:

```powershell
.\Start-AIUsageGauge-hidden.vbs
```

Refresh interval in seconds (default 300):

```powershell
pwsh -STA -ExecutionPolicy Bypass -File .\Start-AIUsageGauge.ps1 -RefreshSeconds 300
```

Start at logon (registers the task `AIUsageGaugeAutoStart`, 30 seconds after logon):

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File .\Install-AIUsageGaugeStartup.ps1
```

Remove it:

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File .\Uninstall-AIUsageGaugeStartup.ps1
```

### Controls

- Drag: move the gauge. The position is saved to `%LOCALAPPDATA%\AIUsageGauge\position.json`.
- Right-click: close the gauge.
- Double-click the Claude section: only while it shows `login: double-click` or `expired: open Claude Code`, opens PowerShell running `claude auth login`. The gauge picks up the new login within seconds.

To reset the position, close the gauge and delete `position.json`. If the saved position is off-screen (for example after a monitor change), the gauge starts at the bottom-right of the primary work area.

### Claude Status Line

| Text | Meaning | What to do |
|---|---|---|
| `reset ...` | OK | Nothing |
| `expired: open Claude Code` | The access token expired | Start Claude Code; it refreshes the token and the gauge updates |
| `login: double-click` | Signed out | Double-click and sign in in the browser |
| `unavailable` | Could not read usage | Hover for the reason |

### How It Works

- Codex: reads the access token and `account_id` from `%USERPROFILE%\.codex\auth.json` and calls `https://chatgpt.com/backend-api/wham/usage` for that account. The windows in `rate_limit` are shown by duration (`limit_window_seconds`). The plan label comes from `plan_type` in the same response and follows Codex's own status names (`plus` → Plus, `team` → Business, `self_serve_business_usage_based` → Business, `business` → Enterprise, ...). Unknown values are shown as returned.
- Claude: reads `claudeAiOauth` from Claude Code's `.credentials.json` (in `%USERPROFILE%\.claude`, or `CLAUDE_CONFIG_DIR` if set) and calls `https://api.anthropic.com/api/oauth/usage`. `five_hour.utilization` and `seven_day.utilization` (0–100) are the used percent.
- Usage is refreshed every five minutes, and within seconds after `auth.json` or `.credentials.json` is rewritten.

Neither endpoint is a published API. A Codex, Claude Code, or API update may break the gauge without notice.

### Security

- The gauge only reads the credential files. It never writes them, prints tokens, or sends them anywhere except OpenAI and Anthropic.
- The only file the gauge writes is its own `position.json`.
- Never share your `.codex` or `.claude` folders, `auth.json`, or `.credentials.json`.

### License

MIT License. You are free to modify and adapt it, and to publish or redistribute modified versions (keep the copyright notice in LICENSE when redistributing).

### Disclaimer

This is an unofficial helper. It is not affiliated with, endorsed by, or supported by OpenAI or Anthropic.

---

## 日本語

使い方は [README](../README.md) を参照してください。ここでは取得の仕組みを補足します。

### Codex

- `%USERPROFILE%\.codex\auth.json` のアクセストークンと `account_id` を使い、そのアカウントの使用量を `https://chatgpt.com/backend-api/wham/usage` から取得します。応答の `account_id` が `auth.json` と違う場合はエラーにします。
- `rate_limit` 内の枠を `limit_window_seconds` の短い順に表示します。返らない枠は表示しません。
- プラン名は同じ応答の `plan_type` から作り、Codex 本体のステータス表示名に合わせています。

| `plan_type` | 表示 |
|---|---|
| `plus` | Plus |
| `team`, `self_serve_business_usage_based` | Business |
| `self_serve_business_prolite` | Business+ |
| `pro` / `prolite` / `promax` | Pro 200 / Pro 100 / Pro 500 |
| `business`, `enterprise` | Enterprise |
| `free` / `go` / `edu` | Free / Go / Edu |
| それ以外 | 返ってきた値をそのまま表示 |

### Claude

- Claude Code の `.credentials.json`（`%USERPROFILE%\.claude`、`CLAUDE_CONFIG_DIR` を設定していればそのフォルダ）の `claudeAiOauth` を読み、`https://api.anthropic.com/api/oauth/usage` を呼びます。Claude Code の `/usage` と同じ値です。
- `five_hour.utilization` / `seven_day.utilization`（0〜100）が使用済み%です。
- アクセストークンの期限（`expiresAt`）が切れていても、リフレッシュトークン（`refreshTokenExpiresAt`）が有効なら `expired: open Claude Code`、無効なら `login: double-click` と表示します。サーバーが 401 を返した場合も `login: double-click` です。
- ゲージはトークンを更新・書き戻ししません。

### 更新タイミング

- 標準で5分ごとに取得します（`-RefreshSeconds`、最小15秒）。
- `auth.json` / `.credentials.json` の更新を2秒ごとに確認し、書き込みが落ち着いてから取り直します。

### ライセンス

MIT License です。改変・改造は自由です。改造版の公開・再配布もできます（再配布する場合は LICENSE の著作権表示を残してください）。

### 免責

非公式ツールです。どちらのエンドポイントも公開 API ではないため、予告なく動かなくなる可能性があります。
