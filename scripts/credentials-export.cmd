@echo off
chcp 65001 >nul
setlocal EnableExtensions DisableDelayedExpansion
set "DAILY_AUTO_SELF=%~f0"
:menu
echo.
echo =============================================
echo  CheckinDeck - Credential Export Tool (Windows)
echo =============================================
echo  Only for your own authorized accounts. Never share real credentials.
echo.
echo  [1] WorkBuddy
echo  [2] Qoder CN
echo  [3] TRAE CN
echo  [4] Huawei CodeArts
echo  [0] Exit
echo.
choice /c 12340 /n /m "Select platform: "
if errorlevel 5 goto end
if errorlevel 4 goto codearts
if errorlevel 3 goto trae
if errorlevel 2 goto qoder
if errorlevel 1 goto wb
goto menu
:wb
echo  [1] First-time Secret setup
echo  [2] Maintenance JSON later
choice /c 12 /n /m "Select output purpose: "
set "DAILY_AUTO_ENGINE=powershell.exe"
if errorlevel 2 (
  set "DAILY_AUTO_PROVIDER=workbuddy-json.ps1"
) else (
  set "DAILY_AUTO_PROVIDER=workbuddy-secret.ps1"
)
goto run
:qoder
where pwsh >nul 2>nul || (
  echo Qoder CN needs PowerShell 7.4 or newer.
  goto done
)
set "DAILY_AUTO_ENGINE=pwsh.exe"
set "DAILY_AUTO_PROVIDER=qoder.ps1"
goto run
:trae
where git >nul 2>nul || (
  echo TRAE CN needs Git.
  goto done
)
where node >nul 2>nul || (
  echo TRAE CN needs Node.js 22+.
  goto done
)
where npm >nul 2>nul || (
  echo TRAE CN needs npm.
  goto done
)
set "DAILY_AUTO_ENGINE=powershell.exe"
set "DAILY_AUTO_PROVIDER=trae.ps1"
goto run
:codearts
echo Create your own access key in the Huawei Cloud console: https://console.huaweicloud.com/
set "DAILY_AUTO_ENGINE=powershell.exe"
set "DAILY_AUTO_PROVIDER=codearts.ps1"
:run
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -Command "$ErrorActionPreference='Stop'; $s=[IO.File]::ReadAllText($env:DAILY_AUTO_SELF,[Text.Encoding]::UTF8); $start=':DAILY_AUTO_BEGIN_'+$env:DAILY_AUTO_PROVIDER; $stop=':DAILY_AUTO_END_'+$env:DAILY_AUTO_PROVIDER; $m=[regex]::Match($s,'(?ms)^'+[regex]::Escape($start)+'\r?\n(.*?)^'+[regex]::Escape($stop)+'\r?$'); if(-not $m.Success){throw 'Embedded provider missing'}; $dir=Join-Path ([IO.Path]::GetTempPath()) ('CheckinDeck-'+[guid]::NewGuid().ToString('N')); [IO.Directory]::CreateDirectory($dir) | Out-Null; $rc=1; try {$file=Join-Path $dir $env:DAILY_AUTO_PROVIDER; [IO.File]::WriteAllText($file,$m.Groups[1].Value,[Text.UTF8Encoding]::new($true)); & $env:DAILY_AUTO_ENGINE -NoLogo -NoProfile -ExecutionPolicy Bypass -File $file; $rc=$LASTEXITCODE} finally {Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue}; exit $rc"
if errorlevel 1 echo Setup not completed. Check the error above, dependencies and local login state.
:done
echo.
pause
goto menu
:end
endlocal
exit /b 0

:DAILY_AUTO_BEGIN_workbuddy-secret.ps1
param([string]$Phone)

