param(
    [int]$RefreshSeconds = 300
)

$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase

$gaugeMutexName = 'Local\AIUsageGauge'
$createdNew = $false
$script:GaugeMutex = [System.Threading.Mutex]::new($true, $gaugeMutexName, [ref]$createdNew)
if (!$createdNew) {
    $script:GaugeMutex.Dispose()
    throw 'AI Usage Gauge is already running.'
}

$GaugeVersion = '2.0.0'
$UserAgent = "AIUsageGauge/$GaugeVersion"
$CodexHome = Join-Path $env:USERPROFILE '.codex'
$AuthPath = Join-Path $CodexHome 'auth.json'
# ドラッグした位置を次回起動時に復元するための保存先
$PositionPath = Join-Path $env:LOCALAPPDATA 'AIUsageGauge\position.json'
$DefaultScreenMargin = 24
$UsageUri = 'https://chatgpt.com/backend-api/wham/usage'
$ClaudeConfigDir = if ([string]::IsNullOrWhiteSpace($env:CLAUDE_CONFIG_DIR)) {
    Join-Path $env:USERPROFILE '.claude'
} else {
    $env:CLAUDE_CONFIG_DIR
}
$ClaudeCredsPath = Join-Path $ClaudeConfigDir '.credentials.json'
# Claude Code の /usage と同じ OAuth 使用量エンドポイント。モデル呼び出しをしないので使用量を消費しない。
$ClaudeUsageUri = 'https://api.anthropic.com/api/oauth/usage'
$ClaudeOAuthBeta = 'oauth-2025-04-20'
$ClaudeLoginRequiredMessage = 'claude_login_required'
$ClaudeTokenExpiredMessage = 'claude_token_expired'
$AuthWatchIntervalSeconds = 2
$script:ClaudeNeedsLogin = $false
$script:AuthFileStamps = @{}

function Clamp-Percent([int]$Value) {
    if ($Value -lt 0) { return 0 }
    if ($Value -gt 100) { return 100 }
    return $Value
}

function Format-Duration([int]$Seconds) {
    if ($Seconds -lt 0) { $Seconds = 0 }
    $span = [TimeSpan]::FromSeconds($Seconds)
    if ($span.TotalDays -ge 1) {
        return ('{0}d {1}h' -f [int][Math]::Floor($span.TotalDays), $span.Hours)
    }
    if ($span.TotalHours -ge 1) {
        return ('{0}h {1}m' -f [int][Math]::Floor($span.TotalHours), $span.Minutes)
    }
    return ('{0}m' -f [Math]::Max(1, [int][Math]::Ceiling($span.TotalMinutes)))
}

function Get-FillBrush([int]$RemainingPercent, [string]$Kind) {
    if ($Kind -eq 'week' -or $Kind -eq '7d') {
        if ($RemainingPercent -le 15) { return '#f97316' }
        if ($RemainingPercent -le 35) { return '#fb923c' }
        return '#f59e0b'
    }
    if ($RemainingPercent -le 15) { return '#ef4444' }
    if ($RemainingPercent -le 35) { return '#f59e0b' }
    return '#84cc16'
}

