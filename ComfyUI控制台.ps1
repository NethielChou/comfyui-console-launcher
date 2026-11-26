# ============================================================================
#  ComfyUI 图形控制台（PowerShell 5.1 + WPF / XAML）
#  通用版：输出目录自动识别，可用 logs\console_config.txt 覆盖（output_dir=...）
#  由 ComfyUI控制台.bat 双击启动；也可命令行调用：
#    powershell -NoProfile -ExecutionPolicy Bypass -File "ComfyUI控制台.ps1" -Action status
#    -Action start|stop|restart|status|open|log [-Mode normal|lowvram]
#
#  说明：
#   * 不修改 ComfyUI 本体；低显存模式使用 main\run_nvidia_gpu_lowvram.bat 副本。
#   * 服务以隐藏 cmd 窗口在后台运行，输出追加到 logs\comfyui_console.log。
#   * 回退：删除本文件、同目录 ComfyUI控制台.bat、main\run_nvidia_gpu_lowvram.bat
#     以及 logs\console_mode.txt 即可，不影响原有 启动ComfyUI-单实例.bat。
# ============================================================================

[CmdletBinding()]
param(
    [ValidateSet('start', 'stop', 'restart', 'status', 'open', 'log')]
    [string]$Action = '',

    [ValidateSet('normal', 'lowvram')]
    [string]$Mode = ''
)

$ErrorActionPreference = 'Stop'

$script:Root = $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($script:Root)) {
    $script:Root = Split-Path -Parent $MyInvocation.MyCommand.Definition
}
$script:MainDir    = Join-Path $script:Root 'main'
$script:NormalBat  = Join-Path $script:MainDir 'run_nvidia_gpu.bat'
$script:LowVramBat = Join-Path $script:MainDir 'run_nvidia_gpu_lowvram.bat'
$script:LogDir     = Join-Path $script:Root 'logs'
$script:LogPath    = Join-Path $script:LogDir 'comfyui_console.log'
$script:ModeFile   = Join-Path $script:LogDir 'console_mode.txt'
# 输出目录：优先 logs\console_config.txt，其次从 run_nvidia_gpu.bat 自动识别，最后回退
$script:OutputDir  = ''
$script:Port       = 8188
$script:Url        = 'http://127.0.0.1:8188'

try {
    $script:Ansi = [System.Text.Encoding]::GetEncoding(936)
} catch {
    $script:Ansi = [System.Text.Encoding]::Default
}

# ---------------------------------------------------------------------------
#  基础工具
# ---------------------------------------------------------------------------
function Ensure-LogDir {
    if (-not (Test-Path -LiteralPath $script:LogDir)) {
        New-Item -ItemType Directory -Path $script:LogDir -Force | Out-Null
    }
}

function Get-ConfiguredOutputDir {
    # 优先级：logs\console_config.txt > run_nvidia_gpu.bat 的 --output-directory > main\ComfyUI\output
    $configFile = Join-Path $script:LogDir 'console_config.txt'
    if (Test-Path -LiteralPath $configFile) {
        try {
            foreach ($line in [System.IO.File]::ReadAllLines($configFile, [System.Text.Encoding]::UTF8)) {
                if ($line -match '^\s*output_dir\s*=\s*(.+?)\s*$') {
                    $v = $Matches[1].Trim().Trim('"')
                    if (-not [string]::IsNullOrWhiteSpace($v)) { return $v }
                }
            }
        } catch { }
    }

    if (Test-Path -LiteralPath $script:NormalBat) {
        try {
            $batText = [System.IO.File]::ReadAllText($script:NormalBat, $script:Ansi)
            $vars = @{}
            foreach ($m in [regex]::Matches($batText, '(?im)^\s*set\s+"([^=]+)=([^"]*)"')) {
                $vars[$m.Groups[1].Value.Trim()] = $m.Groups[2].Value.Trim()
            }
            $argMatch = [regex]::Match($batText, '(?im)--output-directory\s+"?([^"\r\n]+?)"?(?:\s|$)')
            if ($argMatch.Success) {
                $value = $argMatch.Groups[1].Value.Trim()
                for ($depth = 0; $depth -lt 5; $depth++) {
                    if ($value -notmatch '%([^%]+)%') { break }
                    $varName = $Matches[1]
                    if (-not $vars.ContainsKey($varName)) { break }
                    $value = $value.Replace('%' + $varName + '%', [string]$vars[$varName])
                }
                if ($value -and $value -notmatch '%' -and $value -match '^[A-Za-z]:\\') { return $value }
            }
        } catch { }
    }

    return (Join-Path $script:MainDir 'ComfyUI\output')
}

function Show-FatalMessage {
    param([string]$Text)

    # 命令行模式（-Action）不弹窗：直接写 stderr 并返回，避免卡住脚本/CI/无人值守。
    if (-not [string]::IsNullOrWhiteSpace($script:Action)) {
        try { [Console]::Error.WriteLine($Text) } catch { }
        return
    }

    # 图形模式：弹系统消息框；万一失败则退回控制台输出。
    try {
        Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
        [void][System.Windows.Forms.MessageBox]::Show(
            $Text,
            'ComfyUI 控制台 - 启动失败',
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Error
        )
    } catch {
        try { [Console]::Error.WriteLine($Text) } catch { }
    }
}

function Add-ConsoleLog {
    param([string]$Message)
    try {
        Ensure-LogDir
        $line = '[控制台 ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '] ' + $Message + "`r`n"
        $bytes = $script:Ansi.GetBytes($line)
        $fs = [System.IO.File]::Open(
            $script:LogPath,
            [System.IO.FileMode]::Append,
            [System.IO.FileAccess]::Write,
            [System.IO.FileShare]::ReadWrite
        )
        try {
            $fs.Write($bytes, 0, $bytes.Length)
        } finally {
            $fs.Dispose()
        }
    } catch { }
}

function Rotate-LogIfNeeded {
    if (-not (Test-Path -LiteralPath $script:LogPath)) { return $false }
    try {
        $fi = Get-Item -LiteralPath $script:LogPath -ErrorAction Stop
        if ($fi.Length -le (50MB)) { return $false }
        $oldPath = $script:LogPath + '.old'
        if (Test-Path -LiteralPath $oldPath) {
            Remove-Item -LiteralPath $oldPath -Force -ErrorAction Stop
        }
        Move-Item -LiteralPath $script:LogPath -Destination $oldPath -Force -ErrorAction Stop
        return $true
    } catch {
        return $false
    }
}

function Get-VramText {
    try {
        $lines = @(& nvidia-smi --query-gpu=memory.used,memory.total --format=csv,noheader 2>$null)
        if ($LASTEXITCODE -eq 0 -and $lines.Count -gt 0) {
            $parts = ([string]$lines[0]) -split ','
            if ($parts.Count -ge 2) {
                return ($parts[0].Trim() + ' / ' + $parts[1].Trim())
            }
        }
    } catch { }
    return '显存不可用'
}

function Get-LogTail {
    param([int]$LineCount = 28)
    if (-not (Test-Path -LiteralPath $script:LogPath)) { return @() }

    $fs = $null
    try {
        $fs = [System.IO.File]::Open(
            $script:LogPath,
            [System.IO.FileMode]::Open,
            [System.IO.FileAccess]::Read,
            [System.IO.FileShare]::ReadWrite
        )
        $len = $fs.Length
        if ($len -le 0) { return @() }

        $readSize = [int][Math]::Min(131072, $len)
        [void]$fs.Seek(-$readSize, [System.IO.SeekOrigin]::End)
        $buffer = New-Object byte[] $readSize
        $read = $fs.Read($buffer, 0, $readSize)
        if ($read -le 0) { return @() }

        # 按字节切行，再逐行判断编码：ComfyUI(Python) 的 stdout 是 UTF-8，
        # 而 run_nvidia_gpu.bat 里 echo 出来的中文是 GBK。日志实际是混合编码，
        # 整文件按单一种编码解码会导致其中一种中文乱码。
        $blocks = New-Object System.Collections.ArrayList
        $start = 0
        for ($i = 0; $i -lt $read; $i++) {
            if ($buffer[$i] -eq 10) {
                $end = $i - 1
                if ($end -ge $start -and $buffer[$end] -eq 13) { $end-- }
                $lineLen = $end - $start + 1
                if ($lineLen -gt 0) {
                    $arr = New-Object byte[] $lineLen
                    [Array]::Copy($buffer, $start, $arr, 0, $lineLen)
                    [void]$blocks.Add($arr)
                } else {
                    [void]$blocks.Add((New-Object byte[] 0))
                }
                $start = $i + 1
            }
        }
        if ($start -lt $read) {
            $end = $read - 1
            if ($end -ge $start -and $buffer[$end] -eq 13) { $end-- }
            $lineLen = $end - $start + 1
            if ($lineLen -gt 0) {
                $arr = New-Object byte[] $lineLen
                [Array]::Copy($buffer, $start, $arr, 0, $lineLen)
                [void]$blocks.Add($arr)
            }
        }
        if ($readSize -lt $len -and $blocks.Count -gt 0) {
            $blocks.RemoveAt(0)   # 读到的第一行可能是半行
        }
        if ($blocks.Count -eq 0) { return @() }

        $utf8Strict = New-Object System.Text.UTF8Encoding($false, $true)
        $ansiEscape = New-Object System.Text.RegularExpressions.Regex(([string][char]27) + '\[[0-9;?]*[ -/]*[@-~]')
        $result = New-Object System.Collections.ArrayList
        $from = [Math]::Max(0, $blocks.Count - $LineCount)
        for ($j = $from; $j -lt $blocks.Count; $j++) {
            $lineBytes = [byte[]]$blocks[$j]
            if ($lineBytes.Length -eq 0) {
                [void]$result.Add('')
                continue
            }
            try {
                $lineText = $utf8Strict.GetString($lineBytes)
            } catch {
                $lineText = $script:Ansi.GetString($lineBytes)
            }
            # 去掉 Rich/ANSI 颜色码；进度条用 CR 覆盖，只保留最后一次状态。
            $lineText = $ansiEscape.Replace($lineText, '')
            $lastCr = $lineText.LastIndexOf([char]13)
            if ($lastCr -ge 0 -and $lastCr -lt ($lineText.Length - 1)) {
                $lineText = $lineText.Substring($lastCr + 1)
            }
            [void]$result.Add($lineText)
        }
        return @($result)
    } catch {
        return @('（日志暂时读取失败：' + $_.Exception.Message + '）')
    } finally {
        if ($fs) { $fs.Dispose() }
    }
}

# ---------------------------------------------------------------------------
#  端口与进程
# ---------------------------------------------------------------------------
function Get-PortState {
    try {
        $conns = @(Get-NetTCPConnection -LocalPort $script:Port -State Listen -ErrorAction Stop)
        if ($conns.Count -gt 0) {
            $owner = 0
            foreach ($c in $conns) {
                try {
                    if ([int]$c.OwningProcess -gt 0) {
                        $owner = [int]$c.OwningProcess
                        break
                    }
                } catch { }
            }
            return [pscustomobject]@{ Listening = $true; Pid = $owner }
        }
        return [pscustomobject]@{ Listening = $false; Pid = 0 }
    } catch {
        # Get-NetTCPConnection 不可用时退回 netstat。
    }

    try {
        $netstat = Join-Path $env:SystemRoot 'System32\netstat.exe'
        if (-not (Test-Path -LiteralPath $netstat)) { $netstat = 'netstat.exe' }
        $pattern = '^\s*TCP\s+\S+:' + $script:Port + '\s+\S+\s+LISTENING\s+(\d+)\s*$'
        $lines = @(& $netstat -ano 2>$null)
        foreach ($line in $lines) {
            if ([string]$line -match $pattern) {
                return [pscustomobject]@{ Listening = $true; Pid = [int]$Matches[1] }
            }
        }
    } catch { }

    return [pscustomobject]@{ Listening = $false; Pid = 0 }
}

function Test-PortListening {
    return [bool](Get-PortState).Listening
}