$ErrorActionPreference = "Stop"
try {
    if ($Phone) { $phone = $Phone.Trim() }
    else { $phone = (Read-Host "请输入当前 WorkBuddy 账号的手机号").Trim() }
    if ($phone -notmatch '^\+?[0-9]{5,20}$') { throw "手机号格式不正确" }

    # 1. 自动定位真正的 Electron 主程序 WorkBuddy-app.exe（不是外层启动器 WorkBuddy.exe）
    $exe = $null
    if ($env:WORKBUDDY_EXE -and (Test-Path -LiteralPath $env:WORKBUDDY_EXE -PathType Leaf)) {
        $exe = $env:WORKBUDDY_EXE
    }
    if (-not $exe) {
        $roots = @()
        foreach ($hive in @(
            "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*"
            "HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*"
            "HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*"
        )) {
            foreach ($app in (Get-ItemProperty $hive -ErrorAction SilentlyContinue)) {
                if ($app.DisplayName -notlike "*WorkBuddy*") { continue }
                if ($app.DisplayIcon) {
                    $icon = ([string]$app.DisplayIcon -replace ',\s*-?\d+\s*$', '').Trim().Trim('"')
                    if ($icon) { $roots += (Split-Path -Parent $icon) }
                }
                if ($app.InstallLocation) { $roots += $app.InstallLocation }
            }
        }
        $roots += @(
            "$env:LOCALAPPDATA\Programs\WorkBuddy"
            "$env:LOCALAPPDATA\WorkBuddy"
            "$env:ProgramFiles\WorkBuddy"
            "${env:ProgramFiles(x86)}\WorkBuddy"
        )
        foreach ($root in ($roots | Where-Object { $_ } | Select-Object -Unique)) {
            $vdir = Join-Path $root "versions"
            if (-not (Test-Path -LiteralPath $vdir)) { continue }
            $cand = Get-ChildItem -LiteralPath $vdir -Directory -ErrorAction SilentlyContinue |
                Sort-Object { try { [version]$_.Name } catch { [version]'0.0.0' } } -Descending |
                ForEach-Object { Join-Path $_.FullName "WorkBuddy-app.exe" } |
                Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } |
                Select-Object -First 1
            if ($cand) { $exe = $cand; break }
        }
    }
    if (-not $exe) { throw '找不到 WorkBuddy-app.exe，请先登录并运行 WorkBuddy，或设置 $env:WORKBUDDY_EXE' }

    # 2. 定位并读取认证文件（兼容自定义 --user-data-dir 与旧版默认路径）
    $preferred = @()
    if ($env:WORKBUDDY_AUTH_FILE) { $preferred += $env:WORKBUDDY_AUTH_FILE }
    try {
        foreach ($wbProc in @(Get-CimInstance Win32_Process -Filter "Name='WorkBuddy-app.exe'" -ErrorAction Stop)) {
            $m = [regex]::Match([string]$wbProc.CommandLine, '--user-data-dir=(?:"([^"]+)"|([^\s"]+))')
            if ($m.Success) {
                $udd = if ($m.Groups[1].Success) { $m.Groups[1].Value } else { $m.Groups[2].Value }
                $udd = $udd.TrimEnd('\')
                $parent = Split-Path -Parent $udd
                if ($parent) { $preferred += (Join-Path $parent 'auth\workbuddy-desktop.info') }
                $preferred += (Join-Path $udd 'auth\workbuddy-desktop.info')
            }
        }
    } catch {}
    $info = $null
    foreach ($c in $preferred) { if ($c -and (Test-Path -LiteralPath $c -PathType Leaf)) { $info = (Get-Item -LiteralPath $c).FullName; break } }
    if (-not $info) {
        $fallback = @(
            (Join-Path $env:LOCALAPPDATA 'CodeBuddyExtension\Data\Public\auth\workbuddy-desktop.info'),
            (Join-Path $env:APPDATA 'WorkBuddy\auth\workbuddy-desktop.info')
        ) | Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Leaf) } | ForEach-Object { Get-Item -LiteralPath $_ }
        $newest = @($fallback | Sort-Object LastWriteTime -Descending)
        if ($newest.Count -gt 0) { $info = $newest[0].FullName }
    }
    if (-not $info) { throw "找不到认证文件，请先登录 WorkBuddy" }
    Write-Host ("认证文件: " + $info)
    $raw = Get-Content -LiteralPath $info -Raw -Encoding UTF8

    # 3. 借用客户端运行时解出 at/rt
    $js = @'