function ConvertTo-CodexUsage($Usage) {
    if ($null -eq $Usage.rate_limit) {
        throw 'Codex rate_limit object was not found'
    }

    $windows = @(@($Usage.rate_limit.primary_window, $Usage.rate_limit.secondary_window) |
        Where-Object { $null -ne $_ } | Sort-Object limit_window_seconds)
    if ($windows.Count -eq 0) { throw 'Codex usage windows were not returned' }
    if ($null -eq $Usage.rate_limit.limit_reached -or [string]::IsNullOrWhiteSpace($Usage.plan_type)) {
        throw 'Codex plan or limit status was not returned'
    }
    $seen = @{}
    $rows = @(foreach ($entry in $windows) {
        foreach ($field in @('limit_window_seconds', 'used_percent', 'reset_after_seconds')) {
            $value = $entry.$field
            if ($null -eq $value -or $value -is [string] -or $value -is [bool] -or
                ![double]::IsFinite([double]$value)) { throw "Invalid Codex $field" }
        }
        $seconds = [double]$entry.limit_window_seconds
        if ($seconds -le 0 -or $seconds % 1 -ne 0 -or $seen.ContainsKey($seconds)) {
            throw 'Invalid or duplicate Codex window duration'
        }
        $seen[$seconds] = $true
        if ($entry.used_percent -lt 0 -or $entry.used_percent -gt 100 -or $entry.reset_after_seconds -lt 0) {
            throw 'Codex usage values are out of range'
        }
        $label = if ($seconds % 86400 -eq 0) { '{0}d' -f ($seconds / 86400) }
            elseif ($seconds % 3600 -eq 0) { '{0}h' -f ($seconds / 3600) }
            else { '{0}s' -f $seconds }
        [pscustomobject]@{
            Label = $label
            Remaining = [int][Math]::Round(100 - [double]$entry.used_percent)
            Reset = [int]$entry.reset_after_seconds
            Kind = if ($seconds -ge 604800) { '7d' } else { 'primary' }
        }
    })
    [pscustomobject]@{
        Windows = $rows
        LimitReached = [bool]$Usage.rate_limit.limit_reached
        PlanType = [string]$Usage.plan_type
    }
}

# Codex 本体 (codex-rs/tui/src/subscription.rs) のステータス表示名に合わせる。
# ChatGPT Business ワークスペースは plan_type = "team" で返る。
$CodexPlanLabels = @{
    'free' = 'Free'
    'go' = 'Go'
    'plus' = 'Plus'
    'pro' = 'Pro 200'
    'prolite' = 'Pro 100'
    'promax' = 'Pro 500'
    'team' = 'Business'
    'self_serve_business_usage_based' = 'Business'
    'self_serve_business_prolite' = 'Business+'
    'business' = 'Enterprise'
    'enterprise' = 'Enterprise'
    'edu' = 'Edu'
}

function Get-CodexPlanLabel([string]$PlanType) {
    if ($CodexPlanLabels.ContainsKey($PlanType)) { return $CodexPlanLabels[$PlanType] }
    # 未知のプランは推測せず、API が返した値をそのまま表示する
    return $PlanType
}

function Get-CodexUsage {
    if (!(Test-Path -LiteralPath $AuthPath)) {
        throw "Codex auth file was not found: $AuthPath"
    }

    $auth = Get-Content -LiteralPath $AuthPath -Raw | ConvertFrom-Json
    $token = $auth.tokens.access_token
    if ([string]::IsNullOrWhiteSpace($token)) {
        throw "Codex access token was not found in auth.json"
    }
    $accountId = $auth.tokens.account_id
    if ([string]::IsNullOrWhiteSpace($accountId)) {
        throw "Codex account_id was not found in auth.json"
    }

    # Codex がいま使っているワークスペース (Plus / Business) の使用量を明示的に要求する
    $headers = @{
        Authorization = "Bearer $token"
        Accept = 'application/json'
        'User-Agent' = $UserAgent
        'ChatGPT-Account-Id' = $accountId
    }
    $usage = Invoke-RestMethod -Method Get -Uri $UsageUri -Headers $headers -TimeoutSec 20
    if ($usage.account_id -ne $accountId) {
        throw 'Codex usage was returned for a different account than auth.json'
    }
    ConvertTo-CodexUsage $usage
}

function ConvertTo-ResetDateTimeOffset($Value, [string]$Field) {
    if ($Value -is [DateTimeOffset]) { return $Value }
    if ($Value -is [DateTime]) {
        if ($Value.Kind -eq [DateTimeKind]::Unspecified) {
            throw "Claude $Field has no time zone"
        }
        return [DateTimeOffset]$Value
    }
    if ($Value -is [string] -and ![string]::IsNullOrWhiteSpace($Value)) {
        return [DateTimeOffset]::Parse($Value, [Globalization.CultureInfo]::InvariantCulture)
    }
    throw "Claude $Field was not returned"
}

