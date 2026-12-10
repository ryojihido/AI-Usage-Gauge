# AI Usage Gauge

<img width="142" alt="AI Usage Gauge" src="docs/images/gauge.png" />

Codex / Claude Code の使用枠の残りをデスクトップに常駐表示する、Windows 用の小さなゲージです。

- Codex: 5時間枠・7日枠の残り%（週間枠だけが返るプランでは7日枠のみ）と、プラン名（Plus / Business など）
- Claude Code: 5時間枠・7日枠の残り%
- 常に手前に表示され、ドラッグした位置は次回起動時も保たれます。

English: [docs/README-detailed.md](docs/README-detailed.md#english)

## v2 の主な変更点

- **ペット追従を廃止**し、単体でデスクトップに常駐するゲージになりました。ドラッグした位置は保存され、次回もその位置で起動します。
- **Codex のプラン名を表示**します。「Codex rate」の右に Plus / Business などが出るので、アカウントを切り替えて使っている場合も、どちらの枠か分かります。
- **Claude の使用量の取得方法を変更**しました。Claude Code の `/usage` と同じ使用量エンドポイントを読むため、確認のたびに Claude の使用量を消費しなくなりました。
- **Claude のログイン情報を書き換えなくなりました。** トークンの更新は Claude Code に任せます。ログインが切れた時は、ゲージをダブルクリックするとブラウザ認証（`claude auth login`）を開けます。
- **ログオン時の自動起動**を登録・解除するスクリプトを追加しました。

## 動作環境

- Windows
- PowerShell 7 for Windows（`pwsh` コマンドで起動できること）
- Codex ゲージを使う場合: Codex（Desktop または CLI）に ChatGPT アカウントでログイン済み
- Claude ゲージを使う場合: Claude Code に Claude アカウント（Pro / Max など）でログイン済み
  - API キーだけで Claude Code を使っている環境では、Claude ゲージは表示できません。
- インターネット接続

## 起動方法

1. このリポジトリ一式、または release ZIP をダウンロードし、すべてのファイルを同じフォルダに置きます。
2. 初回は `Start-AIUsageGauge.cmd` を実行します。PowerShell 7 が無いなどの問題があれば、画面に表示されます。

```powershell
.\Start-AIUsageGauge.cmd
```

動作を確認できたら、次回からはターミナルを出さずに起動できます。

```powershell
.\Start-AIUsageGauge-hidden.vbs
```

更新間隔（秒、標準は300）を指定する場合:

```powershell
pwsh -STA -ExecutionPolicy Bypass -File .\Start-AIUsageGauge.ps1 -RefreshSeconds 300
```

`.cmd` や `.vbs` だけを別の場所に移しても動きません。`Start-AIUsageGauge.ps1` と同じフォルダに置いてください。

## ログオン時に自動起動する

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File .\Install-AIUsageGaugeStartup.ps1
```

`AIUsageGaugeAutoStart` という名前のタスクを登録し、ログオンの30秒後にゲージを起動します。

解除する場合:

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File .\Uninstall-AIUsageGaugeStartup.ps1
```

フォルダを移動した場合は、もう一度登録し直してください。

## 操作

- ドラッグ: 位置を移動（次回起動時もその位置）
- 右クリック: ゲージを閉じる
- Claude 欄をダブルクリック: Claude のログインが切れている時だけ、PowerShell で `claude auth login` を開きます。ブラウザで認証すると、数秒でゲージに反映されます。

位置をリセットしたい場合は、ゲージを閉じてから `%LOCALAPPDATA%\AIUsageGauge\position.json` を削除してください。モニター構成が変わって保存位置が画面外になった場合は、自動で画面右下に表示します。

## 表示の見方

- 数値は使用枠の**残り%**です（`100 - 使用済み%`）。残りトークン数ではありません。
- `reset` の後ろは、各枠がリセットされるまでの時間です。
- 使用量は標準で5分ごとに更新します。Codex の `auth.json` や Claude Code の `.credentials.json` が書き換わった時（アカウント切り替えや再ログイン）は、数秒で取り直します。
- Codex の枠を使い切ると、見出しが `Codex rate - capped` になり、枠が赤くなります。

Claude 欄の下の表示:

| 表示 | 意味 | 対処 |
|---|---|---|
| `reset ...` | 正常 | なし |
| `expired: open Claude Code` | アクセストークンの期限切れ | Claude Code を起動すると自動で更新され、ゲージにも反映されます |
| `login: double-click` | ログインが切れている | ダブルクリックしてブラウザで認証します |
| `unavailable` | 取得できない | マウスを乗せると理由が出ます |

## 仕組み

- Codex: ローカルの Codex ログイン情報（`%USERPROFILE%\.codex\auth.json`）を使い、ChatGPT の使用量エンドポイントを読みます。プラン名は応答の `plan_type` から作ります（`plus` → Plus、`team` → Business など。Codex 本体の表示名に合わせています）。
- Claude: Claude Code のログイン情報（`%USERPROFILE%\.claude\.credentials.json`、`CLAUDE_CONFIG_DIR` を設定している場合はそのフォルダ）を読み、Claude Code の `/usage` と同じ使用量エンドポイントを呼びます。モデルは呼び出しません。

どちらも公式に公開された API ではないため、Codex / Claude Code / API 側の変更で、予告なく動かなくなる可能性があります。

## セキュリティ

- ゲージはログイン情報を**読むだけ**で、書き換えません。トークンを画面に表示したり、OpenAI / Anthropic 以外に送ったりすることもありません。
- ゲージが自分で保存するのは、表示位置（`%LOCALAPPDATA%\AIUsageGauge\position.json`）だけです。
- 自分の `.codex` / `.claude` フォルダや `auth.json`、`.credentials.json` は、誰とも共有しないでください。

## v0.1.0（旧版）からの更新

1. ゲージを右クリックで閉じます。
2. フォルダ内のファイルを**すべて** v2 のものに置き換えます。`Start-AIUsageGauge.ps1` だけを置き換えて古い `Start-AIUsageGauge-hidden.vbs` を残すと、廃止したオプションを渡してしまい、何も表示されずに起動に失敗します。
3. `Start-AIUsageGauge-hidden.vbs` を実行します。

旧版の `-Placement` オプションは廃止しました。自分で指定している場合は外してください。

## 免責

これは非公式の補助ツールです。OpenAI、Anthropic、Codex、Claude Code の公式ツールではなく、これらによる保証やサポートもありません。

## ライセンス

MIT License です。**改変・改造は自由です。** 自分の環境に合わせた修正や、改造版の公開・再配布もできます（再配布する場合は LICENSE の著作権表示を残してください）。

詳細は [LICENSE](./LICENSE) を確認してください。