const crypto = require('crypto');
let input = '';
process.stdin.setEncoding('utf8');
process.stdin.on('data', s => input += s);
process.stdin.on('end', () => {
  let key;
  function lp(s) { const b = Buffer.from(s, 'utf8'), n = Buffer.alloc(4); n.writeUInt32BE(b.length); return Buffer.concat([n, b]); }
  function dec(v) {
    if (typeof v === 'string') return v;
    if (!v || v.$wbEncrypted !== 1) throw Error('UNSUPPORTED_FORMAT');
    const e = JSON.parse(Buffer.from(v.envelope, 'base64').toString('utf8'));
    if (e.suite !== 1) throw Error('UNSUPPORTED_SUITE');
    if (!key) {
      const p = JSON.parse(process._linkedBinding('electron_browser_workbuddy_storage').loggerGet());
      if (p.version !== 1 || typeof p.atRestSecretKey !== 'string') throw Error('RUNTIME_UNAVAILABLE');
      key = crypto.createHash('sha256').update(p.atRestSecretKey, 'utf8').digest();
    }
    if (crypto.createHash('sha256').update(key).digest('hex').slice(0, 16) !== e.keyId) throw Error('KEY_MISMATCH');
    const aad = Buffer.concat([
      Buffer.from('WB-AAD\0', 'ascii'), Buffer.from([1]),
      lp('WBEV1'), lp('sym-v1'), Buffer.from([0, 0, 0, 1]),
      lp(e.keyId), Buffer.from([2, 0, 0])
    ]);
    const c = crypto.createDecipheriv('aes-256-gcm', key, Buffer.from(e.nonce, 'base64'), { authTagLength: 16 });
    c.setAAD(aad);
    c.setAuthTag(Buffer.from(e.authTag, 'base64'));
    const pl = Buffer.concat([c.update(Buffer.from(e.ciphertext, 'base64')), c.final()]);
    try { return pl.toString('utf8'); } finally { pl.fill(0); }
  }
  try {
    const d = JSON.parse(input.replace(/^\uFEFF/, ''));
    const pick = n => { let v = d[n]; if (v == null && d.auth) v = d.auth[n]; return v; };
    process.stdout.write(JSON.stringify({ ok: true, at: dec(pick('accessToken')), rt: dec(pick('refreshToken')) }));
  } catch (e) {
    process.stdout.write(JSON.stringify({ ok: false, error: e.message }));
  } finally { if (key) key.fill(0); }
});
'@

    $jsFile = [IO.Path]::Combine([IO.Path]::GetTempPath(), "wb_dec_" + [guid]::NewGuid().ToString("N") + ".js")
    [IO.File]::WriteAllText($jsFile, $js, (New-Object Text.UTF8Encoding($false)))
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $exe
        $psi.Arguments = '"' + $jsFile + '"'
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardInput = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $env:ELECTRON_RUN_AS_NODE = "1"
        try {
            $proc = [System.Diagnostics.Process]::Start($psi)
            $outTask = $proc.StandardOutput.ReadToEndAsync()
            $bytes = [Text.UTF8Encoding]::new($false).GetBytes($raw)
            $proc.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
            $proc.StandardInput.BaseStream.Flush()
            $proc.StandardInput.Close()
            if (-not $proc.WaitForExit(20000)) { $proc.Kill(); throw "解密超时" }
            $reply = $outTask.GetAwaiter().GetResult() | ConvertFrom-Json
        } finally {
            Remove-Item Env:\ELECTRON_RUN_AS_NODE -ErrorAction SilentlyContinue
        }
    } finally {
        Remove-Item -LiteralPath $jsFile -Force -ErrorAction SilentlyContinue
    }
    if (-not $reply.ok) { throw "解密失败：" + $reply.error }

    # 4. 清洗并校验
    $tokens = @{}
    foreach ($pair in @(@('accessToken', $reply.at), @('refreshToken', $reply.rt))) {
        $name = $pair[0]; $v = ([string]$pair[1]).Trim()
        for ($i = 0; $i -lt 2; $i++) {
            try { $d = ConvertFrom-Json -InputObject $v -ErrorAction Stop; if ($d -isnot [string]) { break }; $v = $d.Trim() } catch { break }
        }
        if (-not $v -or $v -cnotmatch '^[A-Za-z0-9._~+/-]+=*$') { throw "$name 为空或格式异常" }
        $tokens[$name] = $v
    }

    $text = "{0}:{1}:{2}" -f $phone, $tokens["accessToken"], $tokens["refreshToken"]
    Write-Output $text
    try {
        Set-Clipboard -Value $text -ErrorAction Stop
        Write-Host "已复制到剪贴板，可直接粘贴到 GitHub Secret" -ForegroundColor Green
    } catch {
        Write-Host "自动复制失败，请手动复制上面的输出" -ForegroundColor Yellow
    }
} catch {
    Write-Host ("提取失败：" + $_.Exception.Message) -ForegroundColor Red
    exit 1
}
:DAILY_AUTO_END_workbuddy-secret.ps1