function ConvertTo-ClaudeWindow($Window, [string]$Name, [DateTimeOffset]$Now) {
    if ($null -eq $Window) { throw "Claude $Name window was not returned" }
    $util = $Window.utilization
    if ($null -eq $util -or $util -is [string] -or $util -is [bool] -or ![double]::IsFinite([double]$util)) {
        throw "Invalid Claude $Name utilization"
    }
    if ($util -lt 0 -or $util -gt 100) { throw "Claude $Name utilization is out of range" }
    $resetAt = ConvertTo-ResetDateTimeOffset $Window.resets_at "$Name resets_at"
    [pscustomobject]@{
        # utilization は 0-100 の使用済み%
        Remaining = [int][Math]::Round(100 - [double]$util)
        Reset = [int][Math]::Max(0, [Math]::Ceiling(($resetAt - $Now).TotalSeconds))
    }
}

function ConvertTo-ClaudeUsage($Usage, [DateTimeOffset]$Now) {
    $fiveHour = ConvertTo-ClaudeWindow $Usage.five_hour 'five_hour' $Now
    $sevenDay = ConvertTo-ClaudeWindow $Usage.seven_day 'seven_day' $Now
    [pscustomobject]@{
        FiveHourRemaining = $fiveHour.Remaining
        SevenDayRemaining = $sevenDay.Remaining
        FiveHourReset = $fiveHour.Reset
        SevenDayReset = $sevenDay.Reset
    }
}

# 認証情報ファイルは読み取り専用で扱う。トークンの更新は Claude Code 自身に任せ、
# ゲージ側で refresh して書き戻すことはしない (Claude Code のログインを壊さないため)。
function Get-ClaudeUsage {
    if (!(Test-Path -LiteralPath $ClaudeCredsPath)) {
        throw $ClaudeLoginRequiredMessage
    }

    $creds = Get-Content -LiteralPath $ClaudeCredsPath -Raw | ConvertFrom-Json
    $oauth = $creds.claudeAiOauth
    if ($null -eq $oauth -or [string]::IsNullOrWhiteSpace($oauth.accessToken) -or $null -eq $oauth.expiresAt) {
        throw $ClaudeLoginRequiredMessage
    }
    $now = [DateTimeOffset]::UtcNow
    if ($now -ge [DateTimeOffset]::FromUnixTimeMilliseconds([long]$oauth.expiresAt)) {
        # アクセストークンだけが切れていてリフレッシュトークンが有効なら、Claude Code の起動で自動更新される
        if ($null -ne $oauth.refreshTokenExpiresAt -and
            $now -lt [DateTimeOffset]::FromUnixTimeMilliseconds([long]$oauth.refreshTokenExpiresAt)) {
            throw $ClaudeTokenExpiredMessage
        }
        throw $ClaudeLoginRequiredMessage
    }

    $headers = @{
        Authorization = "Bearer $($oauth.accessToken)"
        Accept = 'application/json'
        'anthropic-beta' = $ClaudeOAuthBeta
        'User-Agent' = $UserAgent
    }
    try {
        $usage = Invoke-RestMethod -Method Get -Uri $ClaudeUsageUri -Headers $headers -TimeoutSec 20
    } catch {
        $status = $_.Exception.Response.StatusCode
        if ($null -ne $status -and [int]$status -eq 401) { throw $ClaudeLoginRequiredMessage }
        throw
    }
    ConvertTo-ClaudeUsage $usage ([DateTimeOffset]::UtcNow)
}

function Start-ClaudeLogin {
    $pwsh = Get-Command 'pwsh' -CommandType Application -ErrorAction Stop | Select-Object -First 1
    # 普段の PowerShell と同じ状態 (プロファイル込み) で `claude auth login` を実行し、ブラウザ認証を開く
    Start-Process -FilePath $pwsh.Source -ArgumentList @('-NoLogo', '-NoExit', '-Command', 'claude auth login')
}

function Get-DefaultGaugePosition($WindowWidth, $WindowHeight) {
    $area = [System.Windows.SystemParameters]::WorkArea
    [pscustomobject]@{
        Left = $area.Right - $WindowWidth - $DefaultScreenMargin
        Top = $area.Bottom - $WindowHeight - $DefaultScreenMargin
    }
}

