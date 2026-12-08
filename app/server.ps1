# Crate - 画面用のローカルサーバー（Crate.bat から起動）
param([switch]$Background)
$ErrorActionPreference = 'Stop'
$AppDir = $PSScriptRoot
$Root = Split-Path -Parent $AppDir
$BuilderFile = Join-Path $AppDir 'builder.ps1'
. $BuilderFile
Initialize-Net
Add-Type -AssemblyName System.Windows.Forms

$DataDir = Join-Path $Root 'data'
New-Item -ItemType Directory -Force -Path $DataDir | Out-Null
$LogFile = Join-Path $DataDir 'crate.log'
$PortFile = Join-Path $DataDir 'port.txt'

function Write-AppLog([string]$m) {
    try { [IO.File]::AppendAllText($LogFile, ("[{0}] {1}`r`n" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $m), (New-Object Text.UTF8Encoding $false)) } catch { }
}

$global:EdgeProc = $null
function Open-AppWindow([string]$Url) {
    # Crate 専用のEdgeプロファイルで開く（タスクバーに Crate として出て、閉じたら気づける）
    $profileDir = Join-Path $env:LOCALAPPDATA 'Crate\EdgeProfile'
    try {
        New-Item -ItemType Directory -Force -Path $profileDir | Out-Null
        $global:EdgeProc = Start-Process -FilePath 'msedge.exe' -PassThru -ArgumentList @(
            "--app=$Url", "--user-data-dir=`"$profileDir`"", '--window-size=1320,900',
            '--no-first-run', '--no-default-browser-check', '--disable-features=msEdgeSidebarV2,msHubApps')
        return
    } catch { }
    Start-Process $Url
}

# すでに起動中ならウィンドウだけ開く
if (Test-Path -LiteralPath $PortFile) {
    $old = ([IO.File]::ReadAllText($PortFile)).Trim()
    try {
        $wc = New-Object System.Net.WebClient; $wc.Proxy = $null
        $null = $wc.DownloadString("http://localhost:$old/alive")
        # 動いている Crate にウィンドウを開いてもらう（閉じたかどうかをそちらで見張れるように）
        if (-not $Background) { try { $null = $wc.DownloadString("http://localhost:$old/reopen") } catch { Open-AppWindow "http://localhost:$old/" } }
        exit
    } catch { }
}

# いつも同じポートで開く（タスクバーへのピン留めが効くように）。使えなければ空いている番号
$listener = $null
foreach ($try in @(47815, 47816, 47817, 0)) {
    $Port = $try
    if ($Port -eq 0) { $tl = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0); $tl.Start(); $Port = $tl.LocalEndpoint.Port; $tl.Stop() }
    $l = New-Object System.Net.HttpListener
    $l.Prefixes.Add("http://localhost:$Port/")
    try { $l.Start(); $listener = $l; break } catch { $l.Close() }
}
if (-not $listener) { throw 'ポートを開けませんでした' }
$global:QuitRequested = $false
Write-Utf8 $PortFile "$Port"
$Token = [guid]::NewGuid().ToString('N')
$Jobs = @{}
try { $RamGb = [math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB) } catch { $RamGb = 16 }
$DefaultDir = Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'MinecraftServers'
$AppInfo = @{ version = $global:CrateVersion; author = ''; repo = $global:CrateRepo; homepage = ''; license = 'MIT' }
try {
    $vj = [IO.File]::ReadAllText((Join-Path $AppDir 'version.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json
    foreach ($k in @('author', 'homepage', 'license')) { if ($vj.$k) { $AppInfo[$k] = [string]$vj.$k } }
} catch { }
$global:UpdateCache = $null

# ---------- 応答 ----------
function Send-Bytes($Ctx, [byte[]]$Bytes, [string]$Type, [int]$Code = 200) {
    $res = $Ctx.Response
    $res.StatusCode = $Code
    $res.ContentType = $Type
    $res.AddHeader('Cache-Control', 'no-store')
    $res.ContentLength64 = $Bytes.Length
    $res.OutputStream.Write($Bytes, 0, $Bytes.Length)
    $res.OutputStream.Close()
}
function Send-Json($Ctx, $Obj, [int]$Code = 200) {
    $json = ConvertTo-Json -InputObject $Obj -Depth 10 -Compress
    if ($null -eq $json) { $json = 'null' }
    Send-Bytes $Ctx ([Text.Encoding]::UTF8.GetBytes($json)) 'application/json; charset=utf-8' $Code
}
function Read-Body($Ctx) {
    $sr = New-Object System.IO.StreamReader($Ctx.Request.InputStream, [Text.Encoding]::UTF8)
    try { $t = $sr.ReadToEnd() } finally { $sr.Close() }
    if (-not $t) { return $null }
    return ($t | ConvertFrom-Json)
}

# ---------- ダイアログ ----------
function New-Owner { $f = New-Object System.Windows.Forms.Form; $f.TopMost = $true; $f.ShowInTaskbar = $false; return $f }
function Show-FolderPicker([string]$Initial) {
    $owner = New-Owner
    $d = New-Object System.Windows.Forms.FolderBrowserDialog
    $d.Description = '鯖を作る場所（親フォルダ）を選んでください'
    $d.ShowNewFolderButton = $true
    if ($Initial -and (Test-Path -LiteralPath $Initial)) { $d.SelectedPath = $Initial }
    try { if ($d.ShowDialog($owner) -eq 'OK') { return $d.SelectedPath } else { return $null } } finally { $d.Dispose(); $owner.Dispose() }
}
function Show-FilePicker([string]$Kind) {
    $owner = New-Owner
    $d = New-Object System.Windows.Forms.OpenFileDialog
    switch ($Kind) {
        'jar' { $d.Filter = 'MOD・プラグイン (*.jar)|*.jar'; $d.Multiselect = $true; $d.Title = '追加するjarを選んでください' }
        'mrpack' { $d.Filter = 'Modrinth MODパック (*.mrpack)|*.mrpack'; $d.Title = 'mrpackファイルを選んでください' }
        'zip' { $d.Filter = 'サーバーパック (*.zip)|*.zip'; $d.Title = 'CurseForgeのサーバーパック(zip)を選んでください' }
    }
    try {
        $out = New-Object System.Collections.Generic.List[string]
        if ($d.ShowDialog($owner) -eq 'OK') { foreach ($f in $d.FileNames) { $out.Add($f) } }
        return , $out
    } finally { $d.Dispose(); $owner.Dispose() }
}

# ---------- 作成ジョブ ----------
function Start-BuildJob($Config) {
    $id = ([guid]::NewGuid().ToString('N')).Substring(0, 8)
    $lines = [System.Collections.ArrayList]::Synchronized((New-Object System.Collections.ArrayList))
    $job = [hashtable]::Synchronized(@{ Id = $id; Status = 'running'; Step = ''; Lines = $lines; Result = $null; Error = $null })
    $ps = [PowerShell]::Create()
    [void]$ps.AddScript({
            param($bf, $job, $cfg, $root)
            . $bf
            Initialize-Net
            Invoke-Build -Job $job -Config $cfg -Root $root
        })
    [void]$ps.AddArgument($BuilderFile); [void]$ps.AddArgument($job); [void]$ps.AddArgument($Config); [void]$ps.AddArgument($Root)
    $job.Handle = $ps.BeginInvoke()
    $job.PS = $ps
    $Jobs[$id] = $job
    Write-AppLog "build start $id $($Config.type) $($Config.mc) -> $($Config.dir)"
    return $id
}

function Start-WorldJob([string]$Op, $Params) {
    $id = ([guid]::NewGuid().ToString('N')).Substring(0, 8)
    $lines = [System.Collections.ArrayList]::Synchronized((New-Object System.Collections.ArrayList))
    $job = [hashtable]::Synchronized(@{ Id = $id; Status = 'running'; Step = ''; Lines = $lines; Result = $null; Error = $null; Dir = [string]$Params.dir; Kind = 'world' })
    $ps = [PowerShell]::Create()
    [void]$ps.AddScript({
            param($bf, $job, $op, $p, $root)
            . $bf
            Invoke-WorldTask -Job $job -Op $op -P $p -Root $root
        })
    [void]$ps.AddArgument($BuilderFile); [void]$ps.AddArgument($job); [void]$ps.AddArgument($Op); [void]$ps.AddArgument($Params); [void]$ps.AddArgument($Root)
    $job.Handle = $ps.BeginInvoke()
    $job.PS = $ps
    $Jobs[$id] = $job
    Write-AppLog "world $Op start $id $($Params.dir) $($Params.name)"
    return $id
}

function Test-WorldJobRunning([string]$Dir) {
    foreach ($j in @($Jobs.Values)) { if ($j.Kind -eq 'world' -and $j.Status -eq 'running' -and (Test-SamePath ([string]$j.Dir) $Dir)) { return $true } }
    return $false
}

function Find-Record([string]$Dir) {
    foreach ($r in (Get-ServerRecords $Root)) { if (Test-SamePath ([string]$r.dir) $Dir) { return $r } }
    return $null
}



# ---------- 定期メンテナンス（停止・バックアップ・再起動） ----------
$SchedFile = Join-Path $DataDir 'schedules.json'
$Sched = @{}
$SchedState = @{}
$global:LastTick = Get-Date

function Read-Schedules {
    if (-not (Test-Path -LiteralPath $SchedFile)) { return }
    try {
        $o = [IO.File]::ReadAllText($SchedFile, [Text.Encoding]::UTF8) | ConvertFrom-Json
        foreach ($p in $o.PSObject.Properties) {
            $h = @{}
            foreach ($x in $p.Value.PSObject.Properties) { $h[$x.Name] = $x.Value }
            $Sched[$p.Name] = $h
        }
    } catch { Write-AppLog "schedules.json を読めませんでした: $($_.Exception.Message)" }
}
function Save-Schedules { Write-Utf8 $SchedFile (ConvertTo-Json -InputObject $Sched -Depth 5) }
function Get-SchedConf([string]$Dir) {
    $k = Get-SrvKey $Dir
    if ($Sched.ContainsKey($k)) { return $Sched[$k] }
    return @{ dir = $Dir; enabled = $false; time = '06:00'; warnMin = 5; backup = $true; keep = 7; restart = $true; autoStart = $false; lastRun = ''; lastResult = '' }
}
function Get-StartupLnk { return (Join-Path ([Environment]::GetFolderPath('Startup')) 'Crate (background).lnk') }
function Set-Startup([bool]$On) {
    $lnk = Get-StartupLnk
    if ($On) {
        $sh = New-Object -ComObject WScript.Shell
        $sc = $sh.CreateShortcut($lnk)
        $exe = Join-Path $Root 'Crate.exe'
        if (Test-Path -LiteralPath $exe) { $sc.TargetPath = $exe; $sc.Arguments = '-Background'; $sc.IconLocation = "$exe,0" }
        else {
            $sc.TargetPath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
            $sc.Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$(Join-Path $AppDir 'server.ps1')`" -Background"
        }
        $sc.WorkingDirectory = $Root
        $sc.WindowStyle = 7
        $sc.Description = 'Crate をバックグラウンドで起動（定期メンテナンス用）'
        $sc.Save()
    } else { Remove-Item -LiteralPath $lnk -ErrorAction SilentlyContinue }
}
function Get-NextRun($C) {
    if (-not $C.enabled) { return '' }
    $parts = ([string]$C.time).Split(':')
    if ($parts.Count -lt 2) { return '' }
    $now = Get-Date
    $t = $now.Date.AddHours([int]$parts[0]).AddMinutes([int]$parts[1])
    if ($t -le $now -or [string]$C.lastRun -eq $now.ToString('yyyy-MM-dd')) { $t = $t.AddDays(1) }
    return $t.ToString('M/d HH:mm')
}

