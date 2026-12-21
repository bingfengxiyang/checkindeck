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
        Write-Host "已复制到剪贴板，可直接粘贴到 GitHub Secret" -ForegroundColor Green
    } catch {
        Write-Host "自动复制失败，请手动复制上面的输出" -ForegroundColor Yellow
    }
} catch {
    Write-Host ("提取失败：" + $_.Exception.Message) -ForegroundColor Red
    exit 1
}