function Test-PositionOnScreen($Left, $Top, $WindowWidth, $WindowHeight) {
    # 仮想スクリーン (全モニターを含む範囲) に窓全体が収まっているか
    $vLeft = [System.Windows.SystemParameters]::VirtualScreenLeft
    $vTop = [System.Windows.SystemParameters]::VirtualScreenTop
    $vRight = $vLeft + [System.Windows.SystemParameters]::VirtualScreenWidth
    $vBottom = $vTop + [System.Windows.SystemParameters]::VirtualScreenHeight
    return ($Left -ge $vLeft -and $Top -ge $vTop -and
        ($Left + $WindowWidth) -le $vRight -and ($Top + $WindowHeight) -le $vBottom)
}

function Get-InitialGaugePosition($WindowWidth, $WindowHeight) {
    if (!(Test-Path -LiteralPath $PositionPath -PathType Leaf)) {
        return Get-DefaultGaugePosition $WindowWidth $WindowHeight
    }
    $saved = Get-Content -LiteralPath $PositionPath -Raw | ConvertFrom-Json
    foreach ($field in @('Left', 'Top')) {
        $value = $saved.$field
        if ($null -eq $value -or $value -is [string] -or $value -is [bool] -or ![double]::IsFinite([double]$value)) {
            throw "Invalid $field in gauge position file: $PositionPath (delete this file to reset the position)"
        }
    }
    # モニター構成が変わって画面外になった場合は、既定の右下に置く
    if (!(Test-PositionOnScreen ([double]$saved.Left) ([double]$saved.Top) $WindowWidth $WindowHeight)) {
        return Get-DefaultGaugePosition $WindowWidth $WindowHeight
    }
    [pscustomobject]@{ Left = [double]$saved.Left; Top = [double]$saved.Top }
}

function Save-GaugePosition($Left, $Top) {
    $dir = Split-Path -Parent $PositionPath
    if (!(Test-Path -LiteralPath $dir -PathType Container)) {
        New-Item -ItemType Directory -Path $dir | Out-Null
    }
    $tempPath = $PositionPath + '.tmp'
    [pscustomobject]@{ Left = [Math]::Round($Left); Top = [Math]::Round($Top) } |
        ConvertTo-Json | Set-Content -LiteralPath $tempPath -Encoding utf8
    Move-Item -LiteralPath $tempPath -Destination $PositionPath -Force
}

function New-Row($Label, $InitialPercent, $Kind) {
    $row = New-Object System.Windows.Controls.Grid
    $row.Margin = '0,0,0,2'
    $row.ColumnDefinitions.Add((New-Object System.Windows.Controls.ColumnDefinition -Property @{ Width = '30' }))
    $row.ColumnDefinitions.Add((New-Object System.Windows.Controls.ColumnDefinition -Property @{ Width = '*' }))
    $row.ColumnDefinitions.Add((New-Object System.Windows.Controls.ColumnDefinition -Property @{ Width = '34' }))

    $labelBlock = New-Object System.Windows.Controls.TextBlock
    $labelBlock.Text = $Label
    $labelBlock.Foreground = '#e5e7eb'
    $labelBlock.FontSize = 10
    $labelBlock.FontWeight = 'SemiBold'
    $labelBlock.VerticalAlignment = 'Center'
    [System.Windows.Controls.Grid]::SetColumn($labelBlock, 0)
    $row.Children.Add($labelBlock) | Out-Null

    $battery = New-Object System.Windows.Controls.Border
    $battery.Height = 11
    $battery.CornerRadius = 4
    $battery.BorderThickness = 1
    $battery.BorderBrush = '#64748b'
    $battery.Background = '#111827'
    $battery.VerticalAlignment = 'Center'

    $fill = New-Object System.Windows.Shapes.Rectangle
    $fill.Height = 7
    $fill.HorizontalAlignment = 'Left'
    $fill.Margin = '2,1,2,1'
    $fill.RadiusX = 3
    $fill.RadiusY = 3
    $fill.Fill = Get-FillBrush $InitialPercent $Kind

    $battery.Child = $fill
    [System.Windows.Controls.Grid]::SetColumn($battery, 1)
    $row.Children.Add($battery) | Out-Null

    $valueBlock = New-Object System.Windows.Controls.TextBlock
    $valueBlock.Text = "$InitialPercent%"
    $valueBlock.Foreground = '#f8fafc'
    $valueBlock.FontSize = 10
    $valueBlock.FontWeight = 'SemiBold'
    $valueBlock.TextAlignment = 'Right'
    $valueBlock.VerticalAlignment = 'Center'
    [System.Windows.Controls.Grid]::SetColumn($valueBlock, 2)
    $row.Children.Add($valueBlock) | Out-Null

    [pscustomobject]@{
        Root = $row
        Label = $labelBlock
        Fill = $fill
        Battery = $battery
        Value = $valueBlock
        Kind = $Kind
    }
}

