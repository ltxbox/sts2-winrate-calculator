<#
  启动器：探测环境 → 渲染 harness 的 runtimeconfig → 起内置 node 服务 → 打开浏览器。
  出错时不闪退：把原因和人话的解决办法打在窗口里，并写进 logs\启动失败.txt。
  参数：-DiagOnly（只做环境检查，不起服务）
#>
param([switch]$DiagOnly)

$ErrorActionPreference = 'Stop'
$pkg = $null
try {
    . (Join-Path $PSScriptRoot 'common.ps1')
    $pkg = Get-PackagePaths
    $root = $pkg.Root
    $logs = Join-Path $root 'logs'
    New-Item -ItemType Directory -Force -Path $logs | Out-Null
    $utf8 = New-Object Text.UTF8Encoding($false)

    function Write-Head($t) { Write-Host ''; Write-Host "== $t ==" -ForegroundColor Cyan }
    function Write-Ok($t)   { Write-Host "  [OK]   $t" -ForegroundColor Green }
    function Write-Bad($t)  { Write-Host "  [问题] $t" -ForegroundColor Red }
    function Write-Note($t) { Write-Host "         $t" -ForegroundColor Yellow }

    $cfg = Read-Config $pkg.Config
    $harnessDir = Join-Path $root 'harness'
    $solverDll = Join-Path $root 'solver\CombatSolver.dll'
    $nodeExe = Join-Path $root 'node\node.exe'
    $serverJs = Join-Path $root 'server.mjs'
    $port = if ($cfg.port) { [int]$cfg.port } else { 8766 }

    Write-Host ''
    Write-Host '  杀戮尖塔 2 · 胜率测算（网页版）' -ForegroundColor White
    Write-Host '  正在检查环境…' -ForegroundColor Gray

    # ---------- 1. 包内文件 ----------
    Write-Head '包内文件'
    foreach ($f in @($serverJs, (Join-Path $harnessDir 'OfflineSearchHarness.exe'), (Join-Path $harnessDir 'OfflineSearchHarness.dll'), $solverDll)) {
        if (Test-Path $f) { Write-Ok (Split-Path -Leaf $f) } else { throw "包不完整：缺 $f。重新解压一份完整的压缩包（别只拷一部分）。" }
    }
    if (Test-Path $nodeExe) { Write-Ok ('node\node.exe ' + (& $nodeExe -v)) } else { Write-Note '包内没带 node.exe，改用系统 Node（需要 ≥18）' }

    # ---------- 2. 游戏 / RitsuLib ----------
    Write-Head '游戏与模组'
    $sts2Dir = $cfg.sts2DataDir
    if (-not $sts2Dir -or -not (Test-Path (Join-Path $sts2Dir 'sts2.dll'))) { $sts2Dir = Find-Sts2DataDir }
    if (-not $sts2Dir) {
        throw '找不到《杀戮尖塔2》的数据目录（要能找到 data_sts2_windows_x86_64\sts2.dll）。装好游戏再试；装在奇怪位置的话，把路径填进 config.json 的 sts2DataDir。'
    }
    Write-Ok ('游戏数据目录 ' + $sts2Dir)

    $ritsu = $null
    if ($cfg.ritsuLibDir -and (Test-Path $cfg.ritsuLibDir) -and $cfg.ritsuLibCompatDir -and (Test-Path $cfg.ritsuLibCompatDir)) {
        $ritsu = [pscustomobject]@{ Dir = $cfg.ritsuLibDir; Compat = $cfg.ritsuLibCompatDir; Shared = $cfg.ritsuLibSharedDir }
    }
    if (-not $ritsu) { $ritsu = Find-RitsuLib }
    if (-not $ritsu) {
        throw '找不到 RitsuLib（创意工坊 3747602295）。先在 Steam 创意工坊订阅 RitsuLib 并等下载完；装在别处就在 config.json 里填 ritsuLibDir / ritsuLibCompatDir / ritsuLibSharedDir。'
    }
    if (-not (Test-Path (Join-Path $ritsu.Compat 'STS2-RitsuLib.Runtime.dll'))) {
        throw ("RitsuLib 找到了（{0}），但 compat 目录里没有 STS2-RitsuLib.Runtime.dll。多半是 mod 版本不支持当前游戏版本——去创意工坊确认它支持 0.114.0 这类版本。" -f $ritsu.Dir)
    }
    Write-Ok ('RitsuLib ' + (Split-Path -Leaf $ritsu.Dir))

    # ---------- 3. .NET 9 ----------
    Write-Head '.NET 运行时'
    $dotnet = Assert-DotNet9 (Find-DotNet $cfg.dotnet)
    Write-Ok ('dotnet ' + $dotnet)

    # ---------- 4. 渲染 runtimeconfig（每次启动都按探测结果重写，换电脑/搬目录都不会失效） ----------
    Write-Head '模拟器配置'
    $tpl = Join-Path $harnessDir 'OfflineSearchHarness.runtimeconfig.template.json'
    $rc = Join-Path $harnessDir 'OfflineSearchHarness.runtimeconfig.json'
    if (-not (Test-Path $tpl) -and -not (Test-Path $rc)) { throw "缺 harness 的 runtimeconfig（$tpl）。包不完整，重新解压。" }
    if (Test-Path $tpl) {
        $t = [IO.File]::ReadAllText($tpl)
        $map = [ordered]@{
            '__STS2_DATA_DIR__'    = $sts2Dir
            '__RITSULIB_DIR__'     = $ritsu.Compat
            '__RITSULIB_COMPAT__'  = $ritsu.Compat
            '__RITSULIB_SHARED__'  = $ritsu.Shared
            '__COMBATSOLVER_DLL__' = (Resolve-Path $solverDll).Path
        }
        foreach ($k in $map.Keys) { $t = $t.Replace($k, ([string]$map[$k] -replace '\\', '/')) }
        [IO.File]::WriteAllText($rc, $t, $utf8)
        Write-Ok 'runtimeconfig 已按本机路径写好'
    } else {
        Write-Note '没有模板，沿用现有的 runtimeconfig（如果之前搬过目录，删掉它重开一次）'
    }

    # ---------- 5. 端口 ----------
    $ping = ''
    try { $ping = (Invoke-WebRequest ("http://127.0.0.1:{0}/api/ping" -f $port) -UseBasicParsing -TimeoutSec 2).Content } catch { }
    if ($ping) {
        Write-Ok ("服务已经在 {0} 端口跑着了" -f $port)
        Write-Host ''
        Write-Host ("  页面：http://127.0.0.1:{0}/" -f $port) -ForegroundColor White
        if (-not $DiagOnly) { Start-Process ("http://127.0.0.1:{0}/" -f $port) }
        Write-Host ''
        Read-Host '按回车关掉这个窗口（服务还在后台跑）' | Out-Null
        exit 0
    }
    Write-Ok ("端口 {0} 空闲" -f $port)

    if ($DiagOnly) {
        # 顺手用模拟器跑一局极小的，验证真能算
        Write-Head '模拟器试跑'
        $tmp = Join-Path $logs 'diag-run'
        if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force }
        New-Item -ItemType Directory -Force -Path $tmp | Out-Null
        $req = Join-Path $root 'data\selftest-request.json'
        if (Test-Path $req) {
            $t0 = Get-Date
            $out = & (Join-Path $harnessDir 'OfflineSearchHarness.exe') --request $req --label DIAG --out $tmp --profile VeryHigh --beam 40 --nodes 8000 --player-hp 40 --player-max-hp 70 2>&1
            $sec = [math]::Round(((Get-Date) - $t0).TotalSeconds, 1)
            if (Test-Path (Join-Path $tmp 'result.json')) { Write-Ok ("跑通了，{0}s" -f $sec) } else {
                $tail = ($out | Select-Object -Last 8) -join "`n"
                throw ("模拟器没跑通（{0}s）：`n{1}" -f $sec, $tail)
            }
        } else {
            Write-Note 'data\selftest-request.json 不在，跳过试跑'
        }
        Write-Host ''
        Write-Host ' 环境检查全部通过。双击 启动.cmd 就能用。' -ForegroundColor Green
        Write-Host ''
        Read-Host '按回车关闭' | Out-Null
        exit 0
    }

    # ---------- 6. 起服务 ----------
    Write-Head '启动服务'
    if (-not (Test-Path $nodeExe)) {
        $sys = Get-Command node -ErrorAction SilentlyContinue
        if (-not $sys) { throw '找不到 Node。包里的 node\node.exe 不见了，而且系统也没装 Node（需要 ≥18）。重新解压一份完整的包。' }
        $nodeExe = $sys.Source
        Write-Note ('用系统 Node：' + $nodeExe)
    }
    New-Item -ItemType Directory -Force -Path (Join-Path $root 'runs') | Out-Null
    $stdout = Join-Path $logs 'server.out.log'
    $stderr = Join-Path $logs 'server.err.log'
    $env:PORT = "$port"
    # 路径要自己加引号：Start-Process -ArgumentList 不会替带空格的路径转义，包在 "有空 格" 的目录里会起不来
    $p = Start-Process -FilePath $nodeExe -ArgumentList ('"{0}"' -f $serverJs) -WorkingDirectory $root -PassThru -WindowStyle Hidden `
        -RedirectStandardOutput $stdout -RedirectStandardError $stderr

    $ok = $false
    for ($i = 0; $i -lt 30; $i++) {
        Start-Sleep -Milliseconds 500
        try { $pong = (Invoke-WebRequest ("http://127.0.0.1:{0}/api/ping" -f $port) -UseBasicParsing -TimeoutSec 2).Content; if ($pong) { $ok = $true; break } } catch { }
        if ($p.HasExited) { break }
    }
    if (-not $ok) {
        $err = ''
        if (Test-Path $stderr) { $err = (Get-Content $stderr -Raw -Encoding UTF8) }
        if (-not $err -and (Test-Path $stdout)) { $err = (Get-Content $stdout -Raw -Encoding UTF8) }
        if ($p.HasExited) {
            throw ("服务启动就退出了。日志：`n" + ($err.Trim() | Select-Object -First 1) + "`n（完整日志在 logs\server.err.log）")
        }
        throw ("服务 15 秒内没在 {0} 端口起来。看 logs\server.err.log；如果端口被别的程序占着，把 config.json 里的 port 改成 8767 再试。" -f $port)
    }
    Write-Ok ("服务已启动（PID {0}）" -f $p.Id)

    $url = "http://127.0.0.1:{0}/" -f $port
    Write-Host ''
    Write-Host ("  页面：{0}" -f $url) -ForegroundColor White
    Write-Host '  关窗口不会停服务；要停服务在任务管理器里结束 node.exe，或运行 停止服务.cmd' -ForegroundColor DarkGray
    Start-Process $url
    Write-Host ''
    Read-Host '按回车关掉这个窗口（服务继续在后台跑）' | Out-Null
}
catch {
    $msg = $_.Exception.Message
    Write-Host ''
    Write-Host '  ✖ 启动失败' -ForegroundColor Red
    Write-Host ("  {0}" -f $msg) -ForegroundColor Red
    Write-Host ''
    Write-Host '  常见原因与解决办法：' -ForegroundColor Yellow
    Write-Host '   · 没装 .NET 9 运行时 → https://dotnet.microsoft.com/download/dotnet/9.0（选 “Run console apps”）' -ForegroundColor Yellow
    Write-Host '   · 没装游戏 / 没订阅 RitsuLib → 装好后再试' -ForegroundColor Yellow
    Write-Host '   · 包被挪动过、只解压了一部分 → 重新完整解压一次' -ForegroundColor Yellow
    Write-Host '   · 上面都对还不行 → 把下面这段发给做这个包的人：' -ForegroundColor Yellow
    Write-Host ''
    try {
        $log = Join-Path ($(if ($pkg) { $pkg.Root } else { $PSScriptRoot + '\..' })) 'logs\启动失败.txt'
        $body = ("[{0}]`r`n{1}`r`n`r`n{2}" -f (Get-Date).ToString('s'), $msg, ($_ | Out-String))
        [IO.File]::WriteAllText($log, $body, $utf8)
        Write-Host ("  已写进 {0}" -f $log) -ForegroundColor DarkGray
    } catch { }
    Write-Host ''
    Read-Host '按回车关闭' | Out-Null
    exit 1
}
