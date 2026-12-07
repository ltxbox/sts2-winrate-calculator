<#
  停止服务：按端口找到监听进程，确认是 node 起的 server.mjs 再结束。
  不按命令行模糊匹配（以前这么干把自己也干掉了）。
#>
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'common.ps1')
$pkg = Get-PackagePaths
$cfg = Read-Config $pkg.Config
$port = if ($cfg.port) { [int]$cfg.port } else { 8766 }

try {
    $conns = @(Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction Stop)
} catch {
    $conns = @()
}
if (-not $conns.Count) {
    Write-Host ("端口 {0} 上没有服务在跑（可能已经停了）。" -f $port) -ForegroundColor Yellow
    Read-Host '按回车关闭' | Out-Null
    exit 0
}

$stopped = 0
foreach ($c in ($conns | Select-Object -ExpandProperty OwningProcess -Unique)) {
    $proc = Get-CimInstance Win32_Process -Filter ("ProcessId={0}" -f $c) -ErrorAction SilentlyContinue
    if (-not $proc) { continue }
    if ($proc.Name -ne 'node.exe') {
        Write-Host ("端口 {0} 被 {1}(PID {2}) 占着，不是这个计算器，没动它。" -f $port, $proc.Name, $c) -ForegroundColor Yellow
        continue
    }
    if ($proc.CommandLine -notlike '*server.mjs*') {
        Write-Host ("PID {0} 是 node，但不是本计算器的 server.mjs，没动它。" -f $c) -ForegroundColor Yellow
        continue
    }
    Stop-Process -Id $c -Force
    $stopped++
    Write-Host ("已停止服务（PID {0}）" -f $c) -ForegroundColor Green
}
if (-not $stopped) { Write-Host '没有可停的进程。' -ForegroundColor Yellow }
Read-Host '按回车关闭' | Out-Null