function Set-Row($Row, [int]$Percent) {
    $Percent = Clamp-Percent $Percent
    $innerWidth = [Math]::Max(0, $Row.Battery.ActualWidth - 4)
    if ($innerWidth -eq 0) { $innerWidth = 80 }
    $Row.Fill.Width = [Math]::Max(2, $innerWidth * $Percent / 100)
    $Row.Fill.Fill = Get-FillBrush $Percent $Row.Kind
    $Row.Value.Text = "$Percent%"
}

$window = New-Object System.Windows.Window
$window.Width = 142
$window.Height = 129
$window.WindowStyle = 'None'
$window.AllowsTransparency = $true
$window.Background = 'Transparent'
$window.Topmost = $true
$window.ShowInTaskbar = $false
$window.ResizeMode = 'NoResize'
$window.Title = 'AI Usage Gauge'

$outer = New-Object System.Windows.Controls.Border
$outer.CornerRadius = 10
$outer.Background = '#dd0f172a'
$outer.BorderBrush = '#334155'
$outer.BorderThickness = 1
$outer.Padding = '9,5,9,5'

$stack = New-Object System.Windows.Controls.StackPanel

# --- Codex section ---
$titleRow = New-Object System.Windows.Controls.DockPanel
$titleRow.Margin = '0,0,0,2'
$titleRow.LastChildFill = $true
$titleRow.ToolTip = 'Left click and drag to move. Right click to close.'

$planBlock = New-Object System.Windows.Controls.TextBlock
$planBlock.Text = ''
$planBlock.Foreground = '#7dd3fc'
$planBlock.FontSize = 9
$planBlock.FontWeight = 'SemiBold'
$planBlock.Margin = '4,0,0,0'
[System.Windows.Controls.DockPanel]::SetDock($planBlock, 'Right')
$titleRow.Children.Add($planBlock) | Out-Null

$title = New-Object System.Windows.Controls.TextBlock
$title.Text = 'Codex rate'
$title.Foreground = '#cbd5e1'
$title.FontSize = 9
$title.TextTrimming = 'CharacterEllipsis'
$titleRow.Children.Add($title) | Out-Null
$stack.Children.Add($titleRow) | Out-Null

$codex5hRow = New-Row '--' 0 'primary'
$codex7dRow = New-Row '--' 0 '7d'
$codex5hRow.Value.Text = '--'
$codex7dRow.Root.Visibility = 'Collapsed'
$stack.Children.Add($codex5hRow.Root) | Out-Null
$stack.Children.Add($codex7dRow.Root) | Out-Null

$footer = New-Object System.Windows.Controls.TextBlock
$footer.Foreground = '#94a3b8'
$footer.FontSize = 8
$footer.Margin = '0,0,0,3'
$footer.Text = 'loading...'
$stack.Children.Add($footer) | Out-Null

# --- Separator ---
$sep = New-Object System.Windows.Controls.Border
$sep.Height = 1
$sep.Background = '#334155'
$sep.Margin = '0,0,0,3'
$stack.Children.Add($sep) | Out-Null

# --- Claude section ---
# 背景を Transparent にしてセクション全体でダブルクリックを受け取れるようにする
$claudePanel = New-Object System.Windows.Controls.StackPanel
$claudePanel.Background = 'Transparent'
$stack.Children.Add($claudePanel) | Out-Null