:DAILY_AUTO_BEGIN_workbuddy-json.ps1
param([string]$Phone)

$ErrorActionPreference = "Stop"
try {
    if ($Phone) { $phone = $Phone.Trim() }
    else { $phone = (Read-Host '请输入账号手机号').Trim() }
    if ($phone -notmatch '^\+?[0-9]{5,20}$') { throw '手机号格式不正确' }

    # 1. 定位真正的 Electron 主程序 WorkBuddy-app.exe（不是外层启动器 WorkBuddy.exe）
    $exe = $null
    if ($env:WORKBUDDY_EXE -and (Test-Path -LiteralPath $env:WORKBUDDY_EXE -PathType Leaf)) {
        $exe = $env:WORKBUDDY_EXE
    }
    if (-not $exe) {
        $roots = @()
        foreach ($hive in @(
            "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*"
            "HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*"
            "HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*"
        )) {
            foreach ($app in (Get-ItemProperty $hive -ErrorAction SilentlyContinue)) {
                if ($app.DisplayName -notlike "*WorkBuddy*") { continue }
                if ($app.DisplayIcon) {
                    $icon = ([string]$app.DisplayIcon -replace ',\s*-?\d+\s*$', '').Trim().Trim('"')
                    if ($icon) { $roots += (Split-Path -Parent $icon) }
                }
                if ($app.InstallLocation) { $roots += $app.InstallLocation }
            }
        }
        $roots += @(
            "$env:LOCALAPPDATA\Programs\WorkBuddy"
            "$env:LOCALAPPDATA\WorkBuddy"
            "$env:ProgramFiles\WorkBuddy"
            "${env:ProgramFiles(x86)}\WorkBuddy"
        )
        foreach ($root in ($roots | Where-Object { $_ } | Select-Object -Unique)) {
            $vdir = Join-Path $root "versions"
            if (-not (Test-Path -LiteralPath $vdir)) { continue }
            $cand = Get-ChildItem -LiteralPath $vdir -Directory -ErrorAction SilentlyContinue |
                Sort-Object { try { [version]$_.Name } catch { [version]'0.0.0' } } -Descending |
                ForEach-Object { Join-Path $_.FullName "WorkBuddy-app.exe" } |
                Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } |
                Select-Object -First 1
            if ($cand) { $exe = $cand; break }
        }
    }
    if (-not $exe) { throw '找不到 WorkBuddy-app.exe，请先登录并运行 WorkBuddy，或设置 $env:WORKBUDDY_EXE' }

    # 2. 定位并读取认证文件（兼容自定义 --user-data-dir 与旧版默认路径）
    $preferred = @()
    if ($env:WORKBUDDY_AUTH_FILE) { $preferred += $env:WORKBUDDY_AUTH_FILE }
    try {
        foreach ($wbProc in @(Get-CimInstance Win32_Process -Filter "Name='WorkBuddy-app.exe'" -ErrorAction Stop)) {
            $m = [regex]::Match([string]$wbProc.CommandLine, '--user-data-dir=(?:"([^"]+)"|([^\s"]+))')
            if ($m.Success) {
                $udd = if ($m.Groups[1].Success) { $m.Groups[1].Value } else { $m.Groups[2].Value }
                $udd = $udd.TrimEnd('\')
                $parent = Split-Path -Parent $udd
                if ($parent) { $preferred += (Join-Path $parent 'auth\workbuddy-desktop.info') }
                $preferred += (Join-Path $udd 'auth\workbuddy-desktop.info')
            }
        }
    } catch {}
    $info = $null
    foreach ($c in $preferred) { if ($c -and (Test-Path -LiteralPath $c -PathType Leaf)) { $info = (Get-Item -LiteralPath $c).FullName; break } }
    if (-not $info) {
        $fallback = @(
            (Join-Path $env:LOCALAPPDATA 'CodeBuddyExtension\Data\Public\auth\workbuddy-desktop.info'),
            (Join-Path $env:APPDATA 'WorkBuddy\auth\workbuddy-desktop.info')
        ) | Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Leaf) } | ForEach-Object { Get-Item -LiteralPath $_ }
        $newest = @($fallback | Sort-Object LastWriteTime -Descending)
        if ($newest.Count -gt 0) { $info = $newest[0].FullName }
    }
    if (-not $info) { throw "找不到认证文件，请先登录 WorkBuddy" }
    Write-Host ("认证文件: " + $info)
    $raw = Get-Content -LiteralPath $info -Raw -Encoding UTF8

    # 3. 借用客户端运行时解密
    $js = @'