function Start-ScheduleRun([string]$Key, [datetime]$Target) {
    $c = $Sched[$Key]
    $c.lastRun = (Get-Date).ToString('yyyy-MM-dd'); $c.lastResult = '実行中'
    Save-Schedules
    $running = Test-ManagedRunning ([string]$c.dir)
    $phase = 'backup'; if ($running) { $phase = 'warn' }
    $SchedState[$Key] = @{ phase = $phase; target = $Target; sent = @{}; wasRunning = $running; stopAt = $null; jobId = $null; backupError = $null }
    Write-AppLog "schedule start $($c.dir) running=$running"
    $srv = Get-ManagedServer ([string]$c.dir)
    if ($srv -and -not $srv.Ended) { Add-SrvLine $srv "[Crate] 定期メンテナンスを始めます（$($Target.ToString('HH:mm')) に停止）" }
}

function Step-ScheduleRun([string]$Key) {
    $c = $Sched[$Key]; $st = $SchedState[$Key]; $dir = [string]$c.dir; $now = Get-Date
    try {
        switch ($st.phase) {
            'warn' {
                $srv = Get-ManagedServer $dir
                if (-not $srv -or $srv.Ended) { $st.phase = 'backup'; return }
                $remain = ($st.target - $now).TotalSeconds
                $marks = @(600, 300, 180, 60, 30, 10, 5, 4, 3, 2, 1)
                foreach ($m in $marks) {
                    if ($remain -le $m -and -not $st.sent.ContainsKey($m)) {
                        foreach ($m2 in $marks) { if ($m2 -ge $m) { $st.sent[$m2] = $true } }
                        $txt = "${m}秒"; if ($m -ge 60) { $txt = "$([int]($m / 60))分" }
                        $what = '停止'; if ($c.restart) { $what = '再起動' }
                        try { Send-ServerCommand $srv "say [自動${what}] あと${txt}で鯖を${what}します" } catch { }
                        break
                    }
                }
                if ($remain -le 0) {
                    $cmd = 'stop'; if ($srv.Type -eq 'velocity') { $cmd = 'shutdown' }
                    Send-ServerCommand $srv $cmd
                    $srv.StopAt = $now; $st.stopAt = $now; $st.phase = 'stopping'
                }
            }
            'stopping' {
                if (-not (Test-ManagedRunning $dir)) { $st.phase = 'backup'; return }
                if (($now - $st.stopAt).TotalSeconds -gt 180) {
                    $srv = Get-ManagedServer $dir
                    try { Start-Process -FilePath 'taskkill.exe' -ArgumentList @('/PID', "$($srv.Proc.Id)", '/T', '/F') -WindowStyle Hidden -Wait } catch { }
                    Add-SrvLine $srv '[Crate] 3分たっても止まらなかったため強制終了しました'
                    $st.stopAt = $now
                }
            }
            'backup' {
                $rec = Find-Record $dir
                if ($c.backup -and $rec -and $rec.type -ne 'velocity') {
                    $level = Get-LevelName $dir
                    if (Test-Path -LiteralPath (Join-Path $dir "$level\level.dat")) {
                        $st.jobId = Start-WorldJob 'backup' @{ dir = $dir; name = $level; auto = $true; keep = [int]$c.keep }
                        $st.phase = 'backingup'
                        return
                    }
                }
                $st.phase = 'start'
            }
            'backingup' {
                $j = $Jobs[$st.jobId]
                if (-not $j -or $j.Status -ne 'running') {
                    if ($j -and $j.Status -eq 'error') { $st.backupError = $j.Error }
                    $st.phase = 'start'
                }
            }
            'start' {
                $rec = Find-Record $dir
                if ($st.wasRunning -and $c.restart -and $rec) { Start-ManagedServer $rec }
                $res = 'OK'; if ($st.backupError) { $res = 'バックアップ失敗: ' + $st.backupError }
                $c.lastResult = $res + '（' + (Get-Date).ToString('HH:mm') + '）'
                Save-Schedules
                [void]$SchedState.Remove($Key)
                Write-AppLog "schedule done $dir $res"
            }
        }
    } catch {
        Write-AppLog "schedule error $dir $($_.Exception.Message)"
        $c.lastResult = 'エラー: ' + $_.Exception.Message
        Save-Schedules
        [void]$SchedState.Remove($Key)
    }
}