$claudeTitle = New-Object System.Windows.Controls.TextBlock
$claudeTitle.Text = 'Claude rate'
$claudeTitle.Foreground = '#cbd5e1'
$claudeTitle.FontSize = 9
$claudeTitle.Margin = '0,0,0,2'
$claudePanel.Children.Add($claudeTitle) | Out-Null

$claude5hRow = New-Row '5h' 0 'primary'
$claude7dRow = New-Row '7d' 0 '7d'
$claudePanel.Children.Add($claude5hRow.Root) | Out-Null
$claudePanel.Children.Add($claude7dRow.Root) | Out-Null

$claudeFooter = New-Object System.Windows.Controls.TextBlock
$claudeFooter.Foreground = '#94a3b8'
$claudeFooter.FontSize = 8
$claudeFooter.Margin = '0,0,0,0'
$claudeFooter.Text = 'loading...'
$claudePanel.Children.Add($claudeFooter) | Out-Null

$outer.Child = $stack
$window.Content = $outer

$window.Add_MouseLeftButtonDown({
    # DragMove はボタンが離されるまで戻らない。移動後の位置を保存する
    try {
        $window.DragMove()
    } catch [System.InvalidOperationException] {
        # ボタンが既に離されていた場合 (DragMove の仕様上の例外)。移動していないので保存しない
        return
    }
    try {
        Save-GaugePosition $window.Left $window.Top
    } catch {
        $footer.ToolTip = 'ゲージ位置を保存できませんでした: ' + $_.Exception.Message
    }
})
$window.Add_MouseRightButtonUp({
    $window.Close()
})

# Claude 欄のダブルクリック: ログインが必要なときだけ `claude auth login` を開く
$claudePanel.Add_MouseLeftButtonDown({
    param($sender, $e)
    if ($e.ClickCount -ne 2) { return }
    $e.Handled = $true
    if (!$script:ClaudeNeedsLogin) { return }
    try {
        Start-ClaudeLogin
        $claudeFooter.Text = 'waiting for login...'
    } catch {
        $claudeFooter.Text = 'login launch failed'
        $claudeFooter.ToolTip = 'ログイン用 PowerShell を起動できませんでした: ' + $_.Exception.Message
    }
})

function Clear-Row($Row) {
    $Row.Value.Text = '--'
    $Row.Fill.Width = 0
}

function Update-CodexUsage {
    try {
        $usage = Get-CodexUsage
        $codexRows = @($codex5hRow, $codex7dRow)
        for ($i = 0; $i -lt $codexRows.Count; $i++) {
            $row = $codexRows[$i]
            if ($i -ge $usage.Windows.Count) { $row.Root.Visibility = 'Collapsed'; continue }
            $entry = $usage.Windows[$i]
            $row.Root.Visibility = 'Visible'
            $row.Label.Text = $entry.Label
            $row.Kind = $entry.Kind
            Set-Row $row $entry.Remaining
        }
        $footer.Text = 'reset ' + (($usage.Windows | ForEach-Object { Format-Duration $_.Reset }) -join ' / ')
        $footer.ToolTip = '利用枠の残率（残りトークン数ではありません）。plan_type: ' + $usage.PlanType
        $planBlock.Text = Get-CodexPlanLabel $usage.PlanType
        $planBlock.ToolTip = 'plan_type: ' + $usage.PlanType
        $window.Height = if ($usage.Windows.Count -eq 1) { 113 } else { 129 }
        if ($usage.LimitReached) {
            $title.Text = 'Codex rate - capped'
            $outer.BorderBrush = '#ef4444'
        } else {
            $title.Text = 'Codex rate'
            $outer.BorderBrush = '#334155'
        }
    } catch {
        $title.Text = 'Codex rate'
        $planBlock.Text = ''
        $planBlock.ToolTip = $null
        $codex5hRow.Root.Visibility = 'Visible'
        $codex5hRow.Label.Text = '--'
        Clear-Row $codex5hRow
        $codex7dRow.Root.Visibility = 'Collapsed'
        $footer.Text = '取得不可'
        $footer.ToolTip = 'Codex使用量を取得できません。ログイン状態と接続を確認してください。' + "`n" + $_.Exception.Message
        $window.Height = 113
        $outer.BorderBrush = '#ef4444'
    }
}