const crypto = require('crypto');
let input = '';
process.stdin.setEncoding('utf8');
process.stdin.on('data', s => input += s);
process.stdin.on('end', () => {
  let key;
  function lp(s) { const b = Buffer.from(s, 'utf8'), n = Buffer.alloc(4); n.writeUInt32BE(b.length); return Buffer.concat([n, b]); }
  function dec(v) {
    if (typeof v === 'string') return v;
    if (!v || v.$wbEncrypted !== 1) throw Error('UNSUPPORTED_FORMAT');
    const e = JSON.parse(Buffer.from(v.envelope, 'base64').toString('utf8'));
    if (e.suite !== 1) throw Error('UNSUPPORTED_SUITE');
    if (!key) {
      const p = JSON.parse(process._linkedBinding('electron_browser_workbuddy_storage').loggerGet());
      if (p.version !== 1 || typeof p.atRestSecretKey !== 'string') throw Error('RUNTIME_UNAVAILABLE');
      key = crypto.createHash('sha256').update(p.atRestSecretKey, 'utf8').digest();
    }
    if (crypto.createHash('sha256').update(key).digest('hex').slice(0, 16) !== e.keyId) throw Error('KEY_MISMATCH');
    const aad = Buffer.concat([
      Buffer.from('WB-AAD\0', 'ascii'), Buffer.from([1]),
      lp('WBEV1'), lp('sym-v1'), Buffer.from([0, 0, 0, 1]),
      lp(e.keyId), Buffer.from([2, 0, 0])
    ]);
    const c = crypto.createDecipheriv('aes-256-gcm', key, Buffer.from(e.nonce, 'base64'), { authTagLength: 16 });
    c.setAAD(aad);
    c.setAuthTag(Buffer.from(e.authTag, 'base64'));
    const pl = Buffer.concat([c.update(Buffer.from(e.ciphertext, 'base64')), c.final()]);
    try { return pl.toString('utf8'); } finally { pl.fill(0); }
  }
  try {
    const d = JSON.parse(input.replace(/^\uFEFF/, ''));
    const pick = n => { let v = d[n]; if (v == null && d.auth) v = d.auth[n]; return v; };
    process.stdout.write(JSON.stringify({ ok: true, at: dec(pick('accessToken')), rt: dec(pick('refreshToken')) }));
  } catch (e) {
    process.stdout.write(JSON.stringify({ ok: false, error: e.message }));
  } finally { if (key) key.fill(0); }
});
'@

    $jsFile = [IO.Path]::Combine([IO.Path]::GetTempPath(), "wb_dec_" + [guid]::NewGuid().ToString("N") + ".js")
    [IO.File]::WriteAllText($jsFile, $js, (New-Object Text.UTF8Encoding($false)))
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $exe
        $psi.Arguments = '"' + $jsFile + '"'
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardInput = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $env:ELECTRON_RUN_AS_NODE = "1"
        try {
            $proc = [System.Diagnostics.Process]::Start($psi)
            $outTask = $proc.StandardOutput.ReadToEndAsync()
            $bytes = [Text.UTF8Encoding]::new($false).GetBytes($raw)
            $proc.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
            $proc.StandardInput.BaseStream.Flush()
            $proc.StandardInput.Close()
            if (-not $proc.WaitForExit(20000)) { $proc.Kill(); throw '解密超时' }
            $reply = $outTask.GetAwaiter().GetResult() | ConvertFrom-Json
        } finally {
            Remove-Item Env:\ELECTRON_RUN_AS_NODE -ErrorAction SilentlyContinue
        }
    } finally {
        Remove-Item -LiteralPath $jsFile -Force -ErrorAction SilentlyContinue
    }
    if (-not $reply.ok) { throw ('解密失败：' + $reply.error) }

    # 4. 清洗并校验
    $vals = @{}
    foreach ($pair in @(@('access_token', $reply.at), @('refresh_token', $reply.rt))) {
        $name = $pair[0]; $v = ([string]$pair[1]).Trim()
        for ($i = 0; $i -lt 2; $i++) {
            try { $d = ConvertFrom-Json -InputObject $v -ErrorAction Stop; if ($d -isnot [string]) { break }; $v = $d.Trim() } catch { break }
        }
        if (-not $v -or $v -cnotmatch '^[A-Za-z0-9._~+/-]+=*$') { throw "$name 为空或格式异常" }
        $vals[$name] = $v
    }

    # 5. 按手机号归档输出 JSON（refresh_token 在前，access_token 在后）
    $node = [ordered]@{
        refresh_token = $vals['refresh_token']
        access_token  = $vals['access_token']
    }
    $accounts = [ordered]@{}
    $accounts[$phone] = $node
    $json = $accounts | ConvertTo-Json -Depth 4
    Write-Output $json
    try {
        Set-Clipboard -Value $json -ErrorAction Stop
        Write-Host '已复制 JSON 到剪贴板' -ForegroundColor Green
    } catch {
        Write-Host '自动复制失败，请手动复制上面的输出' -ForegroundColor Yellow
    }
} catch {
    Write-Host ('提取失败：' + $_.Exception.Message) -ForegroundColor Red
    exit 1
}
:DAILY_AUTO_END_workbuddy-json.ps1

