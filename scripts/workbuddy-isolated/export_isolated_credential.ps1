param(
    [Parameter(Mandatory = $true)][string]$Account,
    [string]$ProfileDir = '',
    [int]$ClientPid = 0,
    [switch]$KeepClient
)
$ErrorActionPreference = 'Stop'
if ($Account -notmatch '^\+?[0-9]{5,20}$') {
    Write-Host '手机号格式不正确。' -ForegroundColor Red
    exit 1
}
$safeAccount = $Account.TrimStart('+')
$profilesRoot = Join-Path $PSScriptRoot 'profiles'

if (-not $ProfileDir) {
    if (-not (Test-Path -LiteralPath $profilesRoot)) {
        Write-Host "找不到隔离配置目录：$profilesRoot" -ForegroundColor Red
        exit 1
    }
    $prefix = "acc_$safeAccount"
    $candidates = @()
    foreach ($dir in (Get-ChildItem -LiteralPath $profilesRoot -Directory -ErrorAction SilentlyContinue)) {
        if ($dir.Name -ne $prefix -and $dir.Name -notlike "${prefix}_*") { continue }
        $auth = Join-Path $dir.FullName 'auth\workbuddy-desktop.info'
        if (Test-Path -LiteralPath $auth -PathType Leaf) {
            $candidates += [pscustomobject]@{ Dir = $dir.FullName; AuthTime = (Get-Item -LiteralPath $auth).LastWriteTime }
        }
    }
    $best = @($candidates | Sort-Object AuthTime -Descending | Select-Object -First 1)
    if ($best.Count -eq 0) {
        Write-Host "找不到 $Account 已登录的隔离配置，请先运行“打开隔离WorkBuddy.cmd”并登录该账号。" -ForegroundColor Red
        exit 1
    }
    $ProfileDir = $best[0].Dir
}
$ProfileDir = (Get-Item -LiteralPath $ProfileDir).FullName
$authFile = Join-Path $ProfileDir 'auth\workbuddy-desktop.info'
if (-not (Test-Path -LiteralPath $authFile -PathType Leaf)) {
    Write-Host "该配置目录里还没有登录信息：$authFile" -ForegroundColor Red
    exit 1
}

# Locate WorkBuddy-app.exe.
$exe = $null
$root = Join-Path $env:LOCALAPPDATA 'Programs\WorkBuddy\versions'
if (Test-Path -LiteralPath $root) {
    $exe = Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue |
        Sort-Object { try { [version]$_.Name } catch { [version]'0.0.0' } } -Descending |
        ForEach-Object { Join-Path $_.FullName 'WorkBuddy-app.exe' } |
        Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } |
        Select-Object -First 1
}
if (-not $exe) {
    Write-Host '找不到 WorkBuddy-app.exe，请确认已安装 WorkBuddy 客户端。' -ForegroundColor Red
    exit 1
}

# Isolate decryption runtime to this profile's own directory.
foreach ($name in @('ELECTRON_RUN_AS_NODE', 'NODE_OPTIONS', 'NODE_EXTRA_CA_CERTS')) {
    Remove-Item -LiteralPath "Env:$name" -ErrorAction SilentlyContinue
}
Get-ChildItem Env: | Where-Object { $_.Name -match '^(CODEBUDDY_|WORKBUDDY_|BAGGAGE$)' } |
    ForEach-Object { Remove-Item -LiteralPath "Env:$($_.Name)" -ErrorAction SilentlyContinue }
$env:WORKBUDDY_CONFIG_DIR = $ProfileDir
$env:CODEBUDDY_CONFIG_DIR = $ProfileDir
$env:WORKBUDDY_USER_DATA_DIR = Join-Path $ProfileDir 'app'
$env:WORKBUDDY_DATA_DIR = Join-Path $ProfileDir 'data'
$env:WORKBUDDY_EXE = $exe
$env:WORKBUDDY_AUTH_FILE = $authFile