function Get-ProcessTable {
    try {
        $procs = @(Get-CimInstance -ClassName Win32_Process -ErrorAction Stop)
        return [pscustomobject]@{ Ok = $true; Processes = $procs; Error = $null }
    } catch {
        return [pscustomobject]@{ Ok = $false; Processes = @(); Error = $_.Exception.Message }
    }
}

function Get-ComfyProcessTargets {
    param([object]$Table)
    $map = @{}
    if ($null -eq $Table -or -not $Table.Ok) { return $map }

    foreach ($p in $Table.Processes) {
        try {
            $procId = [int]$p.ProcessId
            if ($procId -le 0 -or $procId -eq $PID) { continue }
            $name = [string]$p.Name
            $cmd  = [string]$p.CommandLine
            if ([string]::IsNullOrEmpty($cmd)) { continue }

            $kind = $null
            if ($name -ieq 'cmd.exe' -and $cmd -match 'run_nvidia_gpu|run_comfyui_visible') {
                $kind = 'cmd'
            } elseif ($name -match '^pythonw?\.exe$' -and $cmd -match 'ComfyUI[\\/]main\.py') {
                $kind = 'python'
            }

            if ($kind) {
                $map[$procId] = [pscustomobject]@{ Id = $procId; Kind = $kind; Cmd = $cmd }
            }
        } catch { }
    }
    return $map
}

function Stop-ComfyProcesses {
    $state = Get-PortState
    $table = Get-ProcessTable
    $targets = Get-ComfyProcessTargets -Table $table

    if ($state.Listening -and $state.Pid -gt 0 -and $state.Pid -ne $PID) {
        if (-not $targets.ContainsKey($state.Pid)) {
            $targets[$state.Pid] = [pscustomobject]@{ Id = $state.Pid; Kind = 'listener'; Cmd = '' }
        }
    }

    $killed = New-Object System.Collections.ArrayList
    $failed = New-Object System.Collections.ArrayList

    foreach ($target in @($targets.Values)) {
        if ($target.Id -eq $PID) { continue }
        try {
            if (-not (Get-Process -Id $target.Id -ErrorAction SilentlyContinue)) { continue }
            Stop-Process -Id $target.Id -Force -ErrorAction Stop
            [void]$killed.Add($target.Id)
        } catch {
            [void]$failed.Add(('pid {0}: {1}' -f $target.Id, $_.Exception.Message))
        }
    }

    if ($killed.Count -gt 0) { Start-Sleep -Milliseconds 300 }

    return [pscustomobject]@{
        WasListening = [bool]$state.Listening
        ListenerPid  = [int]$state.Pid
        Killed       = @($killed)
        Failed       = @($failed)
        CimOk        = [bool]$table.Ok
        CimError     = $table.Error
    }
}

function Wait-PortReleased {
    param([int]$TimeoutSec = 30)
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $TimeoutSec) {
        if (-not (Test-PortListening)) {
            return [pscustomobject]@{
                Released = $true
                Elapsed  = [math]::Round($sw.Elapsed.TotalSeconds, 1)
            }
        }
        Start-Sleep -Milliseconds 500
    }
    return [pscustomobject]@{
        Released = $false
        Elapsed  = [math]::Round($sw.Elapsed.TotalSeconds, 1)
    }
}

function Wait-ServiceReady {
    param(
        [int]$TimeoutSec = 300,
        [object]$CmdProcess = $null
    )
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $TimeoutSec) {
        $state = Get-PortState
        if ($state.Listening) {
            return [pscustomobject]@{
                Ready     = $true
                Exited    = $false
                ExitCode  = $null
                Listener  = $state.Pid
                Elapsed   = [math]::Round($sw.Elapsed.TotalSeconds, 1)
            }
        }
        if ($null -ne $CmdProcess) {
            try {
                $CmdProcess.Refresh()
                if ($CmdProcess.HasExited) {
                    $code = $null
                    try { $code = $CmdProcess.ExitCode } catch { }
                    return [pscustomobject]@{
                        Ready    = $false
                        Exited   = $true
                        ExitCode = $code
                        Listener = 0
                        Elapsed  = [math]::Round($sw.Elapsed.TotalSeconds, 1)
                    }
                }
            } catch { }
        }
        Start-Sleep -Seconds 1
    }
    return [pscustomobject]@{
        Ready    = $false
        Exited   = $false
        ExitCode = $null
        Listener = 0
        Elapsed  = [math]::Round($sw.Elapsed.TotalSeconds, 1)
    }
}

function Get-RunningMode {
    $table = Get-ProcessTable
    if (-not $table.Ok) { return 'unknown' }
    foreach ($p in $table.Processes) {
        try {
            $name = [string]$p.Name
            $cmd  = [string]$p.CommandLine
            if ($name -match '^pythonw?\.exe$' -and $cmd -match 'ComfyUI[\\/]main\.py') {
                if ($cmd -match '--lowvram') { return 'lowvram' }
                return 'normal'
            }
        } catch { }
    }
    return 'unknown'
}

# ---------------------------------------------------------------------------
#  模式与低显存副本
# ---------------------------------------------------------------------------
function Get-SavedMode {
    try {
        if (Test-Path -LiteralPath $script:ModeFile) {
            $v = [System.IO.File]::ReadAllText($script:ModeFile, [System.Text.Encoding]::ASCII).Trim()
            if ($v -eq 'lowvram') { return 'lowvram' }
            if ($v -eq 'normal') { return 'normal' }
        }
    } catch { }
    return 'normal'
}

function Set-SavedMode {
    param([string]$RunMode)
    if ($RunMode -ne 'lowvram') { $RunMode = 'normal' }
    try {
        Ensure-LogDir
        [System.IO.File]::WriteAllText($script:ModeFile, $RunMode, [System.Text.Encoding]::ASCII)
    } catch { }
}

function Ensure-LowVramBat {
    if (-not (Test-Path -LiteralPath $script:NormalBat)) {
        throw ('找不到原启动脚本：' + $script:NormalBat)
    }

    if (Test-Path -LiteralPath $script:LowVramBat) {
        try {
            $existing = [System.IO.File]::ReadAllText($script:LowVramBat, $script:Ansi)
            if ($existing -match '(?m)^[^\r\n]*python_embeded[^\r\n]*--lowvram') {
                return $script:LowVramBat
            }
        } catch { }
    }

    $content = [System.IO.File]::ReadAllText($script:NormalBat, $script:Ansi)
    $regex = New-Object System.Text.RegularExpressions.Regex('(?m)^([^\r\n]*python_embeded[^\r\n]*--reserve-vram 1\.5)(?![^\r\n]*--lowvram)')
    $updated = $regex.Replace($content, '$1 --lowvram', 1)

    if ($updated -eq $content -or $updated -notmatch '--lowvram') {
        throw '无法从 run_nvidia_gpu.bat 生成低显存副本：没有找到唯一的 python 启动行。'
    }

    [System.IO.File]::WriteAllText($script:LowVramBat, $updated, $script:Ansi)
    return $script:LowVramBat
}