:DAILY_AUTO_BEGIN_qoder.ps1
$ErrorActionPreference = "Stop"
$phone = (Read-Host "请输入当前账号手机号").Trim()
$mode = (Read-Host "输出格式（1=首次配置，2=JSON）").Trim()
if ($phone -notmatch '^\+?[0-9]{5,20}$' -or $mode -notin @("1","2")) {
    throw "手机号或输出格式不正确"
}
$root = @("com.qodercn.app.stable", "com.qoder.cn.app.stable") |
    ForEach-Object { Join-Path $env:APPDATA $_ } |
    Where-Object { Test-Path (Join-Path $_ "auth.v1.dat") } |
    Select-Object -First 1
if (-not $root) { throw "未找到新版 Qoder CN 登录态，请先登录客户端" }

Add-Type -AssemblyName System.Security.Cryptography.ProtectedData
$localState = Get-Content -Raw (Join-Path $root "Local State") | ConvertFrom-Json
$wrapped = [Convert]::FromBase64String($localState.os_crypt.encrypted_key)
if ([Text.Encoding]::ASCII.GetString($wrapped,0,5) -ne "DPAPI") {
    throw "不支持当前客户端的密钥格式"
}
$key = [Security.Cryptography.ProtectedData]::Unprotect(
    [byte[]]$wrapped[5..($wrapped.Length-1)],
    $null, [Security.Cryptography.DataProtectionScope]::CurrentUser)
$blob = [IO.File]::ReadAllBytes((Join-Path $root "auth.v1.dat"))
if ($blob.Length -le 31 -or [Text.Encoding]::ASCII.GetString($blob,0,3) -ne "v10") {
    throw "不支持当前客户端凭证格式"
}
$nonce = [byte[]]$blob[3..14]
$cipher = [byte[]]$blob[15..($blob.Length-17)]
$tag = [byte[]]$blob[($blob.Length-16)..($blob.Length-1)]
$plain = [byte[]]::new($cipher.Length)
$aes = [Security.Cryptography.AesGcm]::new($key,16)
try { $aes.Decrypt($nonce,$cipher,$tag,$plain) } finally { $aes.Dispose() }
$auth = [Text.Encoding]::UTF8.GetString($plain) | ConvertFrom-Json
$at = $auth.token
$rt = $auth.refreshToken
if ($at -notlike "dt-*" -or $rt -notlike "drt-*") {
    throw "未找到有效的设备 OAuth AT/RT"
}
if ($mode -eq "1") {
    Write-Output ("${phone}:${at}:${rt}")
} else {
    @{ $phone = @{ access_token = $at; refresh_token = $rt } } |
        ConvertTo-Json -Depth 4
}
:DAILY_AUTO_END_qoder.ps1

