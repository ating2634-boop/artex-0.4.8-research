# 诊断 Python 占满 CPU
#
# 用法：右键「使用 PowerShell 运行」，或在 PowerShell 里执行本脚本。
# 不需要管理员，但用管理员跑能看到全部进程。

$ErrorActionPreference = 'SilentlyContinue'

Write-Host ''
Write-Host '==========================================================' -ForegroundColor Cyan
Write-Host '  ARTEX Python 进程诊断' -ForegroundColor Cyan
Write-Host '==========================================================' -ForegroundColor Cyan

# ── 1. 找出所有 python 进程及其命令行 ─────────────────────────
Write-Host ''
Write-Host '[1] Python 进程明细（命令行）' -ForegroundColor Yellow

$py = Get-CimInstance Win32_Process -Filter "Name='python.exe' OR Name='python3.exe'" |
      Select-Object ProcessId, ParentProcessId, WorkingSetSize, CommandLine

if (-not $py) {
    Write-Host '    没有 python 进程在跑。' -ForegroundColor Green
    Write-Host '    如果不是 python 占的，请看任务管理器里其他进程。'
    exit
}

Write-Host ("    共 {0} 个 python 进程" -f $py.Count)
Write-Host ''

$i = 0
foreach ($p in $py) {
    $i++
    $mb = [math]::Round($p.WorkingSetSize / 1MB, 0)

    # 从命令行里认出是哪个工具
    $cmd = $p.CommandLine
    $tool = '???'
    foreach ($t in @('nxc', 'netexec', '_nxc-cli',
                     'sqlmap', '_sqlmap-cli',
                     'secretsdump', 'psexec', 'wmiexec', 'atexec', 'smbclient',
                     'GetNPUsers', 'GetUserSPNs',
                     'pypykatz', '_pypykatz-cli',
                     'dirsearch', 'oneforall',
                     'impacket')) {
        if ($cmd -like "*$t*") { $tool = $t; break }
    }
    if ($tool -eq '???' -and $cmd -like '*-c*') { $tool = '内联脚本(-c)' }
    if ($tool -eq '???' -and $cmd -like '*.py*') { $tool = '脚本文件' }

    Write-Host ("    #{0}  PID={1}  父={2}  {3} MB  工具={4}" -f `
        $i, $p.ProcessId, $p.ParentProcessId, $mb, $tool) -ForegroundColor White

    # 只打印命令行的关键部分，太长截断
    if ($cmd) {
        $short = $cmd
        if ($short.Length -gt 200) { $short = $short.Substring(0, 200) + '...' }
        Write-Host ("         {0}" -f $short) -ForegroundColor DarkGray
    }
}

# ── 2. 按工具统计 ────────────────────────────────────────────
Write-Host ''
Write-Host '[2] 按工具归类' -ForegroundColor Yellow

$groups = @{}
foreach ($p in $py) {
    $cmd = "$($p.CommandLine)"
    $k = '未识别'
    foreach ($t in @('nxc', 'netexec', 'sqlmap', 'secretsdump', 'psexec', 'wmiexec',
                     'atexec', 'smbclient', 'GetNPUsers', 'GetUserSPNs',
                     'pypykatz', 'dirsearch', 'oneforall')) {
        if ($cmd -like "*$t*") { $k = $t; break }
    }
    if (-not $groups.ContainsKey($k)) { $groups[$k] = 0 }
    $groups[$k]++
}
foreach ($k in $groups.Keys | Sort-Object) {
    Write-Host ("    {0,-16} {1} 个" -f $k, $groups[$k]) -ForegroundColor White
}

# ── 3. 父进程是谁 ────────────────────────────────────────────
Write-Host ''
Write-Host '[3] 这些 python 是谁拉起来的' -ForegroundColor Yellow

$parents = $py | ForEach-Object { $_.ParentProcessId } | Sort-Object -Unique
foreach ($ppid in $parents) {
    $pp = Get-CimInstance Win32_Process -Filter "ProcessId=$ppid"
    if ($pp) {
        Write-Host ("    PID {0}  {1}" -f $ppid, $pp.Name) -ForegroundColor White
        $c = $pp.CommandLine
        if ($c) {
            if ($c.Length -gt 160) { $c = $c.Substring(0, 160) + '...' }
            Write-Host ("         {0}" -f $c) -ForegroundColor DarkGray
        }
    } else {
        Write-Host ("    PID {0}  已退出（python 成了孤儿进程）" -f $ppid) -ForegroundColor Red
    }
}

# ── 4. ARTEX 自己的并发设置 ──────────────────────────────────
Write-Host ''
Write-Host '[4] ARTEX 并发相关设置' -ForegroundColor Yellow

$cfgPath = $null
foreach ($p in @("$PSScriptRoot\..\config.json",
                 "$PSScriptRoot\config.json",
                 "$PSScriptRoot\..\..\config.json")) {
    if (Test-Path $p) { $cfgPath = (Resolve-Path $p).Path; break }
}

if ($cfgPath) {
    Write-Host ("    config.json: {0}" -f $cfgPath) -ForegroundColor DarkGray
    try {
        $cfg = Get-Content $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json
        Write-Host ("    数据库端口: {0}" -f $cfg.database.port) -ForegroundColor White
    } catch {}
} else {
    Write-Host '    没找到 config.json（本脚本要放在 ARTEX 包根或 app 目录下跑）' -ForegroundColor DarkGray
}

# 从数据库读 workers / task_concurrency
$psql = $null
foreach ($p in @("$PSScriptRoot\..\pgsql\bin\psql.exe",
                 "$PSScriptRoot\pgsql\bin\psql.exe",
                 "$PSScriptRoot\..\..\pgsql\bin\psql.exe")) {
    if (Test-Path $p) { $psql = (Resolve-Path $p).Path; break }
}

if ($psql -and $cfgPath) {
    try {
        $cfg = Get-Content $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $env:PGPASSWORD = $cfg.database.password
        $env:PGCLIENTENCODING = 'UTF8'
        $q = "select key || ' = ' || value from settings where key in ('workers','task_concurrency_limit','task_concurrency_enabled') order by key;"
        Write-Host '    ---'
        & $psql -h 127.0.0.1 -p $cfg.database.port -U postgres -d artex -t -A -q -c $q 2>$null |
            ForEach-Object { Write-Host ("    " + $_) -ForegroundColor White }
        Remove-Item Env:\PGPASSWORD -ErrorAction SilentlyContinue
        Remove-Item Env:\PGCLIENTENCODING -ErrorAction SilentlyContinue
    } catch {
        Write-Host '    读数据库失败（服务没起？）' -ForegroundColor DarkGray
    }
}

# ── 5. 结论 ──────────────────────────────────────────────────
Write-Host ''
Write-Host '[5] 怎么处理' -ForegroundColor Yellow
Write-Host ''
Write-Host '    如果是同一个工具开了一堆（比如 10 个 nxc）：' -ForegroundColor White
Write-Host '      说明并发太高。到 系统 → 系统配置 里把' -ForegroundColor Gray
Write-Host '      「同时运行任务数」调小（比如 2），「每任务 worker 数」调成 2。' -ForegroundColor Gray
Write-Host ''
Write-Host '    如果每个 python 命令行都不一样（各跑各的）：' -ForegroundColor White
Write-Host '      是多个任务并行，同上，降低并发。' -ForegroundColor Gray
Write-Host ''
Write-Host '    如果命令行是 -c 开头的内联脚本，而且一直不结束：' -ForegroundColor White
Write-Host '      可能是 agent 写了个死循环，用下面命令杀掉：' -ForegroundColor Gray
Write-Host '        Get-Process python | Stop-Process -Force' -ForegroundColor Yellow
Write-Host ''
Write-Host '    如果父进程显示"已退出"：' -ForegroundColor White
Write-Host '      python 成了孤儿，ARTEX 已经管不到它们，必须手动杀。' -ForegroundColor Gray
Write-Host ''
Write-Host '==========================================================' -ForegroundColor Cyan
Write-Host '  把上面整段输出截图发回来，能直接定位原因。' -ForegroundColor Cyan
Write-Host '==========================================================' -ForegroundColor Cyan
Write-Host ''

Write-Host '按任意键退出...'
$null = $Host.UI.RawUI.ReadKey('NoEcho,IncludeKeyDown')