# ---------------------------------------------------------------------------
#  服务操作
# ---------------------------------------------------------------------------
function Start-ServiceProcess {
    param([string]$RunMode)
    if ($RunMode -ne 'lowvram') { $RunMode = 'normal' }
    Ensure-LogDir

    $state = Get-PortState
    if ($state.Listening) {
        return [pscustomobject]@{
            Ok             = $true
            AlreadyRunning = $true
            ListenerPid    = $state.Pid
            Mode           = $RunMode
        }
    }

    $bat = $script:NormalBat
    if ($RunMode -eq 'lowvram') {
        $bat = Ensure-LowVramBat
    }
    if (-not (Test-Path -LiteralPath $bat)) {
        throw ('找不到启动脚本：' + $bat)
    }

    $kill = Stop-ComfyProcesses
    [void](Rotate-LogIfNeeded)

    $modeLabel = '普通模式'
    if ($RunMode -eq 'lowvram') { $modeLabel = '低显存模式（--lowvram）' }
    Add-ConsoleLog ('===== 控制台开始启动（' + $modeLabel + '）=====')

    # 先确认没有并发服务抢在清理后启动。
    $state2 = Get-PortState
    if ($state2.Listening) {
        return [pscustomobject]@{
            Ok             = $true
            AlreadyRunning = $true
            ListenerPid    = $state2.Pid
            Mode           = $RunMode
        }
    }

    $comspec = $env:ComSpec
    if ([string]::IsNullOrEmpty($comspec)) { $comspec = 'cmd.exe' }
    $argLine = '/c ""' + $bat + '" < nul >> "' + $script:LogPath + '" 2>&1"'

    try {
        $proc = Start-Process -FilePath $comspec -ArgumentList $argLine `
            -WorkingDirectory $script:MainDir -WindowStyle Hidden -PassThru -ErrorAction Stop
    } catch {
        Add-ConsoleLog ('启动失败：' + $_.Exception.Message)
        throw
    }

    return [pscustomobject]@{
        Ok             = $true
        AlreadyRunning = $false
        ListenerPid    = 0
        Mode           = $RunMode
        Bat            = $bat
        CmdProcess     = $proc
        ArgLine        = $argLine
        Kill           = $kill
    }
}

function Invoke-StopService {
    Ensure-LogDir
    $kill = Stop-ComfyProcesses
    $wait = Wait-PortReleased -TimeoutSec 30

    if ($kill.WasListening -or $kill.Killed.Count -gt 0) {
        Add-ConsoleLog ('停止服务：端口已释放=' + $wait.Released +
            '；清理进程=' + ($kill.Killed -join ',') +
            '；耗时=' + $wait.Elapsed + ' 秒')
    }

    return [pscustomobject]@{
        PortReleased = [bool]$wait.Released
        Elapsed      = $wait.Elapsed
        Kill         = $kill
        Wait         = $wait
    }
}

function Invoke-StartAndWait {
    param(
        [string]$RunMode,
        [int]$TimeoutSec = 300
    )
    $start = Start-ServiceProcess -RunMode $RunMode
    if ($start.AlreadyRunning) {
        return [pscustomobject]@{
            Ok             = $true
            AlreadyRunning = $true
            Start          = $start
            Wait           = $null
        }
    }

    $wait = Wait-ServiceReady -TimeoutSec $TimeoutSec -CmdProcess $start.CmdProcess
    if ($wait.Ready) {
        Add-ConsoleLog ('服务已就绪：' + $script:Url + '（pid ' + $wait.Listener + '，耗时 ' + $wait.Elapsed + ' 秒）')
    } elseif ($wait.Exited) {
        Add-ConsoleLog ('启动进程已退出（退出码 ' + $wait.ExitCode + '），端口未就绪。')
    } else {
        Add-ConsoleLog ('等待 ' + $TimeoutSec + ' 秒后端口仍未就绪。')
    }

    return [pscustomobject]@{
        Ok             = [bool]$wait.Ready
        AlreadyRunning = $false
        Start          = $start
        Wait           = $wait
    }
}

function Write-StatusReport {
    $state = Get-PortState
    $savedMode = Get-SavedMode

    Write-Host ''
    Write-Host '=== ComfyUI 控制台状态 ==='
    if ($state.Listening) {
        Write-Host ('服务: 运行中 (pid ' + $state.Pid + ')')
        Write-Host ('mode=' + (Get-RunningMode))
    } else {
        Write-Host '服务: 未启动'
        Write-Host 'mode=stopped'
    }
    Write-Host ('port8188=' + [bool]$state.Listening)
    Write-Host ('pid=' + $state.Pid)
    Write-Host ('savedmode=' + $savedMode)
    Write-Host ('url=' + $script:Url)
    Write-Host ('output=' + $script:OutputDir)
    Write-Host ('log=' + $script:LogPath)
    Write-Host ''
}

function Write-FailureHint {
    param([string]$Reason)
    Write-Host ''
    Write-Host ('[失败] ' + $Reason)
    Write-Host ('  日志文件：' + $script:LogPath)
    Write-Host '  下一步：用记事本打开上面的日志，重点看最后 30 行报错；'
    Write-Host '          排除后重新执行 -Action start（或点界面【启动服务】）。'
    Write-Host '          若是显存不足/大模型，切换低显存模式再试。'
    Write-Host ''
}

# ---------------------------------------------------------------------------
#  命令行入口
# ---------------------------------------------------------------------------
function Get-RequestedMode {
    if (-not [string]::IsNullOrWhiteSpace($Mode)) {
        if ($Mode -eq 'lowvram') { return 'lowvram' }
        return 'normal'
    }
    return Get-SavedMode
}

function Invoke-CliStart {
    param([string]$RunMode)

    Write-Host ''
    Write-Host '=== ComfyUI 控制台 ==='
    $label = '普通模式'
    if ($RunMode -eq 'lowvram') { $label = '低显存模式（--lowvram）' }
    Write-Host ('启动服务（' + $label + '），最长等待 300 秒...')

    try {
        $result = Invoke-StartAndWait -RunMode $RunMode -TimeoutSec 300
    } catch {
        Write-Host ''
        Write-Host ('[失败] 启动时出错：' + $_.Exception.Message)
        Write-Host ('  日志文件：' + $script:LogPath)
        Write-Host '  下一步：确认启动脚本路径存在、没有被安全软件拦截，再重试。'
        return 1
    }

    if ($result.AlreadyRunning) {
        Write-Host '服务已在运行，本次不重复启动。'
        Write-Host ('port8188=True')
        Write-Host ('pid=' + $result.Start.ListenerPid)
        return 0
    }

    if ($result.Ok) {
        Write-Host ('服务已就绪，耗时 ' + $result.Wait.Elapsed + ' 秒。')
        Write-Host 'port8188=True'
        Write-Host ('pid=' + $result.Wait.Listener)
        Write-Host ('url=' + $script:Url)
        Write-Host ('log=' + $script:LogPath)
        return 0
    }

    if ($result.Wait.Exited) {
        Write-FailureHint ('启动进程提前退出（退出码 ' + $result.Wait.ExitCode + '），端口 8188 未就绪。')
    } else {
        Write-FailureHint '等待 300 秒后端口 8188 仍未就绪。'
    }
    Write-Host 'port8188=False'
    return 1
}

function Invoke-CliStop {
    Write-Host ''
    Write-Host '=== ComfyUI 控制台 ==='
    Write-Host '正在停止服务，最多等待 30 秒...'
    try {
        $result = Invoke-StopService
    } catch {
        Write-Host ('[失败] 停止时出错：' + $_.Exception.Message)
        Write-Host '  下一步：在任务管理器结束 python.exe / cmd.exe 后重试。'
        return 1
    }

    Write-Host ('port8188=' + [bool](Test-PortListening))
    if ($result.PortReleased) {
        Write-Host ('result=stopped (耗时 ' + $result.Elapsed + ' 秒)')
        if ($result.Kill.Killed.Count -gt 0) {
            Write-Host ('killed=' + ($result.Kill.Killed -join ','))
        }
        if (-not $result.Kill.CimOk) {
            Write-Host ('[提示] 无法读取完整进程列表，仅按端口清理：' + $result.Kill.CimError)
        }
        return 0
    }

    Write-FailureHint '停止后 30 秒内端口 8188 仍未释放。'
    Write-Host '下一步：以管理员身份打开任务管理器，结束 python.exe / cmd.exe，再重试；仍不行则重启电脑。'
    return 1
}

function Invoke-CliRestart {
    param([string]$RunMode)
    $code = Invoke-CliStop
    if ($code -ne 0) { return $code }
    return (Invoke-CliStart -RunMode $RunMode)
}

function Open-ComfyWeb {
    $state = Get-PortState
    if (-not $state.Listening) {
        Write-Host '[提示] 服务未启动，无法打开网页。请先启动服务。'
        return 1
    }
    try {
        Start-Process $script:Url -ErrorAction Stop
        Write-Host ('已打开：' + $script:Url)
        return 0
    } catch {
        Write-Host ('[失败] 打开浏览器失败：' + $_.Exception.Message)
        Write-Host ('下一步：手动在浏览器输入 ' + $script:Url)
        return 1
    }
}

function Open-ComfyLog {
    Ensure-LogDir
    if (-not (Test-Path -LiteralPath $script:LogPath)) {
        try {
            [System.IO.File]::WriteAllText($script:LogPath, '', $script:Ansi)
        } catch {
            Write-Host ('[失败] 无法创建日志文件：' + $_.Exception.Message)
            return 1
        }
    }
    try {
        Start-Process -FilePath 'notepad.exe' -ArgumentList ('"' + $script:LogPath + '"') -ErrorAction Stop
        Write-Host ('已用记事本打开：' + $script:LogPath)
        return 0
    } catch {
        Write-Host ('[失败] 打开记事本失败：' + $_.Exception.Message)
        Write-Host ('下一步：手动打开 ' + $script:LogPath)
        return 1
    }
}

# ===========================================================================
#  WPF UI 层（方案 B：PowerShell 5.1 + XAML，零第三方依赖）
#  说明：后台服务逻辑（原 48–727 行）保持原样；本段只负责界面、交互与安全确认。
# ===========================================================================

$script:UiMutex = $null
$script:UiWindow = $null
$script:UiTimer = $null
$script:UiState = 'Idle'
$script:UiTickCount = 0
$script:UiDeadline = $null
$script:UiStartedAt = $null
$script:UiCmdProcess = $null
$script:UiRestartAfterStop = $false
$script:UiPendingMode = 'normal'
$script:UiLogPaused = $false
$script:UiLastLogText = ''
$script:UiSuppressModeSave = $false
$script:UiExternalFlag = $false
$script:UiQueueInfo = [pscustomobject]@{ Ok = $false; Running = 0; Pending = 0; Error = '尚未查询' }
$script:UiVramText = '查询中…'
$script:UiStylePrimary = $null
$script:UiStyleSecondary = $null
$script:UiStyleDanger = $null
$script:UiStyleWarning = $null
$script:UiBrushGreen = $null
$script:UiBrushRed = $null
$script:UiBrushOrange = $null
$script:UiBrushBlue = $null
$script:UiBrushMuted = $null
$script:UiBrushRunPill = $null
$script:UiBrushStopPill = $null
$script:UiBrushWarnPill = $null
$script:UiBrushRunPillBorder = $null
$script:UiBrushStopPillBorder = $null
$script:UiBrushWarnPillBorder = $null
$script:UiBrushInfo = $null
$script:UiBrushWarn = $null
$script:UiBrushError = $null
$script:UiBrushControl = $null
$script:UiBrushNormal = $null

# ---------------------------------------------------------------------------
#  Win32 / .NET interop（DPI、暗色标题栏、单实例激活）
# ---------------------------------------------------------------------------
function Initialize-UiNative {
    if (-not ([System.Management.Automation.PSTypeName]'ComfyUiNative').Type) {
        Add-Type @'
using System;
using System.Text;
using System.Runtime.InteropServices;
public static class ComfyUiNative {
    [DllImport("shcore.dll")] public static extern int SetProcessDpiAwareness(int value);
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindow(string lpClassName, string lpWindowName);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hwnd, int nCmdShow);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern void SwitchToThisWindow(IntPtr hwnd, bool altTab);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hwnd);
}
'@
    }
    try {
        [void][ComfyUiNative]::SetProcessDpiAwareness(2)
    } catch {
        try { [void][ComfyUiNative]::SetProcessDPIAware() } catch { }
    }
}

function Enter-SingleInstance {
    $createdNew = $false
    try {
        $mutex = [System.Threading.Mutex]::new($true, 'Local\ComfyUI_Console_Launcher_8188', [ref]$createdNew)
    } catch {
        return $true
    }
    if ($createdNew) {
        $script:UiMutex = $mutex
        return $true
    }
    try { $mutex.Dispose() } catch { }

    # 第二实例：不加载 WPF/Emit C#，直接让已有窗口激活后退出。
    for ($i = 0; $i -lt 15; $i++) {
        try {
            Add-Type -AssemblyName Microsoft.VisualBasic -ErrorAction Stop
            [void][Microsoft.VisualBasic.Interaction]::AppActivate('ComfyUI 控制台')
            return $false
        } catch {
            Start-Sleep -Milliseconds 200
        }
    }
    return $false
}

function Set-DarkTitleBar {
    try {
        $helper = New-Object System.Windows.Interop.WindowInteropHelper($script:UiWindow)
        $h = $helper.Handle
        $value = 1
        $rc = [ComfyUiNative]::DwmSetWindowAttribute($h, 20, [ref]$value, 4)
        if ($rc -ne 0) {
            [void][ComfyUiNative]::DwmSetWindowAttribute($h, 19, [ref]$value, 4)
        }
    } catch { }
}

# ---------------------------------------------------------------------------
#  WPF 资源/转换
# ---------------------------------------------------------------------------
function Get-UiBrush {
    param([string]$Hex)
    try {
        $converter = New-Object System.Windows.Media.BrushConverter
        $brush = $converter.ConvertFromString($Hex)
        try { $brush.Freeze() } catch { }
        return $brush
    } catch {
        return [System.Windows.Media.Brushes]::Transparent
    }
}

function Initialize-UiVisuals {
    $script:UiBrushGreen         = Get-UiBrush '#22C55E'
    $script:UiBrushRed           = Get-UiBrush '#EF4444'
    $script:UiBrushOrange        = Get-UiBrush '#F59E0B'
    $script:UiBrushBlue          = Get-UiBrush '#3B82F6'
    $script:UiBrushMuted         = Get-UiBrush '#9CA3AF'
    $script:UiBrushRunPill       = Get-UiBrush '#12261B'
    $script:UiBrushStopPill      = Get-UiBrush '#2B1D22'
    $script:UiBrushWarnPill      = Get-UiBrush '#352713'
    $script:UiBrushRunPillBorder = Get-UiBrush '#1F4D2E'
    $script:UiBrushStopPillBorder = Get-UiBrush '#4A2930'
    $script:UiBrushWarnPillBorder = Get-UiBrush '#7A5A18'
    $script:UiBrushInfo          = Get-UiBrush '#D1D5DB'
    $script:UiBrushWarn          = Get-UiBrush '#F59E0B'
    $script:UiBrushError         = Get-UiBrush '#F87171'
    $script:UiBrushControl       = Get-UiBrush '#60A5FA'
    $script:UiBrushNormal        = Get-UiBrush '#B8BEC9'

    $script:UiStylePrimary   = $script:UiWindow.FindResource('PrimaryButton')
    $script:UiStyleSecondary = $script:UiWindow.FindResource('SecondaryButton')
    $script:UiStyleDanger    = $script:UiWindow.FindResource('DangerButton')
    $script:UiStyleWarning   = $script:UiWindow.FindResource('WarningButton')
}

# ---------------------------------------------------------------------------
#  运行数据查询（均为本地短查询；长等待全部交给 DispatcherTimer）
# ---------------------------------------------------------------------------
function Get-ComfyQueueInfo {
    try {
        $q = Invoke-RestMethod -Uri ($script:Url + '/queue') -TimeoutSec 1 -UseBasicParsing -ErrorAction Stop
        return [pscustomobject]@{
            Ok      = $true
            Running = @($q.queue_running).Count
            Pending = @($q.queue_pending).Count
            Error   = $null
        }
    } catch {
        return [pscustomobject]@{
            Ok      = $false
            Running = 0
            Pending = 0
            Error   = $_.Exception.Message
        }
    }
}

function Get-ComfyServiceOrigin {
    $state = Get-PortState
    if (-not $state.Listening) { return 'none' }
    try {
        $proc = Get-CimInstance -ClassName Win32_Process -Filter ('ProcessId=' + $state.Pid) -ErrorAction Stop
        if ($null -eq $proc) { return 'unknown' }
        if ($proc.ParentProcessId -gt 0) {
            $parent = Get-CimInstance -ClassName Win32_Process -Filter ('ProcessId=' + $proc.ParentProcessId) -ErrorAction SilentlyContinue
            if ($null -ne $parent -and $parent.Name -ieq 'cmd.exe' -and
                [string]$parent.CommandLine -match 'run_nvidia_gpu' -and
                [string]$parent.CommandLine -match 'comfyui_console\.log') {
                return 'managed'
            }
        }
        return 'external'
    } catch {
        return 'unknown'
    }
}

function Test-LogStale {
    param([int]$Seconds = 120)
    try {
        if (-not (Test-Path -LiteralPath $script:LogPath)) { return $true }
        $age = ([datetime]::Now - (Get-Item -LiteralPath $script:LogPath).LastWriteTime).TotalSeconds
        return ($age -gt $Seconds)
    } catch {
        return $true
    }
}

# ---------------------------------------------------------------------------
#  深色 WPF 对话框（确认/信息/错误）
# ---------------------------------------------------------------------------
function Show-UiDialog {
    param(
        [string]$Title,
        [string]$Message,
        [string]$OkText = '知道了',
        [string]$CancelText = '',
        [bool]$Danger = $false
    )

    $xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="ComfyUI 控制台 - 提示"
        Width="500" SizeToContent="Height"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Microsoft YaHei UI" FontSize="13" UseLayoutRounding="True"
        SnapsToDevicePixels="True" TextOptions.TextFormattingMode="Display">
    <Window.Resources>
        <Style x:Key="DlgBase" TargetType="{x:Type Button}">
            <Setter Property="Foreground" Value="#F3F4F6"/>
            <Setter Property="Background" Value="#262B34"/>
            <Setter Property="BorderBrush" Value="#3A4150"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="Padding" Value="16,9"/>
            <Setter Property="FontSize" Value="13"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="{x:Type Button}">
                        <Border x:Name="Bd" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="8" Padding="{TemplateBinding Padding}">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Bd" Property="Opacity" Value="0.86"/></Trigger>
                            <Trigger Property="IsPressed" Value="True"><Setter TargetName="Bd" Property="Opacity" Value="0.72"/></Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
        <Style x:Key="DlgPrimary" TargetType="{x:Type Button}" BasedOn="{StaticResource DlgBase}">
            <Setter Property="Background" Value="#3B82F6"/>
            <Setter Property="BorderBrush" Value="#3B82F6"/>
            <Setter Property="Foreground" Value="White"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
        </Style>
        <Style x:Key="DlgDanger" TargetType="{x:Type Button}" BasedOn="{StaticResource DlgBase}">
            <Setter Property="Background" Value="#EF4444"/>
            <Setter Property="BorderBrush" Value="#EF4444"/>
            <Setter Property="Foreground" Value="White"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
        </Style>
    </Window.Resources>
    <Border Background="#1F232B" BorderBrush="#2E3440" BorderThickness="1" CornerRadius="14" Padding="24">
        <Border.Effect>
            <DropShadowEffect BlurRadius="24" ShadowDepth="0" Opacity="0.55"/>
        </Border.Effect>
        <StackPanel>
            <StackPanel Orientation="Horizontal">
                <Border Width="30" Height="30" CornerRadius="9" Background="#3B82F6" VerticalAlignment="Center">
                    <TextBlock x:Name="DlgIcon" Text="!" FontWeight="Bold" FontSize="16" Foreground="White" HorizontalAlignment="Center" VerticalAlignment="Center"/>
                </Border>
                <TextBlock x:Name="DlgTitle" Text="提示" FontSize="18" FontWeight="SemiBold" Foreground="#F3F4F6" Margin="12,0,0,0" VerticalAlignment="Center"/>
            </StackPanel>
            <TextBlock x:Name="DlgMessage" Text="" TextWrapping="Wrap" Foreground="#B8BEC9" FontSize="13" LineHeight="22" Margin="0,18,0,24"/>
            <StackPanel Orientation="Horizontal" HorizontalAlignment="Right">
                <Button x:Name="DlgCancel" Content="取消" Style="{StaticResource DlgBase}" Margin="0,0,10,0" Visibility="Collapsed" IsCancel="True"/>
                <Button x:Name="DlgOk" Content="知道了" Style="{StaticResource DlgPrimary}" IsDefault="True"/>
            </StackPanel>
        </StackPanel>
    </Border>
</Window>
'@

    try {
        $dialog = [System.Windows.Markup.XamlReader]::Parse($xaml)
        $dialog.Owner = $script:UiWindow
        $dialog.FindName('DlgTitle').Text = $Title
        $dialog.FindName('DlgMessage').Text = $Message
        $ok = $dialog.FindName('DlgOk')
        $cancel = $dialog.FindName('DlgCancel')
        $ok.Content = $OkText
        if ($Danger) {
            $ok.Style = $dialog.FindResource('DlgDanger')
            $dialog.FindName('DlgIcon').Background = Get-UiBrush '#EF4444'
            $dialog.FindName('DlgIcon').Text = '!'
        }
        if ([string]::IsNullOrWhiteSpace($CancelText)) {
            $cancel.Visibility = [System.Windows.Visibility]::Collapsed
        } else {
            $cancel.Content = $CancelText
            $cancel.Visibility = [System.Windows.Visibility]::Visible
        }

        $script:UiDialogResult = $false
        $ok.Add_Click({
            $script:UiDialogResult = $true
            try { $dialog.Close() } catch { }
        })
        $cancel.Add_Click({
            $script:UiDialogResult = $false
            try { $dialog.Close() } catch { }
        })
        [void]$dialog.ShowDialog()
        return [bool]$script:UiDialogResult
    } catch {
        # 极端情况下回退到系统消息框，保证错误可见。
        try { Add-ConsoleLog ('WPF 对话框创建失败：' + $_.Exception.Message) } catch { }
        try {
            Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
            $buttons = [System.Windows.Forms.MessageBoxButtons]::OK
            if (-not [string]::IsNullOrWhiteSpace($CancelText)) { $buttons = [System.Windows.Forms.MessageBoxButtons]::OKCancel }
            $res = [System.Windows.Forms.MessageBox]::Show($Message, $Title, $buttons, [System.Windows.Forms.MessageBoxIcon]::Warning)
            return ($res -eq [System.Windows.Forms.DialogResult]::OK)
        } catch {
            return $false
        }
    }
}

function Show-UiInfo {
    param([string]$Message, [string]$Title = 'ComfyUI 控制台')
    [void](Show-UiDialog -Title $Title -Message $Message -OkText '知道了')
}

function Show-UiError {
    param([string]$Message, [string]$Title = 'ComfyUI 控制台')
    [void](Show-UiDialog -Title $Title -Message $Message -OkText '知道了' -Danger $true)
}

# ---------------------------------------------------------------------------
#  界面刷新
# ---------------------------------------------------------------------------
function Get-SelectedWpfMode {
    if ($script:UiModeCombo -and $script:UiModeCombo.SelectedIndex -eq 1) { return 'lowvram' }
    return 'normal'
}

function Update-WpfVram {
    $text = Get-VramText
    $script:UiVramText = $text
    $m = [regex]::Match($text, '(\d+)\s*MiB\s*/\s*(\d+)\s*MiB')
    if ($m.Success) {
        $used = [double]$m.Groups[1].Value
        $total = [double]$m.Groups[2].Value
        $usedGb = [math]::Round($used / 1024, 1)
        $totalGb = [math]::Round($total / 1024, 1)
        $percent = 0
        if ($total -gt 0) { $percent = [math]::Min(100, [math]::Round($used / $total * 100, 1)) }
        $script:UiVramValue.Text = ('{0} / {1} GB' -f $usedGb, $totalGb)
        $script:UiVramSub.Text = ('已用 {0}% · 共 {1} GB' -f $percent, $totalGb)
        $script:UiVramBar.Value = $percent
    } else {
        $script:UiVramValue.Text = '不可用'
        $script:UiVramSub.Text = 'nvidia-smi 查询失败'
        $script:UiVramBar.Value = 0
    }
}

function Update-WpfQueue {
    $state = Get-PortState
    if (-not $state.Listening) {
        $script:UiQueueInfo = [pscustomobject]@{ Ok = $false; Running = 0; Pending = 0; Error = '服务未启动' }
        $script:UiQueueValue.Text = '未运行'
        $script:UiQueueValue.Foreground = $script:UiBrushMuted
        return
    }
    $q = Get-ComfyQueueInfo
    $script:UiQueueInfo = $q
    if (-not $q.Ok) {
        $script:UiQueueValue.Text = '队列不可用'
        $script:UiQueueValue.Foreground = $script:UiBrushMuted
        return
    }
    $script:UiQueueValue.Text = ('运行 {0} · 排队 {1}' -f $q.Running, $q.Pending)
    if (($q.Running + $q.Pending) -gt 0) {
        $script:UiQueueValue.Foreground = $script:UiBrushOrange
    } else {
        $script:UiQueueValue.Foreground = $script:UiBrushGreen
    }
}

function Get-LogLineBrush {
    param([string]$Line)
    if ($Line -match '\[(ERROR|FTL|CRITICAL)\]|\bERROR\b') { return $script:UiBrushError }
    if ($Line -match '\[WARNING\]|\bWARN(ING)?\b') { return $script:UiBrushWarn }
    if ($Line -match '\[控制台') { return $script:UiBrushControl }
    if ($Line -match '\[(INFO|DONE|START)\]') { return $script:UiBrushInfo }
    return $script:UiBrushNormal
}

function Update-WpfLog {
    if ($script:UiLogPaused) { return }
    $tail = @(Get-LogTail -LineCount 28)
    if ($tail.Count -eq 0) {
        $tail = @('（暂无日志。启动服务后，这里每 3 秒显示 logs\comfyui_console.log 的最后 28 行）')
    }
    $script:UiLastLogText = ($tail -join "`r`n")
    $doc = $script:UiLogBox.Document
    $doc.Blocks.Clear()
    foreach ($line in $tail) {
        $para = New-Object System.Windows.Documents.Paragraph
        $para.Margin = New-Object System.Windows.Thickness(0)
        $para.LineHeight = 19
        $run = New-Object System.Windows.Documents.Run([string]$line)
        $run.Foreground = Get-LogLineBrush -Line ([string]$line)
        $para.Inlines.Add($run)
        [void]$doc.Blocks.Add($para)
    }
    $script:UiLogCount.Text = ('最后 {0} 行' -f $tail.Count)
    if (-not $script:UiLogPaused) {
        $script:UiLogBox.ScrollToEnd()
    }
}

function Update-WpfExternalBanner {
    $state = Get-PortState
    if (-not $state.Listening) {
        $script:UiExternalFlag = $false
        $script:UiExternalBanner.Visibility = [System.Windows.Visibility]::Collapsed
        return
    }
    $origin = Get-ComfyServiceOrigin
    $external = $false
    if ($origin -eq 'external') {
        $external = $true
    } elseif ($origin -eq 'unknown' -and (Test-LogStale -Seconds 120)) {
        $external = $true
    }
    $script:UiExternalFlag = $external
    if ($external) {
        $script:UiExternalBannerText.Text = '当前由旧入口启动，实时日志不可见，点「重启」即可接管'
        $script:UiExternalBanner.Visibility = [System.Windows.Visibility]::Visible
    } else {
        $script:UiExternalBanner.Visibility = [System.Windows.Visibility]::Collapsed
    }
}

function Update-WpfStatus {
    $state = Get-PortState
    $busy = ($script:UiState -eq 'Starting' -or $script:UiState -eq 'Stopping' -or $script:UiState -eq 'QueueCheck')

    if ($script:UiState -eq 'Starting') {
        $script:UiStatusGlyph.Text = '◌'
        $script:UiStatusText.Text = '启动中'
        $script:UiStatusGlyph.Foreground = $script:UiBrushOrange
        $script:UiStatusText.Foreground = $script:UiBrushOrange
        $script:UiStatusPill.Background = $script:UiBrushWarnPill
        $script:UiStatusPill.BorderBrush = $script:UiBrushWarnPillBorder
    } elseif ($script:UiState -eq 'Stopping') {
        $script:UiStatusGlyph.Text = '◌'
        $script:UiStatusText.Text = '停止中'
        $script:UiStatusGlyph.Foreground = $script:UiBrushOrange
        $script:UiStatusText.Foreground = $script:UiBrushOrange
        $script:UiStatusPill.Background = $script:UiBrushWarnPill
        $script:UiStatusPill.BorderBrush = $script:UiBrushWarnPillBorder
    } elseif ($script:UiState -eq 'QueueCheck') {
        $script:UiStatusGlyph.Text = '◌'
        $script:UiStatusText.Text = '检查队列'
        $script:UiStatusGlyph.Foreground = $script:UiBrushOrange
        $script:UiStatusText.Foreground = $script:UiBrushOrange
        $script:UiStatusPill.Background = $script:UiBrushWarnPill
        $script:UiStatusPill.BorderBrush = $script:UiBrushWarnPillBorder
    } elseif ($state.Listening) {
        $script:UiStatusGlyph.Text = '●'
        $script:UiStatusText.Text = '运行中'
        $script:UiStatusGlyph.Foreground = $script:UiBrushGreen
        $script:UiStatusText.Foreground = $script:UiBrushGreen
        $script:UiStatusPill.Background = $script:UiBrushRunPill
        $script:UiStatusPill.BorderBrush = $script:UiBrushRunPillBorder
        $script:UiStatusPill.ToolTip = 'python pid ' + $state.Pid
    } else {
        $script:UiStatusGlyph.Text = '○'
        $script:UiStatusText.Text = '未启动'
        $script:UiStatusGlyph.Foreground = $script:UiBrushRed
        $script:UiStatusText.Foreground = $script:UiBrushRed
        $script:UiStatusPill.Background = $script:UiBrushStopPill
        $script:UiStatusPill.BorderBrush = $script:UiBrushStopPillBorder
        $script:UiStatusPill.ToolTip = $null
    }

    $script:UiBtnStart.IsEnabled   = (-not $busy) -and (-not $state.Listening)
    $script:UiBtnStop.IsEnabled    = (-not $busy) -and $state.Listening
    $script:UiBtnRestart.IsEnabled = (-not $busy) -and $state.Listening
    $script:UiBtnOpenWeb.IsEnabled = (-not $busy) -and $state.Listening
    $script:UiBtnLog.IsEnabled     = $true
    $script:UiModeCombo.IsEnabled  = -not $busy

    if ((-not $busy) -and (-not $state.Listening)) {
        $script:UiBtnStart.Style = $script:UiStylePrimary
        $script:UiBtnOpenWeb.Style = $script:UiStyleSecondary
    } elseif ((-not $busy) -and $state.Listening) {
        $script:UiBtnStart.Style = $script:UiStyleSecondary
        $script:UiBtnOpenWeb.Style = $script:UiStylePrimary
    } else {
        $script:UiBtnStart.Style = $script:UiStyleSecondary
        $script:UiBtnOpenWeb.Style = $script:UiStyleSecondary
    }
    $script:UiBtnStop.Style = $script:UiStyleDanger
    $script:UiBtnRestart.Style = $script:UiStyleSecondary
    $script:UiBtnLog.Style = $script:UiStyleSecondary

    if ($busy) {
        $script:UiBusyBar.Visibility = [System.Windows.Visibility]::Visible
        $script:UiBusyText.Visibility = [System.Windows.Visibility]::Visible
        if ($script:UiState -eq 'QueueCheck') {
            $script:UiBusyText.Text = '正在检查 ComfyUI 队列…'
        } elseif ($script:UiStartedAt) {
            $elapsed = [int]([datetime]::Now - $script:UiStartedAt).TotalSeconds
            if ($script:UiState -eq 'Starting') {
                $script:UiBusyText.Text = ('启动中 · 已等待 {0} 秒' -f $elapsed)
            } else {
                $script:UiBusyText.Text = ('停止中 · 已等待 {0} 秒' -f $elapsed)
            }
        } else {
            $script:UiBusyText.Text = '处理中…'
        }
    } else {
        $script:UiBusyBar.Visibility = [System.Windows.Visibility]::Collapsed
        $script:UiBusyText.Visibility = [System.Windows.Visibility]::Collapsed
    }
}

function Update-WpfAll {
    Update-WpfVram
    Update-WpfQueue
    Update-WpfExternalBanner
    Update-WpfLog
    Update-WpfStatus
}

# ---------------------------------------------------------------------------
#  启动/停止/重启（复用后台函数；等待由 DispatcherTimer 完成）
# ---------------------------------------------------------------------------
function Complete-WpfStart {
    $script:UiState = 'Idle'
    $script:UiCmdProcess = $null
    $script:UiDeadline = $null
    $script:UiStartedAt = $null
    Update-WpfAll
}

function Fail-WpfStart {
    param([string]$Reason)
    $script:UiState = 'Idle'
    $script:UiCmdProcess = $null
    $script:UiDeadline = $null
    $script:UiStartedAt = $null
    Update-WpfAll
    $detail = '请点【看日志】查看：' + $script:LogPath + "`r`n`r`n"
    if ($Reason -eq 'timeout') {
        $detail += '启动已等待 300 秒，端口 8188 仍未就绪。' + "`r`n`r`n"
        $detail += '重点看日志最后 28 行的报错（常见：模型/节点加载失败、显存不足、端口或路径被占用）。' + "`r`n`r`n"
        $detail += '下一步：排除问题后重新点【启动服务】；如果是大模型/显存不足，切换低显存模式重试。'
    } elseif ($Reason.StartsWith('error:')) {
        $detail += '启动时出现错误：' + $Reason.Substring(6) + "`r`n`r`n"
        $detail += '下一步：确认 main\run_nvidia_gpu.bat 存在且可访问、未被安全软件拦截，再重试。'
    } else {
        $detail += '启动进程提前退出了，端口 8188 未就绪。' + "`r`n`r`n"
        $detail += '重点看日志最后 28 行（常见：启动脚本路径异常、安全软件拦截、依赖/模型报错）。' + "`r`n`r`n"
        $detail += '下一步：排除问题后重新点【启动服务】。'
    }
    Show-UiError -Title 'ComfyUI 启动未完成' -Message $detail
}

function Begin-WpfStart {
    param([string]$RunMode)
    if ($script:UiState -ne 'Idle') { return }

    $state = Get-PortState
    if ($state.Listening) {
        Show-UiInfo -Title 'ComfyUI 控制台' -Message ('ComfyUI 已在运行（pid ' + $state.Pid + '），本次不重复启动。' + "`r`n`r`n" + '直接点【打开网页】即可。')
        Update-WpfStatus
        return
    }

    $script:UiState = 'Starting'
    $script:UiStartedAt = [datetime]::Now
    $script:UiDeadline = $script:UiStartedAt.AddSeconds(300)
    $script:UiCmdProcess = $null
    $script:UiRestartAfterStop = $false
    Update-WpfStatus
    Update-WpfLog

    try {
        $result = Start-ServiceProcess -RunMode $RunMode
    } catch {
        Fail-WpfStart -Reason ('error: ' + $_.Exception.Message)
        return
    }

    if ($result.AlreadyRunning) {
        $script:UiState = 'Idle'
        $script:UiStartedAt = $null
        $script:UiDeadline = $null
        Show-UiInfo -Title 'ComfyUI 控制台' -Message ('ComfyUI 已在运行（pid ' + $result.ListenerPid + '），本次不重复启动。')
        Update-WpfStatus
        return
    }

    $script:UiCmdProcess = $result.CmdProcess
    Update-WpfStatus
    Update-WpfLog
}

function Begin-WpfStop {
    param([bool]$ThenStart = $false)
    $script:UiState = 'Stopping'
    $script:UiRestartAfterStop = $ThenStart
    $script:UiPendingMode = Get-SelectedWpfMode
    $script:UiStartedAt = [datetime]::Now
    $script:UiDeadline = [datetime]::Now.AddSeconds(30)
    Update-WpfStatus

    try {
        $kill = Stop-ComfyProcesses
        if ($kill.Killed.Count -gt 0) {
            Add-ConsoleLog ('界面停止服务：清理进程=' + ($kill.Killed -join ','))
        }
    } catch { }

    if (-not (Get-PortState).Listening) {
        Complete-WpfStop
    }
}

function Complete-WpfStop {
    if ($script:UiRestartAfterStop) {
        $nextMode = $script:UiPendingMode
        $script:UiRestartAfterStop = $false
        $script:UiState = 'Idle'
        $script:UiStartedAt = $null
        Update-WpfStatus
        Begin-WpfStart -RunMode $nextMode
        return
    }
    $script:UiState = 'Idle'
    $script:UiStartedAt = $null
    $script:UiDeadline = $null
    Update-WpfAll
}

function Fail-WpfStop {
    $script:UiState = 'Idle'
    $script:UiRestartAfterStop = $false
    $script:UiStartedAt = $null
    $script:UiDeadline = $null
    Update-WpfAll
    Show-UiError -Title 'ComfyUI 停止未完成' -Message (
        '停止服务后 30 秒内端口 8188 仍未释放。' + "`r`n`r`n" +
        '请打开任务管理器，结束 python.exe / cmd.exe 后重试；仍不行则重启电脑。' + "`r`n`r`n" +
        '日志：' + $script:LogPath
    )
}

function Request-WpfStop {
    param([bool]$ThenStart = $false)
    if ($script:UiState -ne 'Idle') { return }
    $state = Get-PortState
    if (-not $state.Listening) {
        if ($ThenStart) { Begin-WpfStart -RunMode (Get-SelectedWpfMode) }
        return
    }

    $script:UiState = 'QueueCheck'
    $script:UiStartedAt = $null
    Update-WpfStatus

    $queue = Get-ComfyQueueInfo
    $script:UiQueueInfo = $queue
    $actionText = '停止'
    if ($ThenStart) { $actionText = '重启' }

    $confirmed = $true
    if ($queue.Ok -and (($queue.Running + $queue.Pending) -gt 0)) {
        $msg = 'ComfyUI 当前有任务：运行 ' + $queue.Running + ' 项，排队 ' + $queue.Pending + ' 项。' + "`r`n`r`n" +
               ('继续执行【' + $actionText + '】会中断正在出图/排队的任务，确定继续吗？')
        $confirmed = Show-UiDialog -Title '当前有任务在运行' -Message $msg -OkText ('仍然' + $actionText) -CancelText '取消' -Danger $true
    } elseif (-not $queue.Ok) {
        $msg = '无法读取 ComfyUI 队列状态：' + $queue.Error + "`r`n`r`n" +
               ('继续执行【' + $actionText + '】可能中断正在运行的任务，确定继续吗？')
        $confirmed = Show-UiDialog -Title '无法确认队列状态' -Message $msg -OkText ('仍然' + $actionText) -CancelText '取消' -Danger $true
    }

    if (-not $confirmed) {
        $script:UiState = 'Idle'
        Update-WpfAll
        return
    }
    Begin-WpfStop -ThenStart $ThenStart
}

function Invoke-WpfTick {
    try {
        $script:UiTickCount++
        $now = [datetime]::Now

        if (($script:UiTickCount % 3) -eq 1) {
            Update-WpfVram
            Update-WpfQueue
            Update-WpfLog
        }
        if (($script:UiTickCount % 5) -eq 1) {
            Update-WpfExternalBanner
        }

        if ($script:UiState -eq 'Starting') {
            $state = Get-PortState
            if ($state.Listening) {
                Complete-WpfStart
            } else {
                $exited = $false
                $exitCode = $null
                if ($script:UiCmdProcess) {
                    try {
                        $script:UiCmdProcess.Refresh()
                        if ($script:UiCmdProcess.HasExited) {
                            $exited = $true
                            try { $exitCode = $script:UiCmdProcess.ExitCode } catch { }
                        }
                    } catch { }
                }
                if ($exited) {
                    $reason = 'exit'
                    if ($null -ne $exitCode) { $reason = 'exit:' + $exitCode }
                    Fail-WpfStart -Reason $reason
                } elseif ($script:UiDeadline -and $now -ge $script:UiDeadline) {
                    Fail-WpfStart -Reason 'timeout'
                }
            }
        } elseif ($script:UiState -eq 'Stopping') {
            if (-not (Get-PortState).Listening) {
                Complete-WpfStop
            } elseif ($script:UiDeadline -and $now -ge $script:UiDeadline) {
                Fail-WpfStop
            }
        }

        Update-WpfStatus
    } catch {
        # 定时器异常不能打断 WPF 消息循环；记录到控制台日志，界面继续可用。
        try { Add-ConsoleLog ('UI tick 异常：' + $_.Exception.Message) } catch { }
    }
}

# ---------------------------------------------------------------------------
#  界面动作
# ---------------------------------------------------------------------------
function Open-WpfWeb {
    $state = Get-PortState
    if (-not $state.Listening) {
        Show-UiInfo -Title 'ComfyUI 控制台' -Message '服务未启动，无法打开网页。请先点【启动服务】。'
        return
    }
    try {
        Start-Process $script:Url -ErrorAction Stop
    } catch {
        Show-UiError -Title 'ComfyUI 控制台' -Message ('打开浏览器失败：' + $_.Exception.Message + "`r`n`r`n请手动在浏览器输入：" + $script:Url)
    }
}

function Open-WpfLog {
    try {
        Ensure-LogDir
        if (-not (Test-Path -LiteralPath $script:LogPath)) {
            [System.IO.File]::WriteAllText($script:LogPath, '', $script:Ansi)
        }
        Start-Process -FilePath 'notepad.exe' -ArgumentList ('"' + $script:LogPath + '"') -ErrorAction Stop
    } catch {
        Show-UiError -Title 'ComfyUI 控制台' -Message ('打开记事本失败：' + $_.Exception.Message + "`r`n`r`n请手动打开：" + $script:LogPath)
    }
}

function Open-WpfOutputDir {
    try {
        if (-not (Test-Path -LiteralPath $script:OutputDir)) {
            Show-UiInfo -Title 'ComfyUI 控制台' -Message ('成品目录不存在：' + $script:OutputDir + "`r`n`r`n请确认 Z 盘已连接。")
            return
        }
        Start-Process -FilePath 'explorer.exe' -ArgumentList ('"' + $script:OutputDir + '"') -ErrorAction Stop
    } catch {
        Show-UiError -Title 'ComfyUI 控制台' -Message ('打开成品目录失败：' + $_.Exception.Message + "`r`n`r`n路径：" + $script:OutputDir)
    }
}

function Toggle-WpfLogPause {
    $script:UiLogPaused = -not $script:UiLogPaused
    if ($script:UiLogPaused) {
        $script:UiBtnPause.Content = '恢复滚动'
    } else {
        $script:UiBtnPause.Content = '暂停滚动'
        Update-WpfLog
    }
}

function Copy-WpfLog {
    try {
        [System.Windows.Clipboard]::SetText($script:UiLastLogText)
    } catch {
        Show-UiError -Title 'ComfyUI 控制台' -Message ('复制日志失败：' + $_.Exception.Message)
    }
}

# ---------------------------------------------------------------------------
#  XAML 视图（深色工作室风）
# ---------------------------------------------------------------------------
function Show-WpfConsole {
    # 先做单实例判定再加载 WPF，重复双击时可以尽快退出并激活已有窗口。
    if (-not (Enter-SingleInstance)) { return }
    Initialize-UiNative

    Add-Type -AssemblyName PresentationFramework
    Add-Type -AssemblyName PresentationCore
    Add-Type -AssemblyName WindowsBase

    $xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        x:Name="MainWindow"
        Title="ComfyUI 控制台"
        Width="1080" Height="760" MinWidth="860" MinHeight="620"
        WindowStartupLocation="CenterScreen"
        Background="#16181D" Foreground="#F3F4F6"
        FontFamily="Microsoft YaHei UI" FontSize="13"
        UseLayoutRounding="True" SnapsToDevicePixels="True"
        TextOptions.TextFormattingMode="Display"
        TextOptions.TextRenderingMode="ClearType">
    <Window.Resources>
        <SolidColorBrush x:Key="BgBrush" Color="#16181D"/>
        <SolidColorBrush x:Key="CardBrush" Color="#1F232B"/>
        <SolidColorBrush x:Key="LineBrush" Color="#2E3440"/>
        <SolidColorBrush x:Key="TextBrush" Color="#F3F4F6"/>
        <SolidColorBrush x:Key="MutedBrush" Color="#9CA3AF"/>
        <SolidColorBrush x:Key="AccentBrush" Color="#3B82F6"/>

        <Style x:Key="CardStyle" TargetType="{x:Type Border}">
            <Setter Property="Background" Value="{StaticResource CardBrush}"/>
            <Setter Property="BorderBrush" Value="{StaticResource LineBrush}"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="CornerRadius" Value="12"/>
            <Setter Property="Padding" Value="16"/>
        </Style>

        <Style x:Key="BaseButton" TargetType="{x:Type Button}">
            <Setter Property="Foreground" Value="#F3F4F6"/>
            <Setter Property="Background" Value="#262B34"/>
            <Setter Property="BorderBrush" Value="#3A4150"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="Padding" Value="14,9"/>
            <Setter Property="FontSize" Value="13"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="HorizontalContentAlignment" Value="Center"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="{x:Type Button}">
                        <Border x:Name="Bd" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="8" Padding="{TemplateBinding Padding}">
                            <ContentPresenter HorizontalAlignment="{TemplateBinding HorizontalContentAlignment}" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Bd" Property="Opacity" Value="0.88"/></Trigger>
                            <Trigger Property="IsPressed" Value="True"><Setter TargetName="Bd" Property="Opacity" Value="0.72"/></Trigger>
                            <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.38"/><Setter Property="Cursor" Value="Arrow"/></Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <Style x:Key="PrimaryButton" TargetType="{x:Type Button}" BasedOn="{StaticResource BaseButton}">
            <Setter Property="Background" Value="#3B82F6"/>
            <Setter Property="BorderBrush" Value="#3B82F6"/>
            <Setter Property="Foreground" Value="#FFFFFF"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Style.Triggers>
                <Trigger Property="IsMouseOver" Value="True"><Setter Property="Background" Value="#2563EB"/></Trigger>
            </Style.Triggers>
        </Style>
        <Style x:Key="SecondaryButton" TargetType="{x:Type Button}" BasedOn="{StaticResource BaseButton}">
            <Setter Property="Background" Value="#262B34"/>
            <Setter Property="BorderBrush" Value="#3A4150"/>
        </Style>
        <Style x:Key="DangerButton" TargetType="{x:Type Button}" BasedOn="{StaticResource BaseButton}">
            <Setter Property="Background" Value="#2A1D21"/>
            <Setter Property="BorderBrush" Value="#EF4444"/>
            <Setter Property="Foreground" Value="#F87171"/>
            <Style.Triggers>
                <Trigger Property="IsMouseOver" Value="True"><Setter Property="Background" Value="#3B1F24"/></Trigger>
            </Style.Triggers>
        </Style>
        <Style x:Key="WarningButton" TargetType="{x:Type Button}" BasedOn="{StaticResource BaseButton}">
            <Setter Property="Background" Value="#3A2E16"/>
            <Setter Property="BorderBrush" Value="#F59E0B"/>
            <Setter Property="Foreground" Value="#FCD34D"/>
        </Style>
        <Style x:Key="ToolButton" TargetType="{x:Type Button}" BasedOn="{StaticResource BaseButton}">
            <Setter Property="Padding" Value="10,6"/>
            <Setter Property="FontSize" Value="12"/>
        </Style>

        <Style TargetType="{x:Type ScrollBar}">
            <Setter Property="Background" Value="Transparent"/>
            <Setter Property="Width" Value="10"/>
            <Setter Property="MinWidth" Value="10"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="{x:Type ScrollBar}">
                        <Grid Background="Transparent" Width="10">
                            <Track x:Name="PART_Track" IsDirectionReversed="True">
                                <Track.DecreaseRepeatButton>
                                    <RepeatButton Command="ScrollBar.PageUpCommand" CommandTarget="{Binding RelativeSource={RelativeSource TemplatedParent}}" Focusable="False" Opacity="0">
                                        <RepeatButton.Template>
                                            <ControlTemplate TargetType="{x:Type RepeatButton}"><Border Background="Transparent"/></ControlTemplate>
                                        </RepeatButton.Template>
                                    </RepeatButton>
                                </Track.DecreaseRepeatButton>
                                <Track.Thumb>
                                    <Thumb Width="6" Margin="2,0">
                                        <Thumb.Template>
                                            <ControlTemplate TargetType="{x:Type Thumb}">
                                                <Border x:Name="ThumbBd" Background="#3A4150" CornerRadius="3"/>
                                                <ControlTemplate.Triggers>
                                                    <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="ThumbBd" Property="Background" Value="#556070"/></Trigger>
                                                </ControlTemplate.Triggers>
                                            </ControlTemplate>
                                        </Thumb.Template>
                                    </Thumb>
                                </Track.Thumb>
                                <Track.IncreaseRepeatButton>
                                    <RepeatButton Command="ScrollBar.PageDownCommand" CommandTarget="{Binding RelativeSource={RelativeSource TemplatedParent}}" Focusable="False" Opacity="0">
                                        <RepeatButton.Template>
                                            <ControlTemplate TargetType="{x:Type RepeatButton}"><Border Background="Transparent"/></ControlTemplate>
                                        </RepeatButton.Template>
                                    </RepeatButton>
                                </Track.IncreaseRepeatButton>
                            </Track>
                        </Grid>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <Style x:Key="VramProgress" TargetType="{x:Type ProgressBar}">
            <Setter Property="Height" Value="8"/>
            <Setter Property="Foreground" Value="#3B82F6"/>
            <Setter Property="Background" Value="#2E3440"/>
            <Setter Property="BorderThickness" Value="0"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="{x:Type ProgressBar}">
                        <Grid x:Name="PART_Track">
                            <Border Background="{TemplateBinding Background}" CornerRadius="4"/>
                            <Border x:Name="PART_Indicator" HorizontalAlignment="Left" Background="{TemplateBinding Foreground}" CornerRadius="4"/>
                        </Grid>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <Style x:Key="DarkComboBox" TargetType="{x:Type ComboBox}">
            <Setter Property="Foreground" Value="#F3F4F6"/>
            <Setter Property="Background" Value="#111318"/>
            <Setter Property="BorderBrush" Value="#2E3440"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="Padding" Value="12,8"/>
            <Setter Property="FontSize" Value="13"/>
            <Setter Property="ItemContainerStyle">
                <Setter.Value>
                    <Style TargetType="{x:Type ComboBoxItem}">
                        <Setter Property="Foreground" Value="#E5E7EB"/>
                        <Setter Property="Background" Value="Transparent"/>
                        <Setter Property="Padding" Value="12,9"/>
                        <Setter Property="Template">
                            <Setter.Value>
                                <ControlTemplate TargetType="{x:Type ComboBoxItem}">
                                    <Border x:Name="ItemBd" Background="{TemplateBinding Background}" Padding="{TemplateBinding Padding}" CornerRadius="6">
                                        <ContentPresenter/>
                                    </Border>
                                    <ControlTemplate.Triggers>
                                        <Trigger Property="IsHighlighted" Value="True"><Setter TargetName="ItemBd" Property="Background" Value="#2A3442"/></Trigger>
                                        <Trigger Property="IsSelected" Value="True"><Setter TargetName="ItemBd" Property="Background" Value="#23314A"/></Trigger>
                                    </ControlTemplate.Triggers>
                                </ControlTemplate>
                            </Setter.Value>
                        </Setter>
                    </Style>
                </Setter.Value>
            </Setter>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="{x:Type ComboBox}">
                        <Grid>
                            <ToggleButton x:Name="ToggleButton" Focusable="False" ClickMode="Press" Background="Transparent"
                                          Foreground="{Binding Foreground, RelativeSource={RelativeSource AncestorType={x:Type ComboBox}}}"
                                          IsChecked="{Binding IsDropDownOpen, Mode=TwoWay, RelativeSource={RelativeSource TemplatedParent}}">
                                <ToggleButton.Template>
                                    <ControlTemplate TargetType="{x:Type ToggleButton}">
                                        <Border x:Name="ComboBd" Background="{Binding Background, RelativeSource={RelativeSource AncestorType={x:Type ComboBox}}}" BorderBrush="{Binding BorderBrush, RelativeSource={RelativeSource AncestorType={x:Type ComboBox}}}" BorderThickness="1" CornerRadius="8">
                                            <Grid>
                                                <Grid.ColumnDefinitions>
                                                    <ColumnDefinition Width="*"/>
                                                    <ColumnDefinition Width="34"/>
                                                </Grid.ColumnDefinitions>
                                                <Path Grid.Column="1" Data="M 0 0 L 4 4 L 8 0" Stroke="#9CA3AF" StrokeThickness="1.5" HorizontalAlignment="Center" VerticalAlignment="Center"/>
                                            </Grid>
                                        </Border>
                                        <ControlTemplate.Triggers>
                                            <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="ComboBd" Property="BorderBrush" Value="#3B82F6"/></Trigger>
                                            <Trigger Property="IsChecked" Value="True"><Setter TargetName="ComboBd" Property="BorderBrush" Value="#3B82F6"/></Trigger>
                                        </ControlTemplate.Triggers>
                                    </ControlTemplate>
                                </ToggleButton.Template>
                            </ToggleButton>
                            <ContentPresenter Margin="12,0,34,0" VerticalAlignment="Center" HorizontalAlignment="Left" IsHitTestVisible="False"
                                              Content="{TemplateBinding SelectionBoxItem}"
                                              ContentTemplate="{TemplateBinding SelectionBoxItemTemplate}"
                                              ContentStringFormat="{TemplateBinding SelectionBoxItemStringFormat}"/>
                            <Popup x:Name="PART_Popup" Placement="Bottom" IsOpen="{TemplateBinding IsDropDownOpen}" AllowsTransparency="True" Focusable="False" PopupAnimation="Fade">
                                <Border Background="#1F232B" BorderBrush="#2E3440" BorderThickness="1" CornerRadius="8" Margin="0,4,0,0" MinWidth="360" MaxHeight="220">
                                    <ScrollViewer Margin="0,4" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
                                        <ItemsPresenter/>
                                    </ScrollViewer>
                                </Border>
                            </Popup>
                        </Grid>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.45"/></Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
    </Window.Resources>

    <Grid Margin="24">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>

        <!-- Header -->
        <Grid Grid.Row="0" Margin="0,0,0,16">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="Auto"/>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <Border Width="44" Height="44" CornerRadius="12" Background="#3B82F6" VerticalAlignment="Center">
                <TextBlock Text="C" FontSize="23" FontWeight="Bold" Foreground="White" HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <StackPanel Grid.Column="1" Margin="14,0,0,0" VerticalAlignment="Center">
                <TextBlock Text="ComfyUI 控制台" FontSize="22" FontWeight="SemiBold" Foreground="{StaticResource TextBrush}"/>
                <TextBlock x:Name="HeaderSubtitle" Text="本地生成服务 · 后台隐藏运行 · 127.0.0.1:8188" FontSize="12" Foreground="{StaticResource MutedBrush}" Margin="0,4,0,0"/>
            </StackPanel>
            <Border x:Name="StatusPill" Grid.Column="2" CornerRadius="16" Padding="14,7" Background="#2B1D22" BorderBrush="#4A2930" BorderThickness="1" VerticalAlignment="Center">
                <StackPanel Orientation="Horizontal">
                    <TextBlock x:Name="StatusGlyph" Text="○" FontSize="15" Foreground="#EF4444" FontFamily="Segoe UI Symbol" VerticalAlignment="Center"/>
                    <TextBlock x:Name="StatusText" Text="未启动" FontSize="13" FontWeight="SemiBold" Foreground="#EF4444" Margin="7,0,0,0" VerticalAlignment="Center"/>
                </StackPanel>
            </Border>
        </Grid>

        <!-- External instance banner -->
        <Border x:Name="ExternalBanner" Grid.Row="1" Visibility="Collapsed" Background="#3A2E16" BorderBrush="#7A5A18" BorderThickness="1" CornerRadius="10" Padding="14,10" Margin="0,0,0,16">
            <Grid>
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="Auto"/>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <TextBlock Text="&#xE7BA;" FontFamily="Segoe MDL2 Assets" FontSize="18" Foreground="#F59E0B" VerticalAlignment="Center"/>
                <TextBlock x:Name="ExternalBannerText" Grid.Column="1" Text="当前由旧入口启动，实时日志不可见，点「重启」即可接管" Foreground="#FCD34D" FontSize="13" Margin="10,0,14,0" VerticalAlignment="Center" TextWrapping="Wrap"/>
                <Button x:Name="BtnTakeover" Grid.Column="2" Content="重启接管" Style="{StaticResource WarningButton}" Height="32" Padding="12,6" AutomationProperties.Name="重启接管"/>
            </Grid>
        </Border>

        <!-- Information cards -->
        <Grid Grid.Row="2" Margin="0,0,0,16">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="1*"/>
                <ColumnDefinition Width="1.25*"/>
                <ColumnDefinition Width="1*"/>
            </Grid.ColumnDefinitions>

            <Border Grid.Column="0" Style="{StaticResource CardStyle}" Margin="0,0,8,0">
                <Grid>
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="Auto"/>
                    </Grid.RowDefinitions>
                    <Grid>
                        <TextBlock Text="显存" FontSize="13" Foreground="{StaticResource MutedBrush}" VerticalAlignment="Center"/>
                        <TextBlock x:Name="VramValue" Text="查询中…" FontSize="19" FontWeight="SemiBold" Foreground="{StaticResource TextBrush}" HorizontalAlignment="Right" VerticalAlignment="Center"/>
                    </Grid>
                    <ProgressBar x:Name="VramBar" Grid.Row="1" Style="{StaticResource VramProgress}" Minimum="0" Maximum="100" Value="0" Margin="0,14,0,9"/>
                    <TextBlock x:Name="VramSub" Grid.Row="2" Text="正在读取 nvidia-smi…" FontSize="12" Foreground="{StaticResource MutedBrush}"/>
                </Grid>
            </Border>

            <Border Grid.Column="1" Style="{StaticResource CardStyle}" Margin="8,0,8,0">
                <StackPanel>
                    <Grid>
                        <TextBlock Text="队列 / 模式" FontSize="13" Foreground="{StaticResource MutedBrush}" VerticalAlignment="Center"/>
                        <TextBlock x:Name="QueueValue" Text="—" FontSize="13" FontWeight="SemiBold" Foreground="{StaticResource MutedBrush}" HorizontalAlignment="Right" VerticalAlignment="Center"/>
                    </Grid>
                    <ComboBox x:Name="ModeCombo" Style="{StaticResource DarkComboBox}" Height="38" Margin="0,12,0,0" ToolTip="选择下次启动使用的模式" AutomationProperties.Name="运行模式"/>
                    <TextBlock x:Name="ModeHint" Text="普通模式快；低显存模式更稳，适合大模型。" FontSize="12" Foreground="{StaticResource MutedBrush}" Margin="0,8,0,0" TextWrapping="Wrap"/>
                </StackPanel>
            </Border>

            <Border Grid.Column="2" Style="{StaticResource CardStyle}" Margin="8,0,0,0">
                <Grid>
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="Auto"/>
                    </Grid.RowDefinitions>
                    <TextBlock Text="成品目录" FontSize="13" Foreground="{StaticResource MutedBrush}"/>
                    <TextBlock x:Name="OutputValue" Grid.Row="1" Text="" FontSize="13" Foreground="{StaticResource TextBrush}" Margin="0,10,0,12" TextTrimming="CharacterEllipsis"/>
                    <Button x:Name="BtnOpenOutput" Grid.Row="2" Content="打开 Z 盘目录" Style="{StaticResource SecondaryButton}" Height="34" HorizontalAlignment="Left" Padding="12,6" AutomationProperties.Name="打开 Z 盘目录"/>
                </Grid>
            </Border>
        </Grid>

        <!-- Actions -->
        <Border Grid.Row="3" Style="{StaticResource CardStyle}" Padding="16,14" Margin="0,0,0,16">
            <StackPanel>
                <Grid>
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="Auto"/>
                        <ColumnDefinition Width="*"/>
                    </Grid.ColumnDefinitions>
                    <TextBlock Text="服务控制" FontSize="13" Foreground="{StaticResource MutedBrush}" VerticalAlignment="Center"/>
                    <WrapPanel Grid.Column="1" HorizontalAlignment="Right">
                        <Button x:Name="BtnStart" Style="{StaticResource PrimaryButton}" Height="40" Margin="6,0,0,0" ToolTip="启动 ComfyUI（隐藏后台）" AutomationProperties.Name="启动服务">
                            <StackPanel Orientation="Horizontal">
                                <TextBlock Text="&#xE768;" FontFamily="Segoe MDL2 Assets" FontSize="14" Margin="0,0,8,0" VerticalAlignment="Center"/>
                                <TextBlock Text="启动服务" VerticalAlignment="Center"/>
                            </StackPanel>
                        </Button>
                        <Button x:Name="BtnStop" Style="{StaticResource DangerButton}" Height="40" Margin="6,0,0,0" ToolTip="停止 ComfyUI" AutomationProperties.Name="停止服务">
                            <StackPanel Orientation="Horizontal">
                                <TextBlock Text="&#xE71A;" FontFamily="Segoe MDL2 Assets" FontSize="14" Margin="0,0,8,0" VerticalAlignment="Center"/>
                                <TextBlock Text="停止服务" VerticalAlignment="Center"/>
                            </StackPanel>
                        </Button>
                        <Button x:Name="BtnRestart" Style="{StaticResource SecondaryButton}" Height="40" Margin="6,0,0,0" ToolTip="停止后按当前模式重启" AutomationProperties.Name="重启服务">
                            <StackPanel Orientation="Horizontal">
                                <TextBlock Text="&#xE72C;" FontFamily="Segoe MDL2 Assets" FontSize="14" Margin="0,0,8,0" VerticalAlignment="Center"/>
                                <TextBlock Text="重启服务" VerticalAlignment="Center"/>
                            </StackPanel>
                        </Button>
                        <Button x:Name="BtnOpenWeb" Style="{StaticResource SecondaryButton}" Height="40" Margin="6,0,0,0" ToolTip="在浏览器打开 ComfyUI" AutomationProperties.Name="打开网页">
                            <StackPanel Orientation="Horizontal">
                                <TextBlock Text="&#xE774;" FontFamily="Segoe MDL2 Assets" FontSize="14" Margin="0,0,8,0" VerticalAlignment="Center"/>
                                <TextBlock Text="打开网页" VerticalAlignment="Center"/>
                            </StackPanel>
                        </Button>
                        <Button x:Name="BtnLog" Style="{StaticResource SecondaryButton}" Height="40" Margin="6,0,0,0" ToolTip="用记事本打开日志" AutomationProperties.Name="看日志">
                            <StackPanel Orientation="Horizontal">
                                <TextBlock Text="&#xE8A5;" FontFamily="Segoe MDL2 Assets" FontSize="14" Margin="0,0,8,0" VerticalAlignment="Center"/>
                                <TextBlock Text="看日志" VerticalAlignment="Center"/>
                            </StackPanel>
                        </Button>
                    </WrapPanel>
                </Grid>
                <ProgressBar x:Name="BusyBar" IsIndeterminate="True" Height="3" Margin="0,12,0,0" Visibility="Collapsed" Foreground="#3B82F6" Background="#2E3440" BorderThickness="0"/>
                <Grid Margin="0,8,0,0">
                    <TextBlock x:Name="BusyText" Visibility="Collapsed" FontSize="12" Foreground="#F59E0B"/>
                    <TextBlock Text="关闭面板不会停止服务" HorizontalAlignment="Right" FontSize="11" Foreground="#6B7280"/>
                </Grid>
            </StackPanel>
        </Border>

        <!-- Log -->
        <Border Grid.Row="4" Style="{StaticResource CardStyle}" Padding="0" Margin="0,0,0,10">
            <Grid>
                <Grid.RowDefinitions>
                    <RowDefinition Height="Auto"/>
                    <RowDefinition Height="*"/>
                </Grid.RowDefinitions>
                <Grid Margin="16,12,16,10">
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="Auto"/>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="Auto"/>
                    </Grid.ColumnDefinitions>
                    <StackPanel Orientation="Horizontal">
                        <TextBlock Text="实时日志" FontSize="14" FontWeight="SemiBold" Foreground="{StaticResource TextBrush}" VerticalAlignment="Center"/>
                        <Border Background="#1B2B21" CornerRadius="6" Padding="7,3" Margin="10,0,0,0" VerticalAlignment="Center">
                            <TextBlock x:Name="LogCount" Text="最后 28 行" FontSize="11" Foreground="#86EFAC"/>
                        </Border>
                    </StackPanel>
                    <StackPanel Grid.Column="2" Orientation="Horizontal">
                        <Button x:Name="BtnPause" Content="暂停滚动" Style="{StaticResource ToolButton}" Margin="0,0,6,0" AutomationProperties.Name="暂停滚动"/>
                        <Button x:Name="BtnCopy" Content="复制" Style="{StaticResource ToolButton}" Margin="0,0,6,0" AutomationProperties.Name="复制日志"/>
                        <Button x:Name="BtnOpenLog" Content="记事本打开" Style="{StaticResource ToolButton}" AutomationProperties.Name="记事本打开日志"/>
                    </StackPanel>
                </Grid>
                <Border Grid.Row="1" Background="#111318" CornerRadius="0,0,12,12" Margin="1,0,1,1">
                    <RichTextBox x:Name="LogBox" Background="#111318" Foreground="#D1D5DB" BorderThickness="0"
                                 FontFamily="Consolas" FontSize="13" IsReadOnly="True" IsUndoEnabled="False"
                                 VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled"
                                 Padding="14,12" SelectionBrush="#2E4A78" CaretBrush="Transparent"/>
                </Border>
            </Grid>
        </Border>

        <!-- Footer -->
        <Grid Grid.Row="5">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <TextBlock x:Name="FooterLog" Text="日志：logs\comfyui_console.log" FontSize="11" Foreground="#6B7280" TextTrimming="CharacterEllipsis" VerticalAlignment="Center"/>
            <TextBlock Grid.Column="1" Text="状态 1s / 日志 3s · 关闭面板不停止服务" FontSize="11" Foreground="#6B7280" Margin="16,0,0,0" VerticalAlignment="Center"/>
        </Grid>
    </Grid>
</Window>
'@

    try {
        $script:UiWindow = [System.Windows.Markup.XamlReader]::Parse($xaml)
    } catch {
        Show-FatalMessage ('WPF 界面加载失败：' + $_.Exception.Message + "`n`n请检查 ComfyUI控制台.ps1 的 XAML 是否完整。")
        return
    }

    $w = $script:UiWindow
    $script:UiStatusPill      = $w.FindName('StatusPill')
    $script:UiStatusGlyph     = $w.FindName('StatusGlyph')
    $script:UiStatusText      = $w.FindName('StatusText')
    $script:UiExternalBanner  = $w.FindName('ExternalBanner')
    $script:UiExternalBannerText = $w.FindName('ExternalBannerText')
    $script:UiBtnTakeover     = $w.FindName('BtnTakeover')
    $script:UiVramValue       = $w.FindName('VramValue')
    $script:UiVramBar         = $w.FindName('VramBar')
    $script:UiVramSub         = $w.FindName('VramSub')
    $script:UiQueueValue      = $w.FindName('QueueValue')
    $script:UiModeCombo       = $w.FindName('ModeCombo')
    $script:UiModeHint        = $w.FindName('ModeHint')
    $script:UiOutputValue     = $w.FindName('OutputValue')
    $script:UiBtnOpenOutput   = $w.FindName('BtnOpenOutput')
    $script:UiBtnStart        = $w.FindName('BtnStart')
    $script:UiBtnStop         = $w.FindName('BtnStop')
    $script:UiBtnRestart      = $w.FindName('BtnRestart')
    $script:UiBtnOpenWeb      = $w.FindName('BtnOpenWeb')
    $script:UiBtnLog          = $w.FindName('BtnLog')
    $script:UiBusyBar         = $w.FindName('BusyBar')
    $script:UiBusyText        = $w.FindName('BusyText')
    $script:UiLogBox          = $w.FindName('LogBox')
    $script:UiLogCount        = $w.FindName('LogCount')
    $script:UiBtnPause        = $w.FindName('BtnPause')
    $script:UiBtnCopy         = $w.FindName('BtnCopy')
    $script:UiBtnOpenLog      = $w.FindName('BtnOpenLog')
    $script:UiFooterLog       = $w.FindName('FooterLog')
    $script:UiHeaderSubtitle  = $w.FindName('HeaderSubtitle')

    Initialize-UiVisuals
    $script:UiOutputValue.Text = $script:OutputDir
    $script:UiFooterLog.Text = '日志：' + $script:LogPath
    if ($script:UiHeaderSubtitle) {
        $script:UiHeaderSubtitle.Text = '本地生成服务 · 后台隐藏运行 · ' + ($script:Url -replace '^https?://', '')
    }

    Initialize-UiLogDocument

    # 模式下拉框：先填充并选中，再挂事件，避免初始化时误写文件。
    [void]$script:UiModeCombo.Items.Add('普通模式（快）')
    [void]$script:UiModeCombo.Items.Add('低显存模式（--lowvram，慢）')
    $script:UiSuppressModeSave = $true
    if ($script:InitialUiMode -eq 'lowvram') {
        $script:UiModeCombo.SelectedIndex = 1
    } else {
        $script:UiModeCombo.SelectedIndex = 0
    }
    $script:UiSuppressModeSave = $false
    Update-WpfModeHint

    $script:UiBtnStart.Add_Click({ try { Begin-WpfStart -RunMode (Get-SelectedWpfMode) } catch { Show-UiError -Title 'ComfyUI 控制台' -Message ('启动操作失败：' + $_.Exception.Message) } })
    $script:UiBtnStop.Add_Click({ try { Request-WpfStop -ThenStart $false } catch { Show-UiError -Title 'ComfyUI 控制台' -Message ('停止操作失败：' + $_.Exception.Message) } })
    $script:UiBtnRestart.Add_Click({ try { Request-WpfStop -ThenStart $true } catch { Show-UiError -Title 'ComfyUI 控制台' -Message ('重启操作失败：' + $_.Exception.Message) } })
    $script:UiBtnTakeover.Add_Click({ try { Request-WpfStop -ThenStart $true } catch { Show-UiError -Title 'ComfyUI 控制台' -Message ('接管操作失败：' + $_.Exception.Message) } })
    $script:UiBtnOpenWeb.Add_Click({ try { Open-WpfWeb } catch { Show-UiError -Title 'ComfyUI 控制台' -Message ('打开网页失败：' + $_.Exception.Message) } })
    $script:UiBtnLog.Add_Click({ try { Open-WpfLog } catch { Show-UiError -Title 'ComfyUI 控制台' -Message ('打开日志失败：' + $_.Exception.Message) } })
    $script:UiBtnOpenLog.Add_Click({ try { Open-WpfLog } catch { Show-UiError -Title 'ComfyUI 控制台' -Message ('打开日志失败：' + $_.Exception.Message) } })
    $script:UiBtnOpenOutput.Add_Click({ try { Open-WpfOutputDir } catch { Show-UiError -Title 'ComfyUI 控制台' -Message ('打开目录失败：' + $_.Exception.Message) } })
    $script:UiBtnPause.Add_Click({ try { Toggle-WpfLogPause } catch { } })
    $script:UiBtnCopy.Add_Click({ try { Copy-WpfLog } catch { } })
    $script:UiModeCombo.Add_SelectionChanged({
        try {
            if (-not $script:UiSuppressModeSave) {
                Set-SavedMode (Get-SelectedWpfMode)
                Update-WpfModeHint
            }
        } catch { }
    })

    $script:UiTimer = New-Object System.Windows.Threading.DispatcherTimer
    $script:UiTimer.Interval = [TimeSpan]::FromSeconds(1)
    $script:UiTimer.Add_Tick({ Invoke-WpfTick })

    $w.Add_SourceInitialized({
        try { Set-DarkTitleBar } catch { }
    })
    $w.Add_Loaded({
        try {
            Update-WpfAll
            $script:UiTimer.Start()
        } catch {
            Show-UiError -Title 'ComfyUI 控制台' -Message ('界面初始化失败：' + $_.Exception.Message)
        }
    })
    $w.Add_Closing({
        try {
            if ($script:UiTimer) {
                $script:UiTimer.Stop()
                $script:UiTimer = $null
            }
        } catch { }
    })

    $app = New-Object System.Windows.Application
    $app.ShutdownMode = [System.Windows.ShutdownMode]::OnMainWindowClose
    try {
        [void]$app.Run($w)
    } finally {
        try {
            if ($script:UiMutex) {
                $script:UiMutex.ReleaseMutex()
                $script:UiMutex.Dispose()
                $script:UiMutex = $null
            }
        } catch { }
    }
}

function Initialize-UiLogDocument {
    $doc = New-Object System.Windows.Documents.FlowDocument
    $doc.PagePadding = New-Object System.Windows.Thickness(0)
    $doc.FontFamily = New-Object System.Windows.Media.FontFamily('Consolas')
    $doc.FontSize = 13
    $doc.Foreground = $script:UiBrushNormal
    $script:UiLogBox.Document = $doc
}

function Update-WpfModeHint {
    if (-not $script:UiModeHint) { return }
    if ((Get-SelectedWpfMode) -eq 'lowvram') {
        $script:UiModeHint.Text = '低显存模式启动更稳，但出图更慢；适合大模型/H3。'
    } else {
        $script:UiModeHint.Text = '普通模式快；低显存模式更稳，适合大模型。'
    }
}

# ===========================================================================
#  主入口（保留原 CLI 行为；GUI 改为 WPF）
# ===========================================================================
if (-not (Test-Path -LiteralPath $script:NormalBat)) {
    $fatal = '找不到 ComfyUI 启动脚本：' + $script:NormalBat + "`r`n`r`n" +
             '请把本脚本放在 ComfyUI 根目录（含 main\run_nvidia_gpu.bat 的那一层）后重试。'
    Show-FatalMessage $fatal
    exit 1
}

try {
    Ensure-LogDir
} catch {
    $fatal = '无法创建日志目录：' + $script:LogDir + "`r`n`r`n" + $_.Exception.Message
    Show-FatalMessage $fatal
    exit 1
}

$script:OutputDir = Get-ConfiguredOutputDir

if (-not [string]::IsNullOrWhiteSpace($Action)) {
    $runMode = Get-RequestedMode
    try {
        switch ($Action) {
            'status' {
                Write-StatusReport
                exit 0
            }
            'stop' {
                $code = Invoke-CliStop
                exit $code
            }
            'start' {
                $code = Invoke-CliStart -RunMode $runMode
                exit $code
            }
            'restart' {
                $code = Invoke-CliRestart -RunMode $runMode
                exit $code
            }
            'open' {
                $code = Open-ComfyWeb
                exit $code
            }
            'log' {
                $code = Open-ComfyLog
                exit $code
            }
        }
    } catch {
        Write-Host ''
        Write-Host ('[失败] 执行 ' + $Action + ' 时出错：' + $_.Exception.Message)
        Write-Host ('  日志文件：' + $script:LogPath)
        Write-Host '  下一步：确认 ComfyUI 目录和日志目录可读写，再重试。'
        exit 1
    }
}

if (-not [string]::IsNullOrWhiteSpace($Mode)) {
    $script:InitialUiMode = $Mode
} else {
    $script:InitialUiMode = Get-SavedMode
}

try {
    Show-WpfConsole
    exit 0
} catch {
    $fatal = '图形界面启动失败：' + $_.Exception.Message + "`r`n`r`n" +
             '可以改用命令行：' + "`r`n" +
             'powershell -NoProfile -ExecutionPolicy Bypass -File "' + $PSCommandPath + '" -Action start' + "`r`n`r`n" +
             '日志：' + $script:LogPath
    Show-FatalMessage $fatal
    exit 1
}
