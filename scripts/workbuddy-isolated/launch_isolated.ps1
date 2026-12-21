param(
    [Parameter(Mandatory = $true)][string]$Account,
    [switch]$WaitForExit
)
$ErrorActionPreference = 'Stop'
if ($Account -notmatch '^\+?[0-9]{5,20}$') {
    Write-Host '手机号格式不正确。' -ForegroundColor Red
    exit 1
}

# Locate WorkBuddy-app.exe (not the outer launcher).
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

# Every launch gets a fresh, isolated profile directory. Profiles are never shared or reused,
# so opening a new login can never refresh/revoke a session already exported to the panel.
$profilesRoot = Join-Path $PSScriptRoot 'profiles'
New-Item -ItemType Directory -Force -Path $profilesRoot | Out-Null
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$safeAccount = $Account.TrimStart('+')
$base = Join-Path $profilesRoot ("acc_{0}_{1}" -f $safeAccount, $stamp)
$n = 1
while (Test-Path -LiteralPath $base) {
    $base = Join-Path $profilesRoot ("acc_{0}_{1}_{2}" -f $safeAccount, $stamp, $n)
    $n++
}
New-Item -ItemType Directory -Force -Path (Join-Path $base 'app'), (Join-Path $base 'data') | Out-Null

# The host process may inject Electron/Node/Baggage variables; clear them for this child.
foreach ($name in @('ELECTRON_RUN_AS_NODE', 'NODE_OPTIONS', 'NODE_EXTRA_CA_CERTS')) {
    Remove-Item -LiteralPath "Env:$name" -ErrorAction SilentlyContinue
}
Get-ChildItem Env: | Where-Object { $_.Name -match '^(CODEBUDDY_|WORKBUDDY_|BAGGAGE$)' } |
    ForEach-Object { Remove-Item -LiteralPath "Env:$($_.Name)" -ErrorAction SilentlyContinue }

$env:WORKBUDDY_CONFIG_DIR = $base
$env:CODEBUDDY_CONFIG_DIR = $base
$env:WORKBUDDY_USER_DATA_DIR = Join-Path $base 'app'
$env:WORKBUDDY_DATA_DIR = Join-Path $base 'data'
$env:WORKBUDDY_DISABLE_AUTO_UPDATE = '1'

$p = Start-Process -FilePath $exe -PassThru
try { Set-Content -LiteralPath (Join-Path $base 'isolated.pid') -Value ([string]$p.Id) -Encoding ASCII } catch { }
Write-Host "已启动隔离窗口：账号 $Account，PID $($p.Id)"
Write-Host "独立配置目录：$base"
Write-Host '请只在刚打开的新窗口里登录这个账号；登录成功后运行“导出隔离账号凭据.cmd”，不要点“退出登录”。'
if ($WaitForExit) { Wait-Process -Id $p.Id }