:DAILY_AUTO_BEGIN_trae.ps1
$ErrorActionPreference = "Stop"
$work = Join-Path ([System.IO.Path]::GetTempPath()) ("trae-cn-oauth-" + [guid]::NewGuid().ToString("N"))
$provider = Join-Path $work "provider"
$oldProvider = $env:TRAE_PROVIDER_DIR
try {
    New-Item -ItemType Directory -Path $work | Out-Null
    git init -q $provider
    if ($LASTEXITCODE -ne 0) { throw "Git 初始化失败" }
    git -C $provider fetch -q --depth=1 https://github.com/JsonLing/trae-cn-provider.git c9bb0b4052618e4881470b197c0b766628d4239f
    if ($LASTEXITCODE -ne 0) { throw "下载 OAuth 工具失败" }
    git -C $provider checkout -q --detach FETCH_HEAD
    if ($LASTEXITCODE -ne 0) { throw "切换固定版本失败" }
    Push-Location $provider
    try {
        npm.cmd ci --omit=dev --ignore-scripts
        if ($LASTEXITCODE -ne 0) { throw "安装依赖失败" }
    } finally { Pop-Location }
    $env:TRAE_PROVIDER_DIR = $provider
    $script = Join-Path $work "setup.py"
@'
import json
import os
import platform
import subprocess
import tempfile
import re
from pathlib import Path

CLIENTS = {1: "ono9krqynydwx5", 2: "en1oxy7wnw8j9n"}

class CheckinError(Exception):
    pass

DEVICE_PATTERN = re.compile(r"iCubeAuthInfo://icube-dc:([0-9]{12,20})$")

def devices():
    # Read only registered identifiers, not encrypted credential values.
    if platform.system() == "Darwin":
        roots = [Path.home() / "Library" / "Application Support"]
    elif platform.system() == "Windows":
        roots = [Path(os.environ[k]) for k in ("APPDATA", "LOCALAPPDATA")
                 if os.environ.get(k)]
    else:
        roots = [Path.home() / ".config"]
    result = {}
    for root in roots:
        try:
            apps = list(root.iterdir())
        except OSError:
            continue
        for app in apps:
            if "trae" not in app.name.lower():
                continue
            path = app / "User" / "globalStorage" / "storage.json"
            try:
                doc = json.loads(path.read_text(encoding="utf-8-sig"))
                if not isinstance(doc, dict):
                    continue
            except (OSError, ValueError):
                continue
            machine = doc.get("telemetry.machineId") or doc.get("machineId") or ""
            for key, value in doc.items():
                match = DEVICE_PATTERN.fullmatch(key)
                if match:
                    device = match.group(1)
                elif key.rstrip(":") == "iCubeAuthInfo://icube-dc":
                    device = str(value).strip()
                    if not re.fullmatch(r"[0-9]{12,20}", device):
                        continue
                else:
                    continue
                result[device] = (app.name, machine if isinstance(machine, str) else "")
    return result

def select_device():
    found = devices()
    if not found:
        raise CheckinError("未检测到真实 Aha 设备号，请先正常登录本机 TRAE CN。")
    if len(found) != 1:
        raise CheckinError("检测到多个设备，无法唯一确认，请检查本机客户端配置。")
    device, (app, _) = next(iter(found.items()))
    name = app.lower()
    source = 2 if "solo" in name or "traework" in name else 1
    return device, source

def required_string(record, *keys):
    for key in keys:
        value = record.get(key)
        if isinstance(value, str) and value.strip():
            return value.strip()
        if key in ("uid", "UserID", "userID", "userId", "user_id") and type(value) is int:
            return str(value)
    raise CheckinError("导出文件缺少字段：" + keys[0])

def read_export(path):
    # Only a JSON document explicitly selected by the user is accepted.
    if path.suffix.lower() != ".json":
        raise CheckinError("请选择明确导出的 JSON 文件")
    try:
        if path.stat().st_size > 2 * 1024 * 1024:
            raise CheckinError("导出文件过大")
        data = json.loads(path.read_text(encoding="utf-8-sig"))
    except (OSError, ValueError):
        raise CheckinError("无法打开或解析导出 JSON") from None
    if isinstance(data, dict):
        data = data.get("accounts", [data])
    if not isinstance(data, list) or not data or not all(isinstance(a, dict) for a in data):
        raise CheckinError("导出文件应为账号对象或账号数组")
    return data

def main():
    if os.getenv("GITHUB_ACTIONS") == "true":
        raise CheckinError("本工具仅供本机交互运行")
    provider = Path(os.environ["TRAE_PROVIDER_DIR"])
    mode = input("请选择（1=首次配置，2=生成 JSON）：").strip()
    if mode not in ("1", "2"):
        raise CheckinError("输出用途无效")
    with tempfile.TemporaryDirectory(prefix="trae-oauth-") as cred_dir:
        env = dict(os.environ, TRAE_PROXY_CRED_DIR=cred_dir)
        print("请在浏览器授权自己的 Trae 中国版账号；不同账号请先切换登录。")
        result = subprocess.run(
            ["node", "src/cli.js", "login", "--authorize-host", "https://www.trae.cn"],
            cwd=provider, env=env, check=False)
        if result.returncode:
            raise CheckinError("OAuth 授权失败，请检查浏览器登录状态")
        path = Path(cred_dir) / "credentials.json"
        if not path.is_file():
            raise CheckinError("OAuth 未生成凭证文件，请勿使用旧凭证")
        records = read_export(path)
        if len(records) != 1:
            raise CheckinError("本次授权应只对应一个账号")
        item = records[0]
        uid = required_string(item, "uid", "UserID", "userID", "userId", "user_id")
        at = required_string(item, "accessToken", "AccessToken", "Token", "token", "access_token")
        rt = required_string(item, "refreshToken", "RefreshToken", "refresh_token")
    device, src = select_device()
    accounts = [{"uid": uid, "accessToken": at, "refreshToken": rt,
                 "deviceId": device, "req_source": src}]
    if mode == "1":
        print("请复制以下 UID:AT:RT:DeviceID:ReqSource 到私有仓库 Secret：")
        for account in accounts:
            fields = [account["uid"], account["accessToken"],
                      account["refreshToken"], account["deviceId"],
                      str(account["req_source"])]
            if any(":" in field or "\n" in field or "\r" in field for field in fields):
                raise CheckinError("凭证包含不支持的分隔符")
            print(":".join(fields))
    else:
        print("以下 JSON 仅用于自己的私有运行仓库，请勿分享：")
        print(json.dumps(accounts, ensure_ascii=False, indent=2))

if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        print("\n已取消")
        raise SystemExit(130)
    except CheckinError as error:
        print("配置失败：" + str(error))
        raise SystemExit(1)
    except (OSError, ValueError, KeyError):
        print("配置失败：请检查依赖、授权结果或输入")
        raise SystemExit(1)
'@ | Set-Content -LiteralPath $script -Encoding UTF8
    if (Get-Command py -ErrorAction SilentlyContinue) {
        py -3 $script
    } else {
        python $script
    }
    if ($LASTEXITCODE -ne 0) { throw "配置失败" }
} finally {
    $env:TRAE_PROVIDER_DIR = $oldProvider
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}
:DAILY_AUTO_END_trae.ps1

:DAILY_AUTO_BEGIN_codearts.ps1
$ErrorActionPreference = 'Stop'
Write-Host "首次配置与后续维护均使用 CODEARTS_ACCOUNTS 的 JSON 数组。"
Write-Host "请输入本人华为云控制台创建的访问密钥（输入不回显）。"
function Read-Sensitive([string]$Prompt) {
    $secret = Read-Host $Prompt -AsSecureString
    $p = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secret)
    try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($p).Trim() }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($p); $secret.Dispose() }
}
$ak = Read-Sensitive 'AK'
$sk = Read-Sensitive 'SK'
if (-not $ak -or -not $sk) { throw "AK/SK 不能为空" }
Write-Host "仅复制到自己的私有仓库 Secret，不要公开："
ConvertTo-Json -InputObject @(@{ak=$ak;sk=$sk}) -Depth 4
:DAILY_AUTO_END_codearts.ps1