$helper = Join-Path $PSScriptRoot 'wb_export_block.ps1'
if (-not (Test-Path -LiteralPath $helper -PathType Leaf)) {
    Write-Host "缺少导出组件：$helper" -ForegroundColor Red
    exit 1
}
$out = & $helper -Phone $Account 2>&1 | Out-String -Width 20000
$pattern = '(?m)^' + [regex]::Escape($Account) + ':([A-Za-z0-9._~+/-]+):([A-Za-z0-9._~+/-]+)\s*$'
$m = [regex]::Match($out, $pattern)
if (-not $m.Success) {
    Write-Host '提取凭据失败：' -ForegroundColor Red
    ($out -split "`r?`n" | Where-Object { $_ -match '\S' } | Select-Object -First 6 | ForEach-Object {
        if ($_.Length -gt 160) { $_.Substring(0, 160) + '...' } else { $_ }
    }) | ForEach-Object { Write-Host "  $_" }
    exit 1
}
$line = "{0}:{1}:{2}" -f $Account, $m.Groups[1].Value, $m.Groups[2].Value

function Get-TokenClaims([string]$token) {
    $seg = $token.Split('.')[1]
    switch ($seg.Length % 4) { 2 { $seg += '==' } 3 { $seg += '=' } }
    [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($seg.Replace('-', '+').Replace('_', '/'))) | ConvertFrom-Json
}
$atClaims = Get-TokenClaims $m.Groups[1].Value
$rtClaims = Get-TokenClaims $m.Groups[2].Value
$atExp = [DateTimeOffset]::FromUnixTimeSeconds([long]$atClaims.exp).ToLocalTime().ToString('yyyy-MM-dd HH:mm:ss')
$rtExp = [DateTimeOffset]::FromUnixTimeSeconds([long]$rtClaims.exp).ToLocalTime().ToString('yyyy-MM-dd HH:mm:ss')
if ([string]$atClaims.preferred_username -ne $Account) {
    Write-Host "警告：凭据里的账号是 $($atClaims.preferred_username)，不是 $Account。已停止导出。" -ForegroundColor Red
    exit 1
}

$exportsRoot = Join-Path $PSScriptRoot 'exports'
New-Item -ItemType Directory -Force -Path $exportsRoot | Out-Null
$credFile = Join-Path $exportsRoot ("cred_{0}.txt" -f $safeAccount)
[IO.File]::WriteAllText($credFile, $line + "`n", (New-Object Text.UTF8Encoding($false)))
try { Set-Clipboard -Value $line -ErrorAction Stop } catch { }

Write-Host "导出成功：$Account" -ForegroundColor Green
Write-Host "凭据文件：$credFile"
Write-Host "会话 sid：$($atClaims.sid)"
Write-Host "AT 到期：$atExp；RT 到期：$rtExp"

if (-not $KeepClient) {
    $pidToStop = $ClientPid
    if (-not $pidToStop) {
        $pidFile = Join-Path $ProfileDir 'isolated.pid'
        if (Test-Path -LiteralPath $pidFile) {
            $rawPid = (Get-Content -LiteralPath $pidFile -Raw -ErrorAction SilentlyContinue).Trim()
            if ($rawPid -match '^\d+$') { $pidToStop = [int]$rawPid }
        }
    }
    if ($pidToStop) {
        $proc = Get-Process -Id $pidToStop -ErrorAction SilentlyContinue
        if ($proc -and $proc.ProcessName -eq 'WorkBuddy-app') {
            & taskkill.exe /PID $pidToStop /T /F | Out-Null
            Start-Sleep -Seconds 2
            $still = Get-Process -Id $pidToStop -ErrorAction SilentlyContinue
            if ($still) {
                Write-Host "已发出关闭指令，但隔离进程 $pidToStop 仍在运行，请手动关闭该窗口（不要点退出登录）。" -ForegroundColor Yellow
            } else {
                Write-Host "隔离窗口已关闭（PID $pidToStop），面板现在可以独占这份会话。" -ForegroundColor Green
            }
        } else {
            Write-Host "未发现运行中的隔离窗口（PID $pidToStop），可能已手动关闭。" -ForegroundColor Yellow
        }
    } else {
        Write-Host '未找到隔离窗口 PID，请手动关闭刚登录的隔离窗口（不要点退出登录）。' -ForegroundColor Yellow
    }
}
Write-Host '请把凭据文件里的单行内容粘贴到 CheckinDeck 面板，替换同手机号那一行并保存。'
Write-Host '不要再次打开这个旧配置；以后重新登录同一账号，直接再运行“打开隔离WorkBuddy.cmd”新建空白配置即可。'
