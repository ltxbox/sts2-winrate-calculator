<#
  公共工具：定位 Steam 库 / 游戏数据目录 / RitsuLib / .NET，读写包内 config.json。
  被 import_state.ps1 和 run_batch_parallel.ps1 dot-source（同一目录）。

  目录约定（打包后）：
    <包根>/scripts/   本文件和其它 ps1
    <包根>/harness/  OfflineSearchHarness.dll + runtimeconfig
    <包根>/solver/   CombatSolver.dll
    <包根>/data/     characters_starting_relics.json
    <包根>/config.json  用户可改的路径
#>

function Get-PackagePaths {
    $scripts = $PSScriptRoot
    $root = Split-Path -Parent $scripts
    [pscustomobject]@{
        Scripts = $scripts
        Root    = $root
        Config  = (Join-Path $root 'config.json')
    }
}

function Read-Config([string]$ConfigPath) {
    $cfg = [ordered]@{
        sts2DataDir       = ''
        ritsuLibDir       = ''
        ritsuLibCompatDir = ''
        ritsuLibSharedDir = ''
        dotnet            = ''
        port              = 8766
    }
    if (Test-Path $ConfigPath) {
        try {
            $j = Get-Content $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($j) {
                foreach ($k in @($cfg.Keys)) {
                    if (($j.PSObject.Properties.Name) -contains $k) {
                        $v = [string]$j.$k
                        if ($v) { $cfg[$k] = $v }
                    }
                }
            }
        } catch {
            Write-Warning ("config.json 读不了（{0}），按自动探测走。" -f $_.Exception.Message)
        }
    }
    return $cfg
}

function Get-SteamRoots {
    $roots = @()
    foreach ($k in @('HKCU:\Software\Valve\Steam', 'HKLM:\SOFTWARE\WOW6432Node\Valve\Steam', 'HKLM:\SOFTWARE\Valve\Steam')) {
        $p = $null
        try { $p = (Get-ItemProperty -Path $k -ErrorAction SilentlyContinue).SteamPath } catch { }
        if ($p) { $roots += $p }
        try { $p = (Get-ItemProperty -Path $k -ErrorAction SilentlyContinue).InstallPath } catch { }
        if ($p) { $roots += $p }
    }
    foreach ($d in @('C:', 'D:', 'E:', 'F:', 'G:', 'H:')) {
        if (-not (Test-Path ($d + '\'))) { continue }
        foreach ($sub in @('Steam', 'Program Files (x86)\Steam', 'Program Files\Steam', 'SteamLibrary', 'Steam\SteamLibrary')) {
            $p = Join-Path $d $sub
            if (Test-Path (Join-Path $p 'steamapps')) { $roots += $p }
        }
    }
    return @($roots | Where-Object { $_ -and (Test-Path $_) } | Select-Object -Unique)
}

function Get-SteamLibraryFolders([string]$SteamRoot) {
    $libs = @($SteamRoot)
    $vdf = Join-Path $SteamRoot 'steamapps\libraryfolders.vdf'
    if (Test-Path $vdf) {
        try {
            $t = Get-Content $vdf -Raw -Encoding UTF8
            foreach ($m in [regex]::Matches($t, '"path"\s+"([^"]+)"')) {
                $libs += ($m.Groups[1].Value -replace '\\\\', '\')
            }
        } catch { }
    }
    return @($libs | Where-Object { $_ -and (Test-Path $_) } | Select-Object -Unique)
}

function Find-Sts2DataDir {
    foreach ($steam in (Get-SteamRoots)) {
        foreach ($lib in (Get-SteamLibraryFolders $steam)) {
            foreach ($name in @('data_sts2_windows_x86_64', 'data_sts2_windows_x86')) {
                $p = Join-Path $lib ("steamapps\common\Slay the Spire 2\" + $name)
                if (Test-Path (Join-Path $p 'sts2.dll')) { return $p }
            }
        }
    }
    return ''
}

function Find-RitsuLib {
    $found = $null
    foreach ($steam in (Get-SteamRoots)) {
        foreach ($lib in (Get-SteamLibraryFolders $steam)) {
            $base = Join-Path $lib 'steamapps\workshop\content\2868840\3747602295'
            if (-not (Test-Path $base)) { continue }
            $compat = ''
            $compatRoot = Join-Path $base 'compat'
            if (Test-Path $compatRoot) {
                $dirs = @(Get-ChildItem $compatRoot -Directory -ErrorAction SilentlyContinue |
                    Where-Object { Test-Path (Join-Path $_.FullName 'STS2-RitsuLib.Runtime.dll') })
                if ($dirs.Count -gt 0) {
                    $best = $dirs | Sort-Object {
                        $v = $null
                        [void][version]::TryParse(($_.Name -replace '[^0-9\.]', ''), [ref]$v)
                        if ($v) { $v } else { [version]'0.0' }
                    } | Select-Object -Last 1
                    $compat = $best.FullName
                }
            }
            if (-not $found -and $compat) {
                $found = [pscustomobject]@{
                    Dir    = $base
                    Compat = $compat
                    Shared = (Join-Path $base 'shared')
                }
            }
        }
    }
    return $found
}

function Find-DotNet([string]$Configured) {
    $cands = @()
    if ($Configured) { $cands += $Configured }
    $cands += (Join-Path (Join-Path (Split-Path -Parent $PSScriptRoot) 'runtime') 'dotnet.exe')
    $cands += 'D:\dotnet9\dotnet.exe'
    $cands += 'C:\Program Files\dotnet\dotnet.exe'
    $cands += 'C:\Program Files (x86)\dotnet\dotnet.exe'
    foreach ($c in $cands) { if ($c -and (Test-Path $c)) { return $c } }
    $cmd = Get-Command dotnet -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    return ''
}

function Assert-DotNet9([string]$DotnetPath) {
    if (-not $DotnetPath) {
        throw '没找到 .NET。装 .NET 9 运行时：https://dotnet.microsoft.com/download/dotnet/9.0 （选 "Run console apps" 那栏），或在 config.json 的 dotnet 里写完整路径。'
    }
    $out = & $DotnetPath --list-runtimes 2>$null
    if (-not ($out -match 'Microsoft\.NETCore\.App 9\.')) {
        throw ("这个 dotnet 没有 .NET 9 运行时：{0}。装 9.x 后再试（9.0 或以上都行）。" -f $DotnetPath)
    }
    return $DotnetPath
}

# 把包内 runtimeconfig 模板里的占位符换成真实路径；已经是真实路径的文件直接跳过。
function Write-HarnessRuntimeConfig {
    param(
        [string]$HarnessDir,
        [hashtable]$Values
    )
    $rc = Join-Path $HarnessDir 'OfflineSearchHarness.runtimeconfig.json'
    if (-not (Test-Path $rc)) { throw "缺文件：$rc" }
    $t = [IO.File]::ReadAllText($rc)
    if ($t -notmatch '__STS2_DATA_DIR__') { return }
    foreach ($k in $Values.Keys) {
        $v = [string]$Values[$k]
        $v = $v -replace '\\', '/'
        $t = $t.Replace($k, $v)
    }
    [IO.File]::WriteAllText($rc, $t, (New-Object Text.UTF8Encoding($false)))
}