function Update-ClaudeUsage {
    try {
        $cl = Get-ClaudeUsage
        $script:ClaudeNeedsLogin = $false
        Set-Row $claude5hRow $cl.FiveHourRemaining
        Set-Row $claude7dRow $cl.SevenDayRemaining
        $claudeFooter.Text = ('reset {0} / {1}' -f (Format-Duration $cl.FiveHourReset), (Format-Duration $cl.SevenDayReset))
        $claudeFooter.ToolTip = '利用枠の残率（Claude Code の /usage と同じ値）'
    } catch {
        Clear-Row $claude5hRow
        Clear-Row $claude7dRow
        $errMsg = $_.Exception.Message
        if ($errMsg -eq $ClaudeTokenExpiredMessage) {
            $script:ClaudeNeedsLogin = $true
            $claudeFooter.Text = 'expired: open Claude Code'
            $claudeFooter.ToolTip = 'アクセストークンの期限切れです。Claude Code を起動すると自動で更新され、数秒でゲージに反映されます。ダブルクリックで `claude auth login`（ブラウザ認証）も開けます。'
        } elseif ($errMsg -eq $ClaudeLoginRequiredMessage) {
            $script:ClaudeNeedsLogin = $true
            $claudeFooter.Text = 'login: double-click'
            $claudeFooter.ToolTip = 'Claude Code のログインが切れています。ダブルクリックで `claude auth login` を開き、ブラウザで認証してください。'
        } else {
            $script:ClaudeNeedsLogin = $false
            $claudeFooter.Text = if ($errMsg -match '429') { 'rate limited - retrying...' } else { 'unavailable' }
            $claudeFooter.ToolTip = 'Claude使用量を取得できません。' + "`n" + $errMsg
        }
    }
}

function Update-Usage {
    Update-CodexUsage
    Update-ClaudeUsage
}

# 認証ファイルの更新 (Codex のアカウント切替、Claude の再ログイン/トークン更新) を検知して即時反映する。
# 書き込み途中を読まないよう、更新時刻が1周期変わらなくなってから再取得する。
function Test-AuthFileSettled([string]$Path) {
    if (!(Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }
    $stamp = (Get-Item -LiteralPath $Path).LastWriteTimeUtc
    $state = $script:AuthFileStamps[$Path]
    if ($null -eq $state) {
        $script:AuthFileStamps[$Path] = @{ Seen = $stamp; Applied = $stamp }
        return $false
    }
    if ($stamp -ne $state.Seen) {
        $state.Seen = $stamp
        return $false
    }
    if ($stamp -eq $state.Applied) { return $false }
    $state.Applied = $stamp
    return $true
}

function Update-OnAuthChange {
    if (Test-AuthFileSettled $AuthPath) { Update-CodexUsage }
    if (Test-AuthFileSettled $ClaudeCredsPath) { Update-ClaudeUsage }
}

$usageTimer = New-Object System.Windows.Threading.DispatcherTimer
$usageTimer.Interval = [TimeSpan]::FromSeconds([Math]::Max(15, $RefreshSeconds))
$usageTimer.Add_Tick({ Update-Usage })
$usageTimer.Start()

$authWatchTimer = New-Object System.Windows.Threading.DispatcherTimer
$authWatchTimer.Interval = [TimeSpan]::FromSeconds($AuthWatchIntervalSeconds)
$authWatchTimer.Add_Tick({ Update-OnAuthChange })
$authWatchTimer.Start()

$initialPosition = Get-InitialGaugePosition $window.Width $window.Height
$window.WindowStartupLocation = 'Manual'
$window.Left = $initialPosition.Left
$window.Top = $initialPosition.Top

$window.Add_SourceInitialized({
    Update-Usage
})

$window.Add_Closed({
    $script:GaugeMutex.ReleaseMutex()
    $script:GaugeMutex.Dispose()
})

$null = $window.ShowDialog()