function Invoke-SchedulerTick {
    $now = Get-Date
    foreach ($k in @($Sched.Keys)) {
        if ($SchedState.ContainsKey($k)) { Step-ScheduleRun $k; continue }
        $c = $Sched[$k]
        if (-not $c.enabled) { continue }
        $parts = ([string]$c.time).Split(':')
        if ($parts.Count -lt 2) { continue }
        if ([string]$c.lastRun -eq $now.ToString('yyyy-MM-dd')) { continue }
        $target = $now.Date.AddHours([int]$parts[0]).AddMinutes([int]$parts[1])
        if ($now -ge $target.AddMinutes(-[int]$c.warnMin) -and $now -lt $target.AddMinutes(10)) { Start-ScheduleRun $k $target }
    }
}

function Invoke-TickIfDue {
    if (((Get-Date) - $global:LastTick).TotalSeconds -lt 1) { return }
    $global:LastTick = Get-Date
    try { Invoke-SchedulerTick } catch { Write-AppLog "tick error $($_.Exception.Message)" }
}

function Test-KeepAlive {
    foreach ($c in @($Sched.Values)) { if ($c.enabled) { return $true } }
    return ($SchedState.Count -gt 0)
}

# ---------- アプリ内で動かす鯖 ----------
$Servers = @{}
function Get-SrvKey([string]$Dir) { return $Dir.Trim().TrimEnd('\', '/').ToLowerInvariant() }

$ReaderScript = {
    param($reader, $srv)
    while ($null -ne ($line = $reader.ReadLine())) {
        [System.Threading.Monitor]::Enter($srv.Lock)
        try {
            [void]$srv.Lines.Add($line)
            if ($srv.Lines.Count -gt 2500) { $srv.Lines.RemoveRange(0, 500); $srv.Base = $srv.Base + 500 }
        } finally { [System.Threading.Monitor]::Exit($srv.Lock) }
        if ($line -match 'white-?listed|whitelist') {
            $n = $null
            if ($line -match 'name=([A-Za-z0-9_]{2,16})') { $n = $Matches[1] }
            elseif ($line -match 'Disconnecting ([A-Za-z0-9_]{2,16})') { $n = $Matches[1] }
            elseif ($line -match ']: ([A-Za-z0-9_]{2,16}) \(/') { $n = $Matches[1] }
            if ($n -and $line -match 'not|lost connection|Disconnecting') { $srv.Rejected[$n] = (Get-Date).ToString('HH:mm') }
        }
        elseif ($line -match 'UUID of player ([A-Za-z0-9_]{2,16}) is ([0-9a-fA-F-]{32,36})') { $srv.Uuids[$Matches[1]] = $Matches[2] }
        elseif ($line -match ']: (?:\[[^\]]*\] )?([A-Za-z0-9_]{2,16}) joined the game') { $srv.Players[$Matches[1]] = $true; $srv.Rejected.Remove($Matches[1]) }
        elseif ($line -match ']: (?:\[[^\]]*\] )?([A-Za-z0-9_]{2,16}) left the game') { $srv.Players.Remove($Matches[1]) }
        elseif ($line -match ']: ([A-Za-z0-9_]{2,16}) lost connection') { $srv.Players.Remove($Matches[1]) }
        elseif ($line -match 'There are \d+ of a max(?: of)? \d+ players online:(.*)$') {
            $names = @($Matches[1].Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ -match '^[A-Za-z0-9_]{2,16}$' })
            foreach ($k in @($srv.Players.Keys)) { if ($names -notcontains $k) { $srv.Players.Remove($k) } }
            foreach ($n in $names) { $srv.Players[$n] = $true }
        }
        elseif ($line -match 'Done \(\d|Listening on /|Done \[') { $srv.Ready = $true }
    }
}

function Add-SrvLine($Srv, [string]$Line) {
    [System.Threading.Monitor]::Enter($Srv.Lock)
    try { [void]$Srv.Lines.Add($Line) } finally { [System.Threading.Monitor]::Exit($Srv.Lock) }
}

function Get-LaunchCommand($Rec) {
    $dir = [string]$Rec.dir
    $bat = [string]$Rec.startBat
    if (-not $bat) { $bat = Join-Path $dir 'crate-start.bat' }
    if (-not (Test-Path -LiteralPath $bat)) { throw '起動ファイル（crate-start.bat）が見つかりません' }
    $lines = [IO.File]::ReadAllLines($bat, [Text.Encoding]::UTF8)
    $java = 'java'
    foreach ($l in $lines) { if ($l -match '^set "JAVA=(.+)"$') { $java = $Matches[1] } }
    if ($java -ne 'java' -and -not (Test-Path -LiteralPath $java)) { $java = 'java' }
    $enc = '-Dfile.encoding=UTF-8 -Dstdout.encoding=UTF-8 -Dstderr.encoding=UTF-8 -Dsun.stdout.encoding=UTF-8 -Dsun.stderr.encoding=UTF-8'
    foreach ($l in $lines) {
        if ($l.StartsWith('"%JAVA%" ')) { return @{ file = $java; args = "$enc " + $l.Substring(9); mode = 'java' } }
    }
    if (@($lines | Where-Object { $_ -match 'call run\.bat' }).Count -gt 0) {
        $rb = Join-Path $dir 'run.bat'
        if (Test-Path -LiteralPath $rb) {
            foreach ($l in [IO.File]::ReadAllLines($rb)) {
                if ($l -match '^\s*"?java"?\s+(.+)$') { return @{ file = $java; args = "$enc " + ($Matches[1] -replace '%\*', 'nogui'); mode = 'java' } }
            }
        }
    }
    return @{ file = $env:ComSpec; args = "/d /c `"`"$bat`"`""; mode = 'cmd' }
}

function Get-ManagedServer([string]$Dir) {
    $srv = $Servers[(Get-SrvKey $Dir)]
    if ($srv -and $srv.Proc.HasExited -and -not $srv.Ended) {
        $srv.Ended = $true
        $code = ''; try { $code = $srv.Proc.ExitCode } catch { }
        Add-SrvLine $srv "[Crate] 鯖が止まりました（終了コード $code）"
        foreach ($r in $srv.Readers) { try { $r[0].EndInvoke($r[1]) | Out-Null; $r[0].Dispose() } catch { } }
        Write-AppLog "server stopped $($srv.Dir) code=$code"
    }
    return $srv
}

function Test-ManagedRunning([string]$Dir) {
    $srv = Get-ManagedServer $Dir
    return ($srv -and -not $srv.Ended)
}

function Start-ManagedServer($Rec) {
    if (Test-ManagedRunning ([string]$Rec.dir)) { throw 'この鯖はもう動いています' }
    if (Test-WorldJobRunning ([string]$Rec.dir)) { throw 'ワールドの作業中です。終わってから起動してください' }
    $cmd = Get-LaunchCommand $Rec
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $cmd.file
    $psi.Arguments = $cmd.args
    $psi.WorkingDirectory = [string]$Rec.dir
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [Text.Encoding]::UTF8
    $psi.EnvironmentVariables['CRATE_MANAGED'] = '1'
    $p = [System.Diagnostics.Process]::Start($psi)
    $srv = [hashtable]::Synchronized(@{
            Dir = [string]$Rec.dir; Name = [string]$Rec.name; Type = [string]$Rec.type; Proc = $p; Mode = $cmd.mode
            Lines = (New-Object System.Collections.ArrayList); Lock = (New-Object Object); Base = 0
            Players = [hashtable]::Synchronized(@{}); Rejected = [hashtable]::Synchronized(@{}); Uuids = [hashtable]::Synchronized(@{}); Ready = $false; Started = (Get-Date); StopAt = $null; Ended = $false
            Readers = (New-Object System.Collections.ArrayList)
        })
    Add-SrvLine $srv "[Crate] 起動しています… ($([IO.Path]::GetFileName($cmd.file)))"
    foreach ($stream in @($p.StandardOutput, $p.StandardError)) {
        $ps = [PowerShell]::Create()
        [void]$ps.AddScript($ReaderScript).AddArgument($stream).AddArgument($srv)
        [void]$srv.Readers.Add(@($ps, $ps.BeginInvoke()))
    }
    $Servers[(Get-SrvKey ([string]$Rec.dir))] = $srv
    Write-AppLog "server start $($Rec.dir) pid=$($p.Id) mode=$($cmd.mode)"
}

function Send-ServerCommand($Srv, [string]$Command, [switch]$Quiet) {
    $bytes = [Text.Encoding]::UTF8.GetBytes($Command + "`r`n")
    $st = $Srv.Proc.StandardInput.BaseStream
    $st.Write($bytes, 0, $bytes.Length); $st.Flush()
    if (-not $Quiet) { Add-SrvLine $Srv "> $Command" }
}

function Get-RunningSummary {
    $out = New-Object System.Collections.Generic.List[object]
    foreach ($k in @($Servers.Keys)) {
        $s = Get-ManagedServer $Servers[$k].Dir
        if ($s -and -not $s.Ended) { $out.Add(@{ dir = $s.Dir; name = $s.Name; ready = [bool]$s.Ready; players = $s.Players.Count }) }
    }
    return , $out
}

function Read-Query([string]$RawUrl) {
    $h = @{}
    $i = $RawUrl.IndexOf('?')
    if ($i -lt 0) { return $h }
    foreach ($pair in $RawUrl.Substring($i + 1).Split('&')) {
        if (-not $pair) { continue }
        $kv = $pair.Split('=', 2)
        $k = [Uri]::UnescapeDataString($kv[0].Replace('+', ' '))
        $v = ''; if ($kv.Count -gt 1) { $v = [Uri]::UnescapeDataString($kv[1].Replace('+', ' ')) }
        $h[$k] = $v
    }
    return $h
}

# ---------- ルーティング ----------
function Invoke-Route($Ctx) {
    $req = $Ctx.Request
    $path = $req.Url.AbsolutePath
    $method = $req.HttpMethod
    # HttpListener の QueryString は日本語を Shift_JIS として読んでしまうので、自分で UTF-8 として読む
    $q = Read-Query $req.RawUrl

    if ($path -eq '/alive') { Send-Json $Ctx @{ ok = $true; app = 'Crate' }; return }
    if ($path -eq '/reopen') {
        if ($global:EdgeProc -and -not $global:EdgeProc.HasExited) {
            # すでに開いていれば前に出すだけ
            try { Add-Type -AssemblyName Microsoft.VisualBasic; [Microsoft.VisualBasic.Interaction]::AppActivate($global:EdgeProc.Id) } catch { }
        } else { Open-AppWindow "http://localhost:$Port/" }
        $global:LastPing = Get-Date
        Send-Json $Ctx @{ ok = $true }; return
    }
    if ($path -eq '/favicon.ico') { Send-Bytes $Ctx ([IO.File]::ReadAllBytes((Join-Path $AppDir 'crate.ico'))) 'image/x-icon'; return }
    if ($path -eq '/icon.png') { Send-Bytes $Ctx ([IO.File]::ReadAllBytes((Join-Path $AppDir 'ui\icon.png'))) 'image/png'; return }
    if ($path -eq '/' -or $path -eq '/index.html') {
        $global:LastPing = Get-Date
        $html = [IO.File]::ReadAllText((Join-Path $AppDir 'ui\index.html'), [Text.Encoding]::UTF8).Replace('__CRATE_TOKEN__', $Token)
        Send-Bytes $Ctx ([Text.Encoding]::UTF8.GetBytes($html)) 'text/html; charset=utf-8'
        return
    }
    if (-not $path.StartsWith('/api/')) { Send-Json $Ctx @{ error = 'not found' } 404; return }
    if ($req.Headers['X-Crate-Token'] -ne $Token) { Send-Json $Ctx @{ error = 'forbidden' } 403; return }
    $global:LastPing = Get-Date

    switch ("$method $path") {
        'GET /api/ping' { Send-Json $Ctx @{ ok = $true }; return }
        'GET /api/info' {
            Send-Json $Ctx @{ app = 'Crate'; version = $AppInfo.version; author = $AppInfo.author; repo = $AppInfo.repo; homepage = $AppInfo.homepage; license = $AppInfo.license; ramGb = $RamGb; defaultDir = $DefaultDir; computer = $env:COMPUTERNAME }
            return
        }
        'GET /api/versions' { Send-Json $Ctx @{ items = (Get-McVersions ([string]$q['type'])) }; return }
        'GET /api/loaders' { Send-Json $Ctx @{ items = (Get-LoaderVersions ([string]$q['type']) ([string]$q['mc'])) }; return }
        'GET /api/servers' {
            $out = New-Object System.Collections.Generic.List[object]
            foreach ($r in (Get-ServerRecords $Root)) {
                $h = @{}; foreach ($p in $r.PSObject.Properties) { $h[$p.Name] = $p.Value }
                $h.exists = (Test-Path -LiteralPath ([string]$r.dir))
                $ms = Get-ManagedServer ([string]$r.dir)
                $h.running = [bool]($ms -and -not $ms.Ended)
                $h.ready = [bool]($h.running -and $ms.Ready)
                $h.players = $(if ($h.running) { $ms.Players.Count } else { 0 })
                $out.Add($h)
            }
            Send-Json $Ctx @{ items = $out; running = (Get-RunningSummary) }; return
        }
        'POST /api/pick-folder' {
            $b = Read-Body $Ctx
            Send-Json $Ctx @{ path = (Show-FolderPicker ([string]$b.initial)) }; return
        }
        'POST /api/pick-files' { Send-Json $Ctx @{ paths = (Show-FilePicker ([string]$q['kind'])) }; return }
        'POST /api/upload' {
            $name = [IO.Path]::GetFileName([string]$q['name'])
            if (-not $name -or $name -notmatch '\.(jar|mrpack|zip)$') { Send-Json $Ctx @{ error = 'jar / mrpack / zip だけ追加できます' } 400; return }
            $d = Join-Path $DataDir ('uploads\' + ([guid]::NewGuid().ToString('N')).Substring(0, 8))
            New-Item -ItemType Directory -Force -Path $d | Out-Null
            $dest = Join-Path $d $name
            $fs = [IO.File]::Create($dest)
            try { $req.InputStream.CopyTo($fs) } finally { $fs.Close() }
            Send-Json $Ctx @{ path = $dest; name = $name }; return
        }
        'POST /api/mrpack-info' {
            $b = Read-Body $Ctx
            $i = Read-Mrpack ([string]$b.path)
            Send-Json $Ctx @{ name = $i.name; version = $i.version; mc = $i.mc; type = $i.type; loader = $i.loader; serverFiles = $i.serverFiles }; return
        }
        'POST /api/build' {
            $b = Read-Body $Ctx
            if (-not $b.dir -or -not $b.name) { Send-Json $Ctx @{ error = '名前と保存先が必要です' } 400; return }
            Send-Json $Ctx @{ jobId = (Start-BuildJob $b) }; return
        }
        'GET /api/job' {
            $job = $Jobs[[string]$q['id']]
            if (-not $job) { Send-Json $Ctx @{ error = 'job not found' } 404; return }
            $from = [int]$q['from']
            $arr = $job.Lines.ToArray()
            $new = New-Object System.Collections.Generic.List[object]
            for ($i = $from; $i -lt $arr.Length; $i++) { $new.Add($arr[$i]) }
            if ($job.Status -ne 'running' -and $job.PS) {
                try { $job.PS.EndInvoke($job.Handle) | Out-Null } catch { }
                $job.PS.Dispose(); $job.PS = $null
                Write-AppLog "build end $($job.Id) $($job.Status) $($job.Error)"
            }
            Send-Json $Ctx @{ status = $job.Status; step = $job.Step; lines = $new; next = $arr.Length; result = $job.Result; error = $job.Error }
            return
        }
        'POST /api/open-folder' {
            $b = Read-Body $Ctx
            $r = Find-Record ([string]$b.dir)
            if (-not $r) { Send-Json $Ctx @{ error = '一覧にない鯖です' } 400; return }
            Start-Process -FilePath 'explorer.exe' -ArgumentList "`"$($r.dir)`""
            Send-Json $Ctx @{ ok = $true }; return
        }
        'POST /api/start-server' {
            $b = Read-Body $Ctx
            $r = Find-Record ([string]$b.dir)
            if (-not $r) { Send-Json $Ctx @{ error = '一覧にない鯖です' } 400; return }
            if (-not (Test-Path -LiteralPath ([string]$r.startBat))) { Send-Json $Ctx @{ error = '起動ファイル（crate-start.bat）が見つかりません' } 400; return }
            if (Test-ManagedRunning ([string]$r.dir)) { Send-Json $Ctx @{ error = 'この鯖はアプリ内で動いています' } 400; return }
            Start-Process -FilePath ([string]$r.startBat) -WorkingDirectory ([string]$r.dir)
            Send-Json $Ctx @{ ok = $true }; return
        }
        'POST /api/server/start' {
            $b = Read-Body $Ctx
            $r = Find-Record ([string]$b.dir)
            if (-not $r) { Send-Json $Ctx @{ error = '一覧にない鯖です' } 400; return }
            Start-ManagedServer $r
            Send-Json $Ctx @{ ok = $true }; return
        }
        'POST /api/server/command' {
            $b = Read-Body $Ctx
            $srv = Get-ManagedServer ([string]$b.dir)
            if (-not $srv -or $srv.Ended) { Send-Json $Ctx @{ error = '鯖が動いていません' } 400; return }
            $c = ([string]$b.command).Trim()
            if ($c.StartsWith('/')) { $c = $c.Substring(1) }
            if ($c) {
                Send-ServerCommand $srv $c
                if ($c -match '^whitelist add ([A-Za-z0-9_]{2,16})') { $srv.Rejected.Remove($Matches[1]) }
            }
            Send-Json $Ctx @{ ok = $true }; return
        }
        'POST /api/server/stop' {
            $b = Read-Body $Ctx
            $srv = Get-ManagedServer ([string]$b.dir)
            if (-not $srv -or $srv.Ended) { Send-Json $Ctx @{ error = '鯖が動いていません' } 400; return }
            $c = 'stop'; if ($srv.Type -eq 'velocity') { $c = 'shutdown' }
            Send-ServerCommand $srv $c
            $srv.StopAt = Get-Date
            Send-Json $Ctx @{ ok = $true }; return
        }
        'POST /api/server/kill' {
            $b = Read-Body $Ctx
            $srv = Get-ManagedServer ([string]$b.dir)
            if (-not $srv -or $srv.Ended) { Send-Json $Ctx @{ error = '鯖が動いていません' } 400; return }
            try { Start-Process -FilePath 'taskkill.exe' -ArgumentList @('/PID', "$($srv.Proc.Id)", '/T', '/F') -WindowStyle Hidden -Wait } catch { try { $srv.Proc.Kill() } catch { } }
            Add-SrvLine $srv '[Crate] 強制終了しました（保存されていない変更は失われた可能性があります）'
            Send-Json $Ctx @{ ok = $true }; return
        }
        'GET /api/server/log' {
            $dir = [string]$q['dir']
            $srv = Get-ManagedServer $dir
            if (-not $srv) { Send-Json $Ctx @{ status = 'stopped'; lines = @(); next = 0; players = @(); rejected = @(); ready = $false }; return }
            # .batの pause で止まらないよう、停止後は改行を送る（cmd 経由で起動したときだけ）
            if (-not $srv.Ended -and $srv.Mode -eq 'cmd' -and $srv.StopAt -and ((Get-Date) - $srv.StopAt).TotalSeconds -gt 5) {
                try { Send-ServerCommand $srv '' -Quiet } catch { }
            }
            $from = [int]$q['from']
            [System.Threading.Monitor]::Enter($srv.Lock)
            try { $base = $srv.Base; $arr = $srv.Lines.ToArray() } finally { [System.Threading.Monitor]::Exit($srv.Lock) }
            if ($from -lt $base) { $from = $base }
            $new = New-Object System.Collections.Generic.List[string]
            for ($i = $from - $base; $i -lt $arr.Length; $i++) { $new.Add([string]$arr[$i]) }
            $pl = New-Object System.Collections.Generic.List[string]
            foreach ($k in @($srv.Players.Keys | Sort-Object)) { $pl.Add([string]$k) }
            $rj = New-Object System.Collections.Generic.List[object]
            foreach ($k in @($srv.Rejected.Keys | Sort-Object)) { $rj.Add(@{ name = [string]$k; at = [string]$srv.Rejected[$k] }) }
            Send-Json $Ctx @{
                status = $(if ($srv.Ended) { 'stopped' } else { 'running' }); ready = [bool]$srv.Ready; stopping = [bool]$srv.StopAt
                lines = $new; next = $base + $arr.Length; players = $pl; rejected = $rj
                uptime = [int]((Get-Date) - $srv.Started).TotalSeconds; type = $srv.Type
            }
            return
        }
        'GET /api/server/info' {
            $dir = [string]$q['dir']
            $r = Find-Record $dir
            if (-not $r) { Send-Json $Ctx @{ error = '一覧にない鯖です' } 400; return }
            $d = [string]$r.dir
            $wl = New-Object System.Collections.Generic.List[object]
            $ops = New-Object System.Collections.Generic.List[string]
            try {
                $f = Join-Path $d 'whitelist.json'
                if (Test-Path -LiteralPath $f) { foreach ($x in @(([IO.File]::ReadAllText($f, [Text.Encoding]::UTF8)) | ConvertFrom-Json)) { foreach ($y in @($x)) { if ($y.name) { $wl.Add(@{ name = [string]$y.name; uuid = [string]$y.uuid }) } } } }
            } catch { }
            try {
                $f = Join-Path $d 'ops.json'
                if (Test-Path -LiteralPath $f) { foreach ($x in @(([IO.File]::ReadAllText($f, [Text.Encoding]::UTF8)) | ConvertFrom-Json)) { foreach ($y in @($x)) { if ($y.name) { $ops.Add([string]$y.name) } } } }
            } catch { }
            $enabled = $false
            try {
                $f = Join-Path $d 'server.properties'
                if (Test-Path -LiteralPath $f) { foreach ($l in [IO.File]::ReadAllLines($f)) { if ($l -match '^white-list=(\w+)') { $enabled = ($Matches[1] -eq 'true') } } }
            } catch { }
            $uu = @{}
            $ms = Get-ManagedServer $d
            if ($ms) { foreach ($k in @($ms.Uuids.Keys)) { $uu[[string]$k] = [string]$ms.Uuids[$k] } }
            Send-Json $Ctx @{ whitelist = $wl; ops = $ops; whitelistOn = $enabled; uuids = $uu }; return
        }
        'POST /api/server/dismiss' {
            $b = Read-Body $Ctx
            $srv = Get-ManagedServer ([string]$b.dir)
            if ($srv) { $srv.Rejected.Remove([string]$b.name) }
            Send-Json $Ctx @{ ok = $true }; return
        }
        'GET /api/worlds' {
            $r = Find-Record ([string]$q['dir'])
            if (-not $r) { Send-Json $Ctx @{ error = '一覧にない鯖です' } 400; return }
            $i = Get-WorldInfo ([string]$r.dir)
            $i.running = (Test-ManagedRunning ([string]$r.dir))
            $i.busy = (Test-WorldJobRunning ([string]$r.dir))
            $i.mc = [string]$r.mc
            Send-Json $Ctx $i; return
        }
        'POST /api/worlds/switch' {
            $b = Read-Body $Ctx
            $r = Find-Record ([string]$b.dir)
            if (-not $r) { Send-Json $Ctx @{ error = '一覧にない鯖です' } 400; return }
            if (Test-ManagedRunning ([string]$r.dir)) { Send-Json $Ctx @{ error = '鯖を停止してから切り替えてください' } 400; return }
            $n = [string]$b.name
            if (-not (Test-WorldName $n) -or -not (Test-Path -LiteralPath (Join-Path ([string]$r.dir) "$n\level.dat"))) { Send-Json $Ctx @{ error = 'そのワールドが見つかりません' } 400; return }
            Set-ServerProps ([string]$r.dir) @{ 'level-name' = $n }
            Send-Json $Ctx @{ ok = $true }; return
        }
        'POST /api/worlds/new' {
            $b = Read-Body $Ctx
            $r = Find-Record ([string]$b.dir)
            if (-not $r) { Send-Json $Ctx @{ error = '一覧にない鯖です' } 400; return }
            if (Test-ManagedRunning ([string]$r.dir)) { Send-Json $Ctx @{ error = '鯖を停止してから作ってください' } 400; return }
            $n = ([string]$b.name).Trim()
            if (-not (Test-WorldName $n)) { Send-Json $Ctx @{ error = 'ワールド名に使えない文字があります（\ / : * ? " < > | は使えません）' } 400; return }
            if (Test-Path -LiteralPath (Join-Path ([string]$r.dir) $n)) { Send-Json $Ctx @{ error = '同じ名前のフォルダがすでにあります' } 400; return }
            Set-ServerProps ([string]$r.dir) @{ 'level-name' = $n; 'level-seed' = ([string]$b.seed).Trim(); 'level-type' = (Get-LevelTypeValue ([string]$r.mc) ([string]$b.levelType)) }
            Send-Json $Ctx @{ ok = $true }; return
        }
        'POST /api/worlds/task' {
            $b = Read-Body $Ctx
            $r = Find-Record ([string]$b.dir)
            if (-not $r) { Send-Json $Ctx @{ error = '一覧にない鯖です' } 400; return }
            if (Test-ManagedRunning ([string]$r.dir)) { Send-Json $Ctx @{ error = '鯖を停止してから操作してください' } 400; return }
            if (Test-WorldJobRunning ([string]$r.dir)) { Send-Json $Ctx @{ error = '別のワールド作業が動いています' } 400; return }
            $op = [string]$b.op
            if ($op -notin @('backup', 'reset', 'restore', 'import', 'delete')) { Send-Json $Ctx @{ error = '不明な操作です' } 400; return }
            if ($op -in @('backup', 'reset', 'delete') -and -not (Test-WorldName ([string]$b.name))) { Send-Json $Ctx @{ error = 'ワールド名が正しくありません' } 400; return }
            $params = @{ dir = [string]$r.dir; name = [string]$b.name; seedMode = [string]$b.seedMode; seed = [string]$b.seed; backup = [bool]$b.backup; file = [string]$b.file; source = [string]$b.source; switch = [bool]$b.switch }
            Send-Json $Ctx @{ jobId = (Start-WorldJob $op $params) }; return
        }
        'POST /api/worlds/delete-backup' {
            $b = Read-Body $Ctx
            $r = Find-Record ([string]$b.dir)
            if (-not $r) { Send-Json $Ctx @{ error = '一覧にない鯖です' } 400; return }
            $f = Join-Path ([string]$r.dir) ('backups\' + [IO.Path]::GetFileName([string]$b.file))
            if (-not ($f -like '*.zip') -or -not (Test-Path -LiteralPath $f)) { Send-Json $Ctx @{ error = 'バックアップが見つかりません' } 400; return }
            Remove-ToRecycle $f
            Send-Json $Ctx @{ ok = $true }; return
        }
        'POST /api/pick-world-folder' {
            $owner = New-Owner
            $d = New-Object System.Windows.Forms.FolderBrowserDialog
            $d.Description = '取り込むワールドのフォルダを選んでください（.minecraft\saves の中の各ワールド）'
            $saves = Join-Path $env:APPDATA '.minecraft\saves'
            if (Test-Path -LiteralPath $saves) { $d.SelectedPath = $saves }
            try { $res = $null; if ($d.ShowDialog($owner) -eq 'OK') { $res = $d.SelectedPath } } finally { $d.Dispose(); $owner.Dispose() }
            Send-Json $Ctx @{ path = $res }; return
        }
        'GET /api/mods' {
            $r = Find-Record ([string]$q['dir'])
            if (-not $r) { Send-Json $Ctx @{ error = '一覧にない鯖です' } 400; return }
            $items = Get-ModList ([string]$r.dir) ([string]$r.type) ([string]$r.mc) -Refresh:([string]$q['refresh'] -eq '1')
            $folder = Get-ModFolderName ([string]$r.type); if ($r.type -eq 'cfpack') { $folder = 'mods' }
            Send-Json $Ctx @{ items = $items; folder = $folder; type = [string]$r.type; mc = [string]$r.mc; running = (Test-ManagedRunning ([string]$r.dir)); busy = (Test-WorldJobRunning ([string]$r.dir)) }
            return
        }
        'POST /api/mods/toggle' {
            $b = Read-Body $Ctx
            $r = Find-Record ([string]$b.dir)
            if (-not $r) { Send-Json $Ctx @{ error = '一覧にない鯖です' } 400; return }
            if (Test-ManagedRunning ([string]$r.dir)) { Send-Json $Ctx @{ error = '鯖を停止してから変更してください' } 400; return }
            $folder = Get-ModFolderName ([string]$r.type); if ($r.type -eq 'cfpack') { $folder = 'mods' }
            $f = Join-Path ([string]$r.dir) ("$folder\" + [IO.Path]::GetFileName([string]$b.file))
            if (-not (Test-Path -LiteralPath $f)) { Send-Json $Ctx @{ error = 'ファイルが見つかりません' } 400; return }
            if ($f.EndsWith('.disabled')) { $new = $f.Substring(0, $f.Length - 9) } else { $new = "$f.disabled" }
            Move-Item -LiteralPath $f -Destination $new
            Send-Json $Ctx @{ ok = $true }; return
        }
        'POST /api/mods/delete' {
            $b = Read-Body $Ctx
            $r = Find-Record ([string]$b.dir)
            if (-not $r) { Send-Json $Ctx @{ error = '一覧にない鯖です' } 400; return }
            if (Test-ManagedRunning ([string]$r.dir)) { Send-Json $Ctx @{ error = '鯖を停止してから変更してください' } 400; return }
            $folder = Get-ModFolderName ([string]$r.type); if ($r.type -eq 'cfpack') { $folder = 'mods' }
            $f = Join-Path ([string]$r.dir) ("$folder\" + [IO.Path]::GetFileName([string]$b.file))
            if (-not (Test-Path -LiteralPath $f)) { Send-Json $Ctx @{ error = 'ファイルが見つかりません' } 400; return }
            Remove-ToRecycle $f
            Send-Json $Ctx @{ ok = $true }; return
        }
        'POST /api/mods/add-files' {
            $b = Read-Body $Ctx
            $r = Find-Record ([string]$b.dir)
            if (-not $r) { Send-Json $Ctx @{ error = '一覧にない鯖です' } 400; return }
            if (Test-ManagedRunning ([string]$r.dir)) { Send-Json $Ctx @{ error = '鯖を停止してから追加してください' } 400; return }
            $folder = Get-ModFolderName ([string]$r.type); if ($r.type -eq 'cfpack') { $folder = 'mods' }
            if (-not $folder) { Send-Json $Ctx @{ error = 'この鯖にはMOD・プラグインを入れられません' } 400; return }
            $target = Join-Path ([string]$r.dir) $folder
            New-Item -ItemType Directory -Force -Path $target | Out-Null
            $n = 0
            foreach ($pth in @($b.paths)) { if ($pth -and ([string]$pth).EndsWith('.jar') -and (Test-Path -LiteralPath ([string]$pth))) { Copy-Item -LiteralPath ([string]$pth) -Destination $target -Force; $n++ } }
            Send-Json $Ctx @{ ok = $true; added = $n }; return
        }
        'POST /api/mods/task' {
            $b = Read-Body $Ctx
            $r = Find-Record ([string]$b.dir)
            if (-not $r) { Send-Json $Ctx @{ error = '一覧にない鯖です' } 400; return }
            if (Test-ManagedRunning ([string]$r.dir)) { Send-Json $Ctx @{ error = '鯖を停止してから変更してください' } 400; return }
            if (Test-WorldJobRunning ([string]$r.dir)) { Send-Json $Ctx @{ error = '別の作業が動いています' } 400; return }
            $folder = Get-ModFolderName ([string]$r.type); if ($r.type -eq 'cfpack') { $folder = 'mods' }
            $op = [string]$b.op
            if ($op -eq 'update') { $params = @{ dir = [string]$r.dir; folder = $folder; items = @($b.items) }; $jid = Start-WorldJob 'modupdate' $params }
            elseif ($op -eq 'add') { $params = @{ dir = [string]$r.dir; type = [string]$r.type; mc = [string]$r.mc; mods = @($b.mods) }; $jid = Start-WorldJob 'modadd' $params }
            else { Send-Json $Ctx @{ error = '不明な操作です' } 400; return }
            Send-Json $Ctx @{ jobId = $jid }; return
        }
        'GET /api/schedule' {
            $r = Find-Record ([string]$q['dir'])
            if (-not $r) { Send-Json $Ctx @{ error = '一覧にない鯖です' } 400; return }
            $c = Get-SchedConf ([string]$r.dir)
            $st = $SchedState[(Get-SrvKey ([string]$r.dir))]
            $phase = ''; if ($st) { $phase = [string]$st.phase }
            Send-Json $Ctx @{ conf = $c; next = (Get-NextRun $c); phase = $phase; startup = (Test-Path -LiteralPath (Get-StartupLnk)); type = [string]$r.type }
            return
        }
        'POST /api/schedule' {
            $b = Read-Body $Ctx
            $r = Find-Record ([string]$b.dir)
            if (-not $r) { Send-Json $Ctx @{ error = '一覧にない鯖です' } 400; return }
            $t = [string]$b.time
            if ($t -notmatch '^([01]?\d|2[0-3]):[0-5]\d$') { Send-Json $Ctx @{ error = '時刻の形が正しくありません' } 400; return }
            $old = Get-SchedConf ([string]$r.dir)
            $c = @{
                dir = [string]$r.dir; enabled = [bool]$b.enabled; time = $t; warnMin = [int]$b.warnMin; backup = [bool]$b.backup
                keep = [Math]::Max(1, [int]$b.keep); restart = [bool]$b.restart; autoStart = [bool]$b.autoStart
                lastRun = [string]$old.lastRun; lastResult = [string]$old.lastResult
            }
            # 今日の時刻をまだ過ぎていなければ今日から動くように
            if ($old.time -ne $t) { $c.lastRun = '' }
            $Sched[(Get-SrvKey ([string]$r.dir))] = $c
            Save-Schedules
            if ($null -ne $b.startup) { Set-Startup ([bool]$b.startup) }
            Send-Json $Ctx @{ ok = $true; next = (Get-NextRun $c) }; return
        }
        'POST /api/schedule/run' {
            $b = Read-Body $Ctx
            $r = Find-Record ([string]$b.dir)
            if (-not $r) { Send-Json $Ctx @{ error = '一覧にない鯖です' } 400; return }
            $k = Get-SrvKey ([string]$r.dir)
            if ($SchedState.ContainsKey($k)) { Send-Json $Ctx @{ error = 'もう実行中です' } 400; return }
            if (-not $Sched.ContainsKey($k)) { $Sched[$k] = Get-SchedConf ([string]$r.dir) }
            $saveLast = [string]$Sched[$k].lastRun
            Start-ScheduleRun $k ((Get-Date).AddSeconds(30))
            $Sched[$k].lastRun = $saveLast; Save-Schedules
            Send-Json $Ctx @{ ok = $true }; return
        }
        'GET /api/update-check' {
            if (-not $AppInfo.repo) { Send-Json $Ctx @{ enabled = $false }; return }
            $c = $global:UpdateCache
            if (-not $c -or [string]$q['force'] -eq '1' -or ((Get-Date) - $c.at).TotalHours -gt 6) {
                try {
                    $r = Get-Json "https://api.github.com/repos/$($AppInfo.repo)/releases/latest"
                    $tag = ([string]$r.tag_name).TrimStart('v', 'V')
                    $c = @{ at = (Get-Date); latest = $tag; url = [string]$r.html_url; notes = [string]$r.body; error = '' }
                } catch { $c = @{ at = (Get-Date); latest = ''; url = ''; notes = ''; error = $_.Exception.Message } }
                $global:UpdateCache = $c
            }
            $newer = $false
            if ($c.latest) { $newer = (Get-VerKey $c.latest) -gt (Get-VerKey $AppInfo.version) }
            Send-Json $Ctx @{ enabled = $true; current = $AppInfo.version; latest = $c.latest; newer = $newer; url = $c.url; notes = $c.notes; error = $c.error }
            return
        }
        'GET /api/settings' {
            $f = Join-Path $DataDir 'settings.json'
            $theme = 'night'
            if (Test-Path -LiteralPath $f) { try { $o = [IO.File]::ReadAllText($f, [Text.Encoding]::UTF8) | ConvertFrom-Json; if ($o.theme) { $theme = [string]$o.theme } } catch { } }
            Send-Json $Ctx @{ theme = $theme }; return
        }
        'POST /api/settings' {
            $b = Read-Body $Ctx
            $t = [string]$b.theme
            if ($t -notin @('night', 'moon', 'abyss', 'block', 'thread')) { Send-Json $Ctx @{ error = '不明なテーマです' } 400; return }
            Write-Utf8 (Join-Path $DataDir 'settings.json') (ConvertTo-Json -InputObject @{ theme = $t } -Compress)
            Send-Json $Ctx @{ ok = $true }; return
        }
        'POST /api/quit' {
            $running = @((Get-RunningSummary) | ForEach-Object { $_.name })
            $b = Read-Body $Ctx
            if ($running.Count -gt 0 -and -not [bool]$b.force) { Send-Json $Ctx @{ error = 'running'; running = $running } 409; return }
            foreach ($k in @($Servers.Keys)) {
                $srv = Get-ManagedServer $Servers[$k].Dir
                if ($srv -and -not $srv.Ended) { try { $c = 'stop'; if ($srv.Type -eq 'velocity') { $c = 'shutdown' }; Send-ServerCommand $srv $c; $srv.StopAt = Get-Date } catch { } }
            }
            $global:QuitRequested = $true
            $global:QuitAt = Get-Date
            Send-Json $Ctx @{ ok = $true; stopping = $running.Count }; return
        }
        'POST /api/forget-server' {
            $b = Read-Body $Ctx
            $target = [string]$b.dir
            if (Test-ManagedRunning $target) { Send-Json $Ctx @{ error = '動いている鯖は外せません。先に停止してください' } 400; return }
            $list = Get-ServerRecords $Root
            $keep = New-Object System.Collections.Generic.List[object]
            $removed = 0
            foreach ($r in $list) { if (Test-SamePath ([string]$r.dir) $target) { $removed++ } else { $keep.Add($r) } }
            Save-ServerRecords $Root $keep
            $after = (Get-ServerRecords $Root).Count
            Write-AppLog "forget '$target' removed=$removed before=$($list.Count) after=$after"
            if ($removed -eq 0) { Send-Json $Ctx @{ error = "一覧の中に見つかりませんでした: $target" } 400; return }
            Send-Json $Ctx @{ ok = $true; removed = $removed; left = $after }; return
        }
    }
    Send-Json $Ctx @{ error = 'not found' } 404
}

# ---------- メインループ ----------
$global:LastPing = (Get-Date).AddSeconds(60)
Write-AppLog "started on port $Port background=$Background"
Read-Schedules
foreach ($c in @($Sched.Values)) {
    if ($c.autoStart) {
        $rec = Find-Record ([string]$c.dir)
        if ($rec) { try { Start-ManagedServer $rec } catch { Write-AppLog "autostart failed $($c.dir): $($_.Exception.Message)" } }
    }
}
if (-not $Background) { Open-AppWindow "http://localhost:$Port/" }
try {
    while ($listener.IsListening) {
        $ar = $listener.BeginGetContext($null, $null)
        while (-not $ar.AsyncWaitHandle.WaitOne(1000)) {
            Invoke-TickIfDue
            $running = @($Jobs.Values | Where-Object { $_.Status -eq 'running' }).Count + (Get-RunningSummary).Count
            if ($global:QuitRequested) {
                # 終了ボタン：鯖が止まるのを最大60秒待ってから終わる
                if ($running -eq 0 -or ((Get-Date) - $global:QuitAt).TotalSeconds -gt 60) { $listener.Stop(); break }
                continue
            }
            if (Test-KeepAlive) { continue }
            $idle = ((Get-Date) - $global:LastPing).TotalSeconds
            $limit = 150
            if ($global:EdgeProc) {
                # 専用ウィンドウが開いている間は終わらない。閉じたら少し待って終わる
                if (-not $global:EdgeProc.HasExited) { continue }
                $limit = 20
            }
            if ($idle -gt $limit -and $running -eq 0) { $listener.Stop(); break }
        }
        if (-not $listener.IsListening) { break }
        $ctx = $listener.EndGetContext($ar)
        Invoke-TickIfDue
        try { Invoke-Route $ctx }
        catch {
            Write-AppLog "ERROR $($ctx.Request.Url.AbsolutePath): $($_.Exception.Message) $($_.ScriptStackTrace)"
            try { Send-Json $ctx @{ error = $_.Exception.Message } 500 } catch { }
        }
    }
} finally {
    Remove-Item -LiteralPath $PortFile -ErrorAction SilentlyContinue
    Write-AppLog 'stopped'
}
