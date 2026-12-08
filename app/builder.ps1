# Crate - 鯖を組み立てる処理（画面サーバーと作成ジョブの両方から読み込む）

$global:CrateVersion = '1.0.0'; $global:CrateRepo = ''
try {
    $vf = Join-Path $PSScriptRoot 'version.json'
    if (Test-Path -LiteralPath $vf) {
        $vj0 = [IO.File]::ReadAllText($vf, [Text.Encoding]::UTF8) | ConvertFrom-Json
        if ($vj0.version) { $global:CrateVersion = [string]$vj0.version }
        if ($vj0.repo) { $global:CrateRepo = [string]$vj0.repo }
    }
} catch { }
# 外部API（Modrinth・PaperMC など）に「どのツールからか」を名乗る
$global:CrateUA = "Crate/$($global:CrateVersion) (Minecraft server builder for Windows"
if ($global:CrateRepo) { $global:CrateUA += "; +https://github.com/$($global:CrateRepo)" }
$global:CrateUA += ')'
if (-not $global:CrateCache) { $global:CrateCache = @{} }
$global:CrateJob = $null

function Initialize-Net {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $global:ProgressPreference = 'SilentlyContinue'
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
}

# ---------- 共通 ----------
function Write-Utf8([string]$Path, [string]$Text) {
    [IO.File]::WriteAllText($Path, $Text, (New-Object Text.UTF8Encoding $false))
}

function Write-JobLog([string]$Message, [string]$Kind = 'info') {
    if ($global:CrateJob) {
        [void]$global:CrateJob.Lines.Add(@{ t = (Get-Date).ToString('HH:mm:ss'); k = $Kind; m = $Message })
    }
}

function Set-Step([string]$Name) {
    if ($global:CrateJob) { $global:CrateJob.Step = $Name }
    Write-JobLog $Name 'step'
}

function New-WebClient {
    $wc = New-Object System.Net.WebClient
    $wc.Headers['User-Agent'] = $global:CrateUA
    $wc.Encoding = [System.Text.Encoding]::UTF8
    return $wc
}

function Get-Text([string]$Url) {
    $wc = New-WebClient
    try { return $wc.DownloadString($Url) } finally { $wc.Dispose() }
}

function Get-Json([string]$Url, [switch]$Cache) {
    if ($Cache -and $global:CrateCache.ContainsKey($Url)) { return $global:CrateCache[$Url] }
    $obj = (Get-Text $Url) | ConvertFrom-Json
    if ($Cache) { $global:CrateCache[$Url] = $obj }
    return $obj
}

function Post-Json([string]$Url, $Body) {
    $wc = New-WebClient
    $wc.Headers['Content-Type'] = 'application/json'
    try { $txt = $wc.UploadString($Url, 'POST', (ConvertTo-Json -InputObject $Body -Depth 6 -Compress)) } finally { $wc.Dispose() }
    return ($txt | ConvertFrom-Json)
}

function Save-Url([string]$Url, [string]$Path) {
    $parent = Split-Path -Parent $Path
    if ($parent -and -not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
    $tmp = "$Path.part"
    $wc = New-WebClient
    try { $wc.DownloadFile($Url, $tmp) } finally { $wc.Dispose() }
    Move-Item -LiteralPath $tmp -Destination $Path -Force
}

function Get-VerKey([string]$v) {
    $main = ($v -split '[-+ ]')[0]
    $nums = New-Object System.Collections.Generic.List[long]
    foreach ($m in [regex]::Matches($main, '\d+')) { $nums.Add([long]$m.Value) }
    while ($nums.Count -lt 5) { $nums.Add(0) }
    $parts = for ($i = 0; $i -lt 5; $i++) { '{0:D8}' -f $nums[$i] }
    $s = $parts -join '.'
    if ($v -match '-') { $s += '.0' } else { $s += '.1' }
    return $s
}

function Test-SafeRel([string]$Rel) {
    if (-not $Rel) { return $false }
    if ($Rel -match '^[\\/]' -or $Rel -match ':') { return $false }
    foreach ($seg in ($Rel -split '[\\/]')) { if ($seg -eq '..') { return $false } }
    return $true
}

# ---------- バージョン一覧 ----------
function Get-MojangManifest { return (Get-Json 'https://piston-meta.mojang.com/mc/game/version_manifest_v2.json' -Cache) }

function Get-NeoMc([string]$v) {
    $base = ($v -split '-')[0]
    $p = $base.Split('.')
    if ([int]$p[0] -ge 26) {
        $mc = "$($p[0]).$($p[1])"
        if ($p.Count -ge 4 -and $p[2] -ne '0') { $mc += ".$($p[2])" }
        return $mc
    }
    if ($p[1] -eq '0') { return "1.$($p[0])" }
    return "1.$($p[0]).$($p[1])"
}

function Get-NeoVersions {
    $r = Get-Json 'https://maven.neoforged.net/api/maven/versions/releases/net/neoforged/neoforge' -Cache
    return $r.versions
}

function Get-ForgePromos { return (Get-Json 'https://files.minecraftforge.net/net/minecraftforge/forge/promotions_slim.json' -Cache).promos }

function Get-PaperBuilds([string]$Project, [string]$Version) {
    $r = Get-Json "https://fill.papermc.io/v3/projects/$Project/versions/$Version/builds"
    if ($r -isnot [array] -and $r.PSObject.Properties.Name -contains 'builds') { $r = $r.builds }
    return $r
}

function Get-McVersions([string]$Type) {
    $list = New-Object System.Collections.Generic.List[object]
    if ($Type -eq 'vanilla') {
        foreach ($v in (Get-MojangManifest).versions) {
            if ($v.type -eq 'release' -or $v.type -eq 'snapshot') { $list.Add(@{ id = [string]$v.id; stable = ($v.type -eq 'release') }) }
        }
    }
    elseif ($Type -eq 'paper' -or $Type -eq 'velocity') {
        $p = Get-Json "https://fill.papermc.io/v3/projects/$Type" -Cache
        $ids = New-Object System.Collections.Generic.List[string]
        if ($p.versions -is [array]) { foreach ($x in $p.versions) { $ids.Add([string]$x) } }
        else { foreach ($g in $p.versions.PSObject.Properties) { foreach ($x in @($g.Value)) { $ids.Add([string]$x) } } }
        foreach ($id in ($ids | Sort-Object -Unique | Sort-Object { Get-VerKey $_ } -Descending)) {
            $list.Add(@{ id = $id; stable = ($Type -eq 'velocity' -or $id -notmatch '-') })
        }
    }
    elseif ($Type -eq 'fabric') {
        foreach ($v in @(Get-Json 'https://meta.fabricmc.net/v2/versions/game' -Cache)) { $list.Add(@{ id = [string]$v.version; stable = [bool]$v.stable }) }
    }
    elseif ($Type -eq 'forge') {
        $mcs = New-Object System.Collections.Generic.List[string]
        foreach ($pr in (Get-ForgePromos).PSObject.Properties) {
            $mc = $pr.Name -replace '-(latest|recommended)$', ''
            if (-not $mcs.Contains($mc)) { $mcs.Add($mc) }
        }
        foreach ($mc in ($mcs | Sort-Object { Get-VerKey $_ } -Descending)) { $list.Add(@{ id = $mc; stable = ($mc -notmatch '_pre') }) }
    }
    elseif ($Type -eq 'neoforge') {
        $map = @{}
        foreach ($v in (Get-NeoVersions)) {
            $mc = Get-NeoMc $v
            if (-not $map.ContainsKey($mc)) { $map[$mc] = $false }
            if ($v -notmatch 'beta|alpha') { $map[$mc] = $true }
        }
        foreach ($mc in ($map.Keys | Sort-Object { Get-VerKey $_ } -Descending)) { $list.Add(@{ id = $mc; stable = $map[$mc] }) }
    }
    return , $list
}

function Get-LoaderVersions([string]$Type, [string]$Mc) {
    $list = New-Object System.Collections.Generic.List[object]
    if ($Type -eq 'paper' -or $Type -eq 'velocity') {
        foreach ($b in (Get-PaperBuilds $Type $Mc | Sort-Object { [int]$_.id } -Descending)) {
            $list.Add(@{ id = [string]$b.id; label = "#$($b.id)  ($($b.channel))"; stable = ($b.channel -eq 'STABLE') })
        }
    }
    elseif ($Type -eq 'fabric') {
        foreach ($l in @(Get-Json 'https://meta.fabricmc.net/v2/versions/loader' -Cache)) {
            $list.Add(@{ id = [string]$l.version; label = [string]$l.version; stable = [bool]$l.stable })
        }
    }
    elseif ($Type -eq 'forge') {
        $promos = Get-ForgePromos
        $rec = [string]$promos."$Mc-recommended"; $lat = [string]$promos."$Mc-latest"
        $xml = [xml](Get-Text 'https://maven.minecraftforge.net/net/minecraftforge/forge/maven-metadata.xml')
        $all = @($xml.metadata.versioning.versions.version | Where-Object { $_ -like "$Mc-*" })
        [array]::Reverse($all)
        foreach ($full in $all) {
            $b = $full.Substring($Mc.Length + 1)
            if ($b -match "-$([regex]::Escape($Mc))$") { continue }
            $label = $b
            if ($b -eq $rec) { $label += '  (おすすめ)' } elseif ($b -eq $lat) { $label += '  (最新)' }
            $list.Add(@{ id = $b; label = $label; stable = ($b -eq $rec) })
        }
    }
    elseif ($Type -eq 'neoforge') {
        $vs = @(Get-NeoVersions | Where-Object { (Get-NeoMc $_) -eq $Mc })
        [array]::Reverse($vs)
        foreach ($v in $vs) { $list.Add(@{ id = [string]$v; label = [string]$v; stable = ($v -notmatch 'beta|alpha') }) }
    }
    return , $list
}

# ---------- Java ----------
function Get-JavaMajor([string]$Mc, [string]$Type) {
    if ($Type -eq 'velocity') { return 21 }
    try {
        $v = (Get-MojangManifest).versions | Where-Object { $_.id -eq $Mc } | Select-Object -First 1
        if ($v) {
            $vj = Get-Json $v.url -Cache
            if ($vj.javaVersion -and $vj.javaVersion.majorVersion) { return [int]$vj.javaVersion.majorVersion }
        }
    } catch { }
    $k = Get-VerKey $Mc
    if ($k -ge (Get-VerKey '26.0')) { return 25 }
    if ($k -ge (Get-VerKey '1.20.5')) { return 21 }
    if ($k -ge (Get-VerKey '1.18')) { return 17 }
    if ($k -ge (Get-VerKey '1.17')) { return 16 }
    return 8
}

function Install-Java([int]$Major, [string]$Root) {
    if ($Major -eq 16) { $Major = 17 }
    $rt = Join-Path $Root 'runtime'
    $dir = Join-Path $rt "java-$Major"
    $exe = Join-Path $dir 'bin\java.exe'
    if (Test-Path -LiteralPath $exe) { Write-JobLog "Java $Major は用意済みです" 'ok'; return $exe }
    New-Item -ItemType Directory -Force -Path $rt | Out-Null
    $tmp = Join-Path $rt "_tmp-$Major"
    if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
    New-Item -ItemType Directory -Force -Path $tmp | Out-Null
    $zip = Join-Path $tmp 'java.zip'
    $ok = $false
    foreach ($img in @('jre', 'jdk')) {
        try {
            Write-JobLog "Java $Major ($img) をダウンロード中…（初回だけ・数十MB）"
            Save-Url "https://api.adoptium.net/v3/binary/latest/$Major/ga/windows/x64/$img/hotspot/normal/eclipse" $zip
            $ok = $true; break
        } catch { Write-JobLog "Java $Major ($img) は取得できませんでした: $($_.Exception.Message)" 'warn' }
    }
    if (-not $ok) { throw "Java $Major をダウンロードできませんでした。ネット接続を確認してください。" }
    $ex = Join-Path $tmp 'x'
    [IO.Compression.ZipFile]::ExtractToDirectory($zip, $ex)
    $inner = Get-ChildItem -LiteralPath $ex -Directory | Select-Object -First 1
    Move-Item -LiteralPath $inner.FullName -Destination $dir
    Remove-Item -LiteralPath $tmp -Recurse -Force
    if (-not (Test-Path -LiteralPath $exe)) { throw "Javaの展開に失敗しました" }
    Write-JobLog "Java $Major を用意しました" 'ok'
    return $exe
}

function Invoke-JavaInstaller([string]$Java, [string]$Jar, [string]$Wd) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $Java
    $psi.Arguments = "-jar `"$Jar`" --installServer"
    $psi.WorkingDirectory = $Wd
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $p = [System.Diagnostics.Process]::Start($psi)
    $errTask = $p.StandardError.ReadToEndAsync()
    while ($null -ne ($line = $p.StandardOutput.ReadLine())) { if ($line.Trim()) { Write-JobLog $line 'dim' } }
    $p.WaitForExit()
    $err = $errTask.Result
    if ($p.ExitCode -ne 0) {
        if ($err) { Write-JobLog $err 'error' }
        throw "インストーラーが失敗しました（終了コード $($p.ExitCode)）"
    }
}

# ---------- 鯖本体 ----------
function Install-ServerCore([string]$Type, [string]$Mc, [string]$Loader, [string]$Dir, [string]$Java) {
    if ($Type -eq 'vanilla') {
        $v = (Get-MojangManifest).versions | Where-Object { $_.id -eq $Mc } | Select-Object -First 1
        if (-not $v) { throw "Minecraft $Mc が見つかりません" }
        $vj = Get-Json $v.url -Cache
        if (-not $vj.downloads.server) { throw "Minecraft $Mc には公式サーバーがありません" }
        Write-JobLog "公式サーバー $Mc をダウンロード中…"
        Save-Url $vj.downloads.server.url (Join-Path $Dir 'server.jar')
        return @{ kind = 'jar'; jar = 'server.jar'; args = 'nogui'; loader = '' }
    }
    if ($Type -eq 'paper' -or $Type -eq 'velocity') {
        $builds = @(Get-PaperBuilds $Type $Mc)
        if ($builds.Count -eq 0) { throw "$Type $Mc のビルドが見つかりません" }
        $sel = $null
        if ($Loader) { $sel = $builds | Where-Object { [string]$_.id -eq $Loader } | Select-Object -First 1 }
        if (-not $sel) { $sel = $builds | Where-Object { $_.channel -eq 'STABLE' } | Sort-Object { [int]$_.id } -Descending | Select-Object -First 1 }
        if (-not $sel) { $sel = $builds | Sort-Object { [int]$_.id } -Descending | Select-Object -First 1 }
        $url = $sel.downloads.'server:default'.url
        if (-not $url) { $url = @($sel.downloads.PSObject.Properties)[0].Value.url }
        $jar = "$Type.jar"
        Write-JobLog "$Type $Mc ビルド #$($sel.id) をダウンロード中…"
        Save-Url $url (Join-Path $Dir $jar)
        $a = ''; if ($Type -eq 'paper') { $a = '--nogui' }
        return @{ kind = 'jar'; jar = $jar; args = $a; loader = [string]$sel.id }
    }
    if ($Type -eq 'fabric') {
        if (-not $Loader) { $Loader = (@(Get-Json 'https://meta.fabricmc.net/v2/versions/loader' -Cache) | Where-Object { $_.stable } | Select-Object -First 1).version }
        $inst = (@(Get-Json 'https://meta.fabricmc.net/v2/versions/installer' -Cache) | Where-Object { $_.stable } | Select-Object -First 1).version
        Write-JobLog "Fabric Loader $Loader（Minecraft $Mc）をダウンロード中…"
        Save-Url "https://meta.fabricmc.net/v2/versions/loader/$Mc/$Loader/$inst/server/jar" (Join-Path $Dir 'fabric-server-launch.jar')
        return @{ kind = 'jar'; jar = 'fabric-server-launch.jar'; args = 'nogui'; loader = $Loader }
    }
    if ($Type -eq 'forge' -or $Type -eq 'neoforge') {
        if ($Type -eq 'forge') {
            if (-not $Loader) {
                $promos = Get-ForgePromos
                $Loader = [string]$promos."$Mc-recommended"
                if (-not $Loader) { $Loader = [string]$promos."$Mc-latest" }
                if (-not $Loader) { throw "Forge $Mc のバージョンが見つかりません" }
            }
            $full = "$Mc-$Loader"
            $url = "https://maven.minecraftforge.net/net/minecraftforge/forge/$full/forge-$full-installer.jar"
        } else {
            if (-not $Loader) {
                $vs = @(Get-NeoVersions | Where-Object { (Get-NeoMc $_) -eq $Mc })
                $stable = @($vs | Where-Object { $_ -notmatch 'beta|alpha' })
                if ($stable.Count -gt 0) { $Loader = $stable[-1] } elseif ($vs.Count -gt 0) { $Loader = $vs[-1] } else { throw "NeoForge $Mc のバージョンが見つかりません" }
            }
            $url = "https://maven.neoforged.net/releases/net/neoforged/neoforge/$Loader/neoforge-$Loader-installer.jar"
        }
        $inst = Join-Path $Dir "$Type-installer.jar"
        Write-JobLog "$Type $Loader のインストーラーをダウンロード中…"
        Save-Url $url $inst
        Write-JobLog "インストーラーを実行中…（数分かかることがあります）"
        Invoke-JavaInstaller $Java $inst $Dir
        Remove-Item -LiteralPath $inst -Force -ErrorAction SilentlyContinue
        if (Test-Path -LiteralPath (Join-Path $Dir 'run.bat')) { return @{ kind = 'runbat'; loader = $Loader } }
        $fj = Get-ChildItem -LiteralPath $Dir -Filter '*.jar' | Where-Object { $_.Name -like 'forge-*' -and $_.Name -notmatch 'installer' } | Select-Object -First 1
        if (-not $fj) { throw '起動用のjarが見つかりません' }
        return @{ kind = 'jar'; jar = $fj.Name; args = 'nogui'; loader = $Loader }
    }
    throw "未対応の種類です: $Type"
}

# ---------- MODパック ----------
function Get-ModrinthPackFile([string]$ProjectId, [string]$VersionId, [string]$Tmp) {
    if ($VersionId) { $v = Get-Json "https://api.modrinth.com/v2/version/$VersionId" }
    else { $v = @(Get-Json "https://api.modrinth.com/v2/project/$ProjectId/version")[0] }
    $f = $v.files | Where-Object { $_.primary } | Select-Object -First 1
    if (-not $f) { $f = @($v.files)[0] }
    $p = Join-Path $Tmp 'pack.mrpack'
    Write-JobLog "MODパック $($v.name) をダウンロード中…"
    Save-Url $f.url $p
    return $p
}

function Read-Mrpack([string]$Path) {
    $zip = [IO.Compression.ZipFile]::OpenRead($Path)
    try {
        $e = $zip.GetEntry('modrinth.index.json')
        if (-not $e) { throw 'mrpackの中に modrinth.index.json がありません' }
        $sr = New-Object IO.StreamReader($e.Open(), [Text.Encoding]::UTF8)
        $txt = $sr.ReadToEnd(); $sr.Close()
    } finally { $zip.Dispose() }
    $idx = $txt | ConvertFrom-Json
    $d = $idx.dependencies
    $type = 'vanilla'; $loader = ''
    if ($d.neoforge) { $type = 'neoforge'; $loader = [string]$d.neoforge }
    elseif ($d.forge) { $type = 'forge'; $loader = [string]$d.forge }
    elseif ($d.'fabric-loader') { $type = 'fabric'; $loader = [string]$d.'fabric-loader' }
    elseif ($d.'quilt-loader') { throw 'Quilt のMODパックにはまだ対応していません' }
    $files = @($idx.files)
    $srv = @($files | Where-Object { -not ($_.env -and $_.env.server -eq 'unsupported') })
    return @{ name = [string]$idx.name; version = [string]$idx.versionId; mc = [string]$d.minecraft; type = $type; loader = $loader; files = $files; serverFiles = $srv.Count }
}

function Install-MrpackFiles([string]$Path, $Info, [string]$Dir, $Warnings) {
    $files = @($Info.files | Where-Object { -not ($_.env -and $_.env.server -eq 'unsupported') })
    $i = 0
    foreach ($f in $files) {
        $i++
        $rel = [string]$f.path
        if (-not (Test-SafeRel $rel)) { $Warnings.Add("危険なパスのため飛ばしました: $rel"); continue }
        $dest = Join-Path $Dir ($rel -replace '/', '\')
        $ok = $false
        foreach ($u in @($f.downloads)) { try { Save-Url $u $dest; $ok = $true; break } catch { } }
        if ($ok) { Write-JobLog "($i/$($files.Count)) $rel" 'dim' } else { $Warnings.Add("ダウンロードできませんでした: $rel"); Write-JobLog "失敗: $rel" 'warn' }
    }
    $zip = [IO.Compression.ZipFile]::OpenRead($Path)
    try {
        foreach ($prefix in @('overrides/', 'server-overrides/')) {
            foreach ($entry in $zip.Entries) {
                if (-not $entry.FullName.StartsWith($prefix)) { continue }
                $rel = $entry.FullName.Substring($prefix.Length)
                if (-not $rel -or $rel.EndsWith('/')) { continue }
                if (-not (Test-SafeRel $rel)) { continue }
                $dest = Join-Path $Dir ($rel -replace '/', '\')
                $parent = Split-Path -Parent $dest
                if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
                [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $dest, $true)
            }
        }
    } finally { $zip.Dispose() }
    Write-JobLog "パックの設定ファイル（overrides）を配置しました" 'ok'
}

function Expand-ServerPack([string]$ZipPath, [string]$Dir) {
    Write-JobLog "サーバーパックを展開中…"
    $x = Join-Path $Dir '_crate_extract'
    [IO.Compression.ZipFile]::ExtractToDirectory($ZipPath, $x)
    $items = @(Get-ChildItem -LiteralPath $x -Force)
    $src = $x
    if ($items.Count -eq 1 -and $items[0].PSIsContainer) { $src = $items[0].FullName }
    Get-ChildItem -LiteralPath $src -Force | Move-Item -Destination $Dir
    Remove-Item -LiteralPath $x -Recurse -Force
    Write-JobLog "展開しました" 'ok'
}

function Find-PackScript([string]$Dir) {
    foreach ($n in @('startserver.bat', 'start.bat', 'run.bat', 'ServerStart.bat', 'LaunchServer.bat', 'start-server.bat')) {
        if (Test-Path -LiteralPath (Join-Path $Dir $n)) { return $n }
    }
    $b = Get-ChildItem -LiteralPath $Dir -Filter '*.bat' | Where-Object { $_.Name -ne 'crate-start.bat' } | Select-Object -First 1
    if ($b) { return $b.Name }
    return $null
}

# ---------- MOD・プラグイン ----------
function Get-ModLoaders([string]$Type) {
    switch ($Type) {
        'paper' { return @('paper', 'spigot', 'bukkit') }
        'velocity' { return @('velocity') }
        'fabric' { return @('fabric') }
        'forge' { return @('forge') }
        'neoforge' { return @('neoforge') }
    }
    return @()
}

function Get-ModFolderName([string]$Type) {
    if ($Type -eq 'paper' -or $Type -eq 'velocity') { return 'plugins' }
    if ($Type -eq 'vanilla') { return $null }
    return 'mods'
}

function Install-Mods($Mods, [string]$Type, [string]$Mc, [string]$Dir, $Warnings, $Existing = $null) {
    if ($Type -eq 'vanilla') { $Warnings.Add('公式(Vanilla)鯖にはMOD・プラグインを入れられないため、追加分は使いませんでした'); return }
    $folder = 'mods'; if ($Type -eq 'paper' -or $Type -eq 'velocity') { $folder = 'plugins' }
    $target = Join-Path $Dir $folder
    New-Item -ItemType Directory -Force -Path $target | Out-Null
    $loaders = @()
    switch ($Type) {
        'paper' { $loaders = @('paper', 'spigot', 'bukkit') }
        'velocity' { $loaders = @('velocity') }
        'fabric' { $loaders = @('fabric') }
        'forge' { $loaders = @('forge') }
        'neoforge' { $loaders = @('neoforge') }
    }
    $queue = New-Object System.Collections.Generic.Queue[object]
    foreach ($m in $Mods) {
        if ($m.source -eq 'file') {
            try {
                Copy-Item -LiteralPath ([string]$m.path) -Destination $target -Force
                Write-JobLog "追加: $(Split-Path -Leaf ([string]$m.path))" 'ok'
            } catch { $Warnings.Add("ファイルをコピーできませんでした: $($m.path)") }
            continue
        }
        if ($loaders.Count -eq 0) { $Warnings.Add("$($m.title) は種類が分からないため入れませんでした"); continue }
        $queue.Enqueue(@{ id = [string]$m.projectId; title = [string]$m.title; dep = $false })
    }
    $done = @{}
    $have = @{}
    if ($Existing) { foreach ($k in $Existing.Keys) { $have[[string]$k] = $true } }
    $lq = 'loaders=' + [uri]::EscapeDataString((ConvertTo-Json -InputObject $loaders -Compress))
    $gq = ''
    if ($Type -ne 'velocity') { $gq = '&game_versions=' + [uri]::EscapeDataString((ConvertTo-Json -InputObject @($Mc) -Compress)) }
    while ($queue.Count -gt 0) {
        $it = $queue.Dequeue()
        if ($done.ContainsKey($it.id)) { continue }
        $done[$it.id] = $true
        if ($have.ContainsKey($it.id)) {
            if (-not $it.dep) { Write-JobLog "$($it.title) はもう入っています" 'warn' }
            continue
        }
        $title = $it.title; if (-not $title) { $title = $it.id }
        try {
            $proj = Get-Json "https://api.modrinth.com/v2/project/$($it.id)"
            $title = [string]$proj.title
            $done[[string]$proj.id] = $true; $done[[string]$proj.slug] = $true
            if ($have.ContainsKey([string]$proj.id)) {
                if (-not $it.dep) { Write-JobLog "$title はもう入っています" 'warn' }
                continue
            }
            if ($proj.server_side -eq 'unsupported') {
                $Warnings.Add("$title はクライアント専用のため鯖には入れませんでした（遊ぶ人のPCに入れてください）")
                Write-JobLog "$title はクライアント専用のため飛ばしました" 'warn'
                continue
            }
            $vers = @(Get-Json "https://api.modrinth.com/v2/project/$($it.id)/version?$lq$gq")
            if ($vers.Count -eq 0) {
                $Warnings.Add("$title は $Type $Mc 対応版がないため入れませんでした")
                Write-JobLog "$title : 対応版なし" 'warn'
                continue
            }
            $v = $vers | Where-Object { $_.version_type -eq 'release' } | Select-Object -First 1
            if (-not $v) { $v = $vers[0] }
            $f = $v.files | Where-Object { $_.primary } | Select-Object -First 1
            if (-not $f) { $f = @($v.files)[0] }
            $fname = [IO.Path]::GetFileName([string]$f.filename)
            Save-Url $f.url (Join-Path $target $fname)
            $tag = ''; if ($it.dep) { $tag = '  ※前提MOD' }
            Write-JobLog "追加: $title $($v.version_number)$tag" 'ok'
            foreach ($d in @($v.dependencies)) {
                if ($d -and $d.dependency_type -eq 'required' -and $d.project_id) {
                    $queue.Enqueue(@{ id = [string]$d.project_id; title = ''; dep = $true })
                }
            }
        } catch {
            $Warnings.Add("$title を追加できませんでした: $($_.Exception.Message)")
            Write-JobLog "$title : 失敗 $($_.Exception.Message)" 'warn'
        }
    }
}

# ---------- 設定ファイル ----------
function ConvertTo-PropValue([string]$s) {
    $sb = New-Object Text.StringBuilder
    foreach ($ch in $s.ToCharArray()) {
        if ([int]$ch -gt 126) { [void]$sb.Append('\u' + ([int]$ch).ToString('x4')) } else { [void]$sb.Append($ch) }
    }
    return $sb.ToString()
}

function Write-ServerProperties([string]$Dir, $C) {
    $path = Join-Path $Dir 'server.properties'
    $lines = New-Object System.Collections.Generic.List[string]
    if (Test-Path -LiteralPath $path) { foreach ($l in [IO.File]::ReadAllLines($path)) { $lines.Add($l) } }
    else { $lines.Add('#Minecraft server properties (Crate)') }
    $set = [ordered]@{
        'server-port'  = [string][int]$C.port
        'max-players'  = [string][int]$C.maxPlayers
        'gamemode'     = [string]$C.gamemode
        'difficulty'   = [string]$C.difficulty
        'online-mode'  = ([string][bool]$C.onlineMode).ToLower()
        'pvp'          = ([string][bool]$C.pvp).ToLower()
        'motd'         = (ConvertTo-PropValue ([string]$C.motd))
        'level-seed'   = (ConvertTo-PropValue ([string]$C.seed))
    }
    foreach ($k in $set.Keys) {
        $idx = -1
        for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i] -like "$k=*") { $idx = $i; break } }
        $line = "$k=$($set[$k])"
        if ($idx -ge 0) { $lines[$idx] = $line } else { $lines.Add($line) }
    }
    Write-Utf8 $path (($lines -join "`r`n") + "`r`n")
}

function Write-StartBat([string]$Dir, [string]$Name, [string]$Java, $Launch, [int]$Mem) {
    $title = $Name -replace '[&|<>^%"]', ''
    $l = New-Object System.Collections.Generic.List[string]
    $l.Add('@echo off'); $l.Add('chcp 65001 > nul'); $l.Add('cd /d "%~dp0"'); $l.Add("title $title")
    $l.Add("set `"JAVA=$Java`"")
    $l.Add('if not exist "%JAVA%" set "JAVA=java"')
    if ($Launch.kind -eq 'jar') {
        $l.Add("`"%JAVA%`" -Xms${Mem}G -Xmx${Mem}G -jar $($Launch.jar) $($Launch.args)")
        $l.Add('echo.'); $l.Add('echo 鯖が止まりました。'); $l.Add('if not defined CRATE_MANAGED pause')
    } else {
        $l.Add('for %%I in ("%JAVA%") do set "PATH=%%~dpI;%PATH%"')
        if ($Launch.kind -eq 'runbat') {
            $argsFile = Join-Path $Dir 'user_jvm_args.txt'
            [IO.File]::AppendAllText($argsFile, "`r`n# Crate`r`n-Xms${Mem}G`r`n-Xmx${Mem}G`r`n", (New-Object Text.UTF8Encoding $false))
            $l.Add('call run.bat nogui')
        } elseif ($Launch.kind -eq 'packscript') {
            $l.Add("call `"$($Launch.script)`"")
        }
    }
    $bat = Join-Path $Dir 'crate-start.bat'
    Write-Utf8 $bat (($l -join "`r`n") + "`r`n")
    return $bat
}

# ---------- 一覧 ----------
function Get-ServerRecords([string]$Root) {
    $list = New-Object System.Collections.Generic.List[object]
    $p = Join-Path $Root 'data\servers.json'
    if (Test-Path -LiteralPath $p) {
        $txt = [IO.File]::ReadAllText($p, [Text.Encoding]::UTF8)
        if ($txt.Trim()) {
            # PowerShell 5.1 は配列を1つのかたまりで返すので、入れ子もほどいて取り出す
            $parsed = $txt | ConvertFrom-Json
            $stack = New-Object System.Collections.Stack
            $stack.Push($parsed)
            $flat = New-Object System.Collections.Generic.List[object]
            while ($stack.Count -gt 0) {
                $x = $stack.Pop()
                if ($null -eq $x) { continue }
                if ($x -is [array]) { for ($i = $x.Count - 1; $i -ge 0; $i--) { $stack.Push($x[$i]) } }
                elseif ($x.PSObject.Properties.Name -contains 'dir') { $flat.Add($x) }
                elseif ($x.PSObject.Properties.Name -contains 'value') { $stack.Push($x.value) }
            }
            foreach ($x in $flat) { $list.Add($x) }
        }
    }
    return , $list
}

function Save-ServerRecords([string]$Root, $List) {
    $d = Join-Path $Root 'data'
    New-Item -ItemType Directory -Force -Path $d | Out-Null
    # 配列まわりの癖を避けるため、1件ずつJSONにしてから手で [ ] にまとめる
    $parts = New-Object System.Collections.Generic.List[string]
    foreach ($x in $List) { if ($null -ne $x) { $parts.Add((ConvertTo-Json -InputObject $x -Depth 6 -Compress)) } }
    $json = "[`r`n  " + ($parts -join ",`r`n  ") + "`r`n]"
    if ($parts.Count -eq 0) { $json = '[]' }
    Write-Utf8 (Join-Path $d 'servers.json') $json
}

# ---------- 組み立て本体 ----------
function Build-Server($C, [string]$Root, [string]$JobId) {
    $dir = [string]$C.dir
    $name = [string]$C.name
    $type = [string]$C.type; $mc = [string]$C.mc; $loader = [string]$C.loader
    $mem = [int]$C.memoryGb; if ($mem -lt 1) { $mem = 2 }
    $warnings = New-Object System.Collections.Generic.List[string]

    Set-Step 'フォルダを準備'
    if (Test-Path -LiteralPath $dir) {
        if (@(Get-ChildItem -LiteralPath $dir -Force).Count -gt 0) { throw "保存先「$dir」にはすでにファイルがあります。別の名前か場所を選んでください。" }
    } else { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    Write-JobLog "保存先: $dir"
    $tmp = Join-Path $Root "data\tmp\$JobId"
    New-Item -ItemType Directory -Force -Path $tmp | Out-Null

    $mrpack = $null; $packInfo = $null; $packScript = $null
    if ($C.mode -eq 'modpack') {
        Set-Step 'MODパックを読み込み'
        $src = [string]$C.modpack.source
        if ($src -eq 'cfzip') {
            Expand-ServerPack ([string]$C.modpack.path) $dir
            $type = 'cfpack'
            $packScript = Find-PackScript $dir
        } else {
            if ($src -eq 'modrinth') { $mrpack = Get-ModrinthPackFile ([string]$C.modpack.projectId) ([string]$C.modpack.versionId) $tmp }
            else { $mrpack = [string]$C.modpack.path }
            $packInfo = Read-Mrpack $mrpack
            $type = $packInfo.type; $mc = $packInfo.mc; $loader = $packInfo.loader
            Write-JobLog "パック: $($packInfo.name) $($packInfo.version) / Minecraft $mc / $type $loader"
        }
    }
    if (-not $mc) { throw 'Minecraftのバージョンが決まっていません' }

    Set-Step 'Javaを用意'
    $major = Get-JavaMajor $mc $type
    Write-JobLog "このバージョンには Java $major を使います"
    $java = Install-Java $major $Root

    Set-Step '鯖本体を用意'
    if ($type -eq 'cfpack') {
        if ($packScript) { $launch = @{ kind = 'packscript'; script = $packScript; loader = '' }; Write-JobLog "パックの起動ファイル: $packScript" }
        else { throw 'サーバーパックの中に起動用の .bat が見つかりませんでした（クライアント用のzipかもしれません）' }
        $warnings.Add('CurseForgeのパックはメモリ量をパック側の設定（variables.txt や user_jvm_args.txt など）で決めます')
    } else {
        $launch = Install-ServerCore $type $mc $loader $dir $java
        if ($launch.loader) { $loader = $launch.loader }
    }

    if ($packInfo) {
        Set-Step 'MODパックのファイルを配置'
        Install-MrpackFiles $mrpack $packInfo $dir $warnings
    }

    $mods = @($C.mods | Where-Object { $_ })
    if ($mods.Count -gt 0) {
        Set-Step 'MOD・プラグインを追加'
        Install-Mods $mods $type $mc $dir $warnings
    }

    Set-Step '設定ファイルを作成'
    if ([bool]$C.eula) {
        Write-Utf8 (Join-Path $dir 'eula.txt') "#By changing the setting below to TRUE you are indicating your agreement to our EULA (https://aka.ms/MinecraftEULA).`r`neula=true`r`n"
        Write-JobLog 'eula.txt（同意済み）' 'ok'
    } else {
        $warnings.Add('EULAに同意していないため、起動すると止まります。フォルダ内の eula.txt を eula=true にすると起動できます')
    }
    if ($type -ne 'velocity') { Write-ServerProperties $dir $C; Write-JobLog 'server.properties' 'ok' }
    else { $warnings.Add('Velocityの設定（velocity.toml）は初回起動で作られます。つなぐ鯖の登録はそのあと行います') }
    $bat = Write-StartBat $dir $name $java $launch $mem
    Write-JobLog 'crate-start.bat（起動用）' 'ok'

    $rec = [ordered]@{
        name = $name; dir = $dir; type = $type; mc = $mc; loader = [string]$loader
        java = $major; memoryGb = $mem; port = [int]$C.port; startBat = $bat
        mods = $mods.Count; pack = $(if ($packInfo) { $packInfo.name } elseif ($type -eq 'cfpack') { Split-Path -Leaf ([string]$C.modpack.path) } else { '' })
        created = (Get-Date).ToString('yyyy-MM-dd HH:mm')
    }
    $list = Get-ServerRecords $Root
    $list.Insert(0, [pscustomobject]$rec)
    Save-ServerRecords $Root $list

    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    Set-Step '完了'
    $rec.warnings = $warnings.ToArray()
    $rec.eula = [bool]$C.eula
    return $rec
}

function Invoke-Build($Job, $Config, [string]$Root) {
    $global:CrateJob = $Job
    $ErrorActionPreference = 'Stop'
    try {
        $r = Build-Server $Config $Root $Job.Id
        $Job.Result = $r
        $Job.Status = 'done'
    } catch {
        Write-JobLog ("エラー: " + $_.Exception.Message) 'error'
        $Job.Error = $_.Exception.Message
        $Job.Status = 'error'
    }
}

function Test-SamePath([string]$A, [string]$B) {
    if (-not $A -or -not $B) { return $false }
    return ($A.Trim().TrimEnd('\', '/') -ieq $B.Trim().TrimEnd('\', '/'))
}

# ---------- ワールド ----------
function Convert-FromPropValue([string]$s) {
    if (-not $s) { return '' }
    return [regex]::Replace($s, '\\u([0-9a-fA-F]{4})', { param($m) [string][char][Convert]::ToInt32($m.Groups[1].Value, 16) })
}

function Read-ServerProps([string]$Dir) {
    $h = @{}
    $f = Join-Path $Dir 'server.properties'
    if (Test-Path -LiteralPath $f) {
        foreach ($l in [IO.File]::ReadAllLines($f)) { if ($l -match '^([^#!=][^=]*)=(.*)$') { $h[$Matches[1].Trim()] = $Matches[2] } }
    }
    return $h
}

function Set-ServerProps([string]$Dir, [hashtable]$Set) {
    $path = Join-Path $Dir 'server.properties'
    $lines = New-Object System.Collections.Generic.List[string]
    if (Test-Path -LiteralPath $path) { foreach ($l in [IO.File]::ReadAllLines($path)) { $lines.Add($l) } }
    foreach ($k in $Set.Keys) {
        $line = "$k=" + (ConvertTo-PropValue ([string]$Set[$k]))
        $idx = -1
        for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i] -like "$k=*") { $idx = $i; break } }
        if ($idx -ge 0) { $lines[$idx] = $line } else { $lines.Add($line) }
    }
    Write-Utf8 $path (($lines -join "`r`n") + "`r`n")
}

function Get-LevelName([string]$Dir) {
    $p = Read-ServerProps $Dir
    $n = Convert-FromPropValue ([string]$p['level-name'])
    if (-not $n) { $n = 'world' }
    return $n
}

function Test-WorldName([string]$Name) {
    if (-not $Name -or $Name.Length -gt 60) { return $false }
    if ($Name -match '[\\/:*?"<>|]' -or $Name -match '^\.+$' -or $Name -ieq 'backups') { return $false }
    return $true
}

# level.dat（NBT）からシード値だけを読む
function Read-BE($st, [int]$n) {
    $a = New-Object byte[] $n
    [Array]::Copy($st.b, $st.p, $a, 0, $n); $st.p += $n
    [Array]::Reverse($a)
    return , $a
}
function Read-NbtString($st) {
    $len = [BitConverter]::ToUInt16((Read-BE $st 2), 0)
    $s = [Text.Encoding]::UTF8.GetString($st.b, $st.p, $len); $st.p += $len
    return $s
}
function Skip-NbtPayload($st, [int]$Type, [string]$Name) {
    switch ($Type) {
        1 { $st.p += 1 }
        2 { $st.p += 2 }
        3 { $st.p += 4 }
        5 { $st.p += 4 }
        6 { $st.p += 8 }
        4 {
            $v = [BitConverter]::ToInt64((Read-BE $st 8), 0)
            if ($null -eq $st.seed -and ($Name -eq 'seed' -or $Name -eq 'RandomSeed')) { $st.seed = $v }
        }
        7 { $n = [BitConverter]::ToInt32((Read-BE $st 4), 0); $st.p += $n }
        8 { [void](Read-NbtString $st) }
        9 {
            $et = [int]$st.b[$st.p]; $st.p += 1
            $n = [BitConverter]::ToInt32((Read-BE $st 4), 0)
            for ($i = 0; $i -lt $n; $i++) { Skip-NbtPayload $st $et '' }
        }
        10 {
            while ($true) {
                $t = [int]$st.b[$st.p]; $st.p += 1
                if ($t -eq 0) { break }
                $nm = Read-NbtString $st
                Skip-NbtPayload $st $t $nm
            }
        }
        11 { $n = [BitConverter]::ToInt32((Read-BE $st 4), 0); $st.p += 4 * $n }
        12 { $n = [BitConverter]::ToInt32((Read-BE $st 4), 0); $st.p += 8 * $n }
    }
}
function Read-NbtSeed([string]$Path) {
    try {
        if (-not (Test-Path -LiteralPath $Path)) { return $null }
        $fs = [IO.File]::Open($Path, 'Open', 'Read', 'ReadWrite')
        try {
            $gz = New-Object IO.Compression.GZipStream($fs, [IO.Compression.CompressionMode]::Decompress)
            $ms = New-Object IO.MemoryStream
            $gz.CopyTo($ms)
            $bytes = $ms.ToArray()
        } finally { $fs.Close() }
        $st = @{ b = $bytes; p = 0; seed = $null }
        if ([int]$st.b[0] -ne 10) { return $null }
        $st.p = 1
        [void](Read-NbtString $st)
        Skip-NbtPayload $st 10 ''
        if ($null -eq $st.seed) { return $null }
        return [string]$st.seed
    } catch { return $null }
}

function Get-DirSize([string]$Path) {
    $sum = [long]0
    try { foreach ($f in (New-Object IO.DirectoryInfo $Path).EnumerateFiles('*', [IO.SearchOption]::AllDirectories)) { $sum += $f.Length } } catch { }
    return $sum
}

function Get-WorldFolders([string]$Dir, [string]$Name) {
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($suf in @('', '_nether', '_the_end')) {
        $p = Join-Path $Dir "$Name$suf"
        if (Test-Path -LiteralPath $p) { $out.Add($p) }
    }
    return , $out
}

function Get-WorldInfo([string]$Dir) {
    $props = Read-ServerProps $Dir
    $level = Get-LevelName $Dir
    $worlds = New-Object System.Collections.Generic.List[object]
    foreach ($d in @(Get-ChildItem -LiteralPath $Dir -Directory -ErrorAction SilentlyContinue)) {
        $ld = Join-Path $d.FullName 'level.dat'
        if (-not (Test-Path -LiteralPath $ld)) { continue }
        if ($d.Name -match '^(.+)_(nether|the_end)$' -and (Test-Path -LiteralPath (Join-Path $Dir "$($Matches[1])\level.dat"))) { continue }
        $size = [long]0
        foreach ($p in (Get-WorldFolders $Dir $d.Name)) { $size += Get-DirSize $p }
        $worlds.Add(@{
                name = $d.Name; size = $size; current = ($d.Name -ieq $level)
                modified = (Get-Item -LiteralPath $ld).LastWriteTime.ToString('yyyy-MM-dd HH:mm')
                seed = (Read-NbtSeed $ld)
            })
    }
    $backups = New-Object System.Collections.Generic.List[object]
    $bd = Join-Path $Dir 'backups'
    if (Test-Path -LiteralPath $bd) {
        foreach ($f in @(Get-ChildItem -LiteralPath $bd -Filter '*.zip' | Sort-Object LastWriteTime -Descending)) {
            $w = $f.BaseName; $auto = $false
            if ($w -match '^(.+)_\d{8}-\d{6}(_auto)?$') { $w = $Matches[1]; $auto = [bool]$Matches[2] }
            $backups.Add(@{ file = $f.Name; world = $w; auto = $auto; size = $f.Length; created = $f.LastWriteTime.ToString('yyyy-MM-dd HH:mm') })
        }
    }
    return @{
        level = $level; levelExists = (Test-Path -LiteralPath (Join-Path $Dir "$level\level.dat"))
        worlds = $worlds; backups = $backups
        seedProp = (Convert-FromPropValue ([string]$props['level-seed'])); levelType = [string]$props['level-type']
    }
}

function Test-WorldLocked([string]$Dir, [string]$Name) {
    foreach ($p in (Get-WorldFolders $Dir $Name)) {
        $lock = Join-Path $p 'session.lock'
        if (Test-Path -LiteralPath $lock) {
            try { $fs = [IO.File]::Open($lock, 'Open', 'ReadWrite', 'None'); $fs.Close() } catch { return $true }
        }
    }
    return $false
}

function Assert-WorldFree([string]$Dir, [string]$Name) {
    if (Test-WorldLocked $Dir $Name) { throw "「$Name」は使用中です。鯖が動いていないか（別ウィンドウで起動していないか）確認してください" }
}

function Remove-ToRecycle([string]$Path) {
    try {
        Add-Type -AssemblyName Microsoft.VisualBasic
        if (Test-Path -LiteralPath $Path -PathType Container) {
            [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory($Path, [Microsoft.VisualBasic.FileIO.UIOption]::OnlyErrorDialogs, [Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin)
        } else {
            [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($Path, [Microsoft.VisualBasic.FileIO.UIOption]::OnlyErrorDialogs, [Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin)
        }
    } catch {
        Write-JobLog "ごみ箱に送れなかったため直接削除します: $([IO.Path]::GetFileName($Path))" 'warn'
        Remove-Item -LiteralPath $Path -Recurse -Force
    }
}

function Backup-World([string]$Dir, [string]$Name, [switch]$Auto) {
    $folders = Get-WorldFolders $Dir $Name
    if ($folders.Count -eq 0) { throw "ワールド「$Name」が見つかりません" }
    $bd = Join-Path $Dir 'backups'
    New-Item -ItemType Directory -Force -Path $bd | Out-Null
    $suffix = ''; if ($Auto) { $suffix = '_auto' }
    $zipPath = Join-Path $bd ('{0}_{1}{2}.zip' -f $Name, (Get-Date -Format 'yyyyMMdd-HHmmss'), $suffix)
    Write-JobLog "バックアップ中: $Name → backups\$([IO.Path]::GetFileName($zipPath))"
    $n = 0
    $zip = [IO.Compression.ZipFile]::Open($zipPath, [IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($root in $folders) {
            $top = [IO.Path]::GetFileName($root)
            foreach ($file in (New-Object IO.DirectoryInfo $root).EnumerateFiles('*', [IO.SearchOption]::AllDirectories)) {
                if ($file.Name -eq 'session.lock') { continue }
                $rel = $top + '/' + $file.FullName.Substring($root.Length + 1).Replace('\', '/')
                [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $file.FullName, $rel, [IO.Compression.CompressionLevel]::Fastest)
                $n++
                if ($n % 400 -eq 0) { Write-JobLog "  $n ファイル…" 'dim' }
            }
        }
    } finally { $zip.Dispose() }
    $mb = [math]::Round((Get-Item -LiteralPath $zipPath).Length / 1MB, 1)
    Write-JobLog "バックアップ完了（$n ファイル・$mb MB）" 'ok'
    return $zipPath
}

function Get-LevelTypeValue([string]$Mc, [string]$Kind) {
    $modern = (Get-VerKey $Mc) -ge (Get-VerKey '1.19')
    switch ($Kind) {
        'flat' { if ($modern) { return 'minecraft:flat' } else { return 'flat' } }
        'amplified' { if ($modern) { return 'minecraft:amplified' } else { return 'amplified' } }
        'large_biomes' { if ($modern) { return 'minecraft:large_biomes' } else { return 'largeBiomes' } }
        default { if ($modern) { return 'minecraft:normal' } else { return 'default' } }
    }
}

function Invoke-WorldTask($Job, [string]$Op, $P, [string]$Root) {
    $global:CrateJob = $Job
    $ErrorActionPreference = 'Stop'
    try {
        Add-Type -AssemblyName System.IO.Compression
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $dir = [string]$P.dir
        $name = [string]$P.name
        switch ($Op) {
            'backup' {
                Set-Step 'バックアップ'
                Assert-WorldFree $dir $name
                if ([bool]$P.auto) {
                    [void](Backup-World $dir $name -Auto)
                    $keep = [int]$P.keep; if ($keep -lt 1) { $keep = 7 }
                    $old = @(Get-ChildItem -LiteralPath (Join-Path $dir 'backups') -Filter '*_auto.zip' | Sort-Object LastWriteTime -Descending | Select-Object -Skip $keep)
                    foreach ($f in $old) { Remove-ToRecycle $f.FullName; Write-JobLog "古い自動バックアップをごみ箱へ: $($f.Name)" 'dim' }
                } else { [void](Backup-World $dir $name) }
            }
            'modupdate' {
                $folder = Join-Path $dir ([string]$P.folder)
                Set-Step '更新'
                foreach ($it in @($P.items)) {
                    $old = [IO.Path]::GetFileName([string]$it.file)
                    $url = [string]$it.url
                    $fn = [IO.Path]::GetFileName([string]$it.filename)
                    if (-not $url.StartsWith('https://cdn.modrinth.com/')) { Write-JobLog "$old : 更新元が正しくないため飛ばしました" 'warn'; continue }
                    $disabled = $old.EndsWith('.disabled')
                    $dest = Join-Path $folder $fn
                    if ($disabled) { $dest += '.disabled' }
                    try {
                        $tmpDest = Join-Path $folder ($fn + '.crate-new')
                        Save-Url $url $tmpDest
                        $oldPath = Join-Path $folder $old
                        if (Test-Path -LiteralPath $oldPath) { Remove-ToRecycle $oldPath }
                        Move-Item -LiteralPath $tmpDest -Destination $dest -Force
                        Write-JobLog "更新: $old → $fn" 'ok'
                    } catch { Write-JobLog "$old の更新に失敗: $($_.Exception.Message)" 'warn' }
                }
            }
            'modadd' {
                Set-Step 'MOD・プラグインを追加'
                $w = New-Object System.Collections.Generic.List[string]
                $existing = @{}
                foreach ($x in (Get-ModList $dir ([string]$P.type) ([string]$P.mc) -NoUpdates)) { if ($x.projectId) { $existing[[string]$x.projectId] = $true } }
                Install-Mods @($P.mods) ([string]$P.type) ([string]$P.mc) $dir $w $existing
                foreach ($m in $w) { Write-JobLog $m 'warn' }
            }
            'reset' {
                Assert-WorldFree $dir $name
                $props = Read-ServerProps $dir
                $mode = [string]$P.seedMode
                $newSeed = ''
                if ($mode -eq 'same') {
                    $newSeed = Read-NbtSeed (Join-Path $dir "$name\level.dat")
                    if (-not $newSeed) { $newSeed = Convert-FromPropValue ([string]$props['level-seed']) }
                    if (-not $newSeed) { throw '今のシード値がわからないため「同じシード」にできませんでした' }
                } elseif ($mode -eq 'custom') { $newSeed = ([string]$P.seed).Trim() }
                if ([bool]$P.backup) { Set-Step 'バックアップ'; [void](Backup-World $dir $name) }
                Set-Step 'ワールドを削除'
                foreach ($p in (Get-WorldFolders $dir $name)) { Remove-ToRecycle $p; Write-JobLog "ごみ箱へ: $([IO.Path]::GetFileName($p))" 'ok' }
                Set-ServerProps $dir @{ 'level-seed' = $newSeed; 'level-name' = $name }
                $label = '（ランダム）'; if ($newSeed) { $label = $newSeed }
                Write-JobLog "シード値: $label" 'ok'
                Write-JobLog '次に起動したときに新しいワールドが作られます' 'ok'
            }
            'restore' {
                $file = [IO.Path]::GetFileName([string]$P.file)
                $zipPath = Join-Path $dir "backups\$file"
                if (-not (Test-Path -LiteralPath $zipPath)) { throw 'バックアップが見つかりません' }
                $tops = New-Object System.Collections.Generic.List[string]
                $zip = [IO.Compression.ZipFile]::OpenRead($zipPath)
                try {
                    foreach ($e in $zip.Entries) {
                        if (-not (Test-SafeRel $e.FullName)) { throw 'バックアップの中身に危険なパスがあります' }
                        $t = $e.FullName.Split('/')[0]
                        if ($t -and -not $tops.Contains($t)) { $tops.Add($t) }
                    }
                } finally { $zip.Dispose() }
                $base = $tops | Where-Object { $_ -notmatch '_(nether|the_end)$' } | Select-Object -First 1
                if (-not $base) { $base = $tops[0] }
                Assert-WorldFree $dir $base
                $existing = Get-WorldFolders $dir $base
                if ($existing.Count -gt 0) {
                    if ([bool]$P.backup -and (Test-Path -LiteralPath (Join-Path $dir "$base\level.dat"))) { Set-Step '今のワールドをバックアップ'; [void](Backup-World $dir $base) }
                    Set-Step '今のワールドを片付け'
                    foreach ($p in $existing) { Remove-ToRecycle $p; Write-JobLog "ごみ箱へ: $([IO.Path]::GetFileName($p))" 'ok' }
                }
                Set-Step 'バックアップから戻す'
                [IO.Compression.ZipFile]::ExtractToDirectory($zipPath, $dir)
                Set-ServerProps $dir @{ 'level-name' = $base }
                Write-JobLog "「$base」を $file の状態に戻しました" 'ok'
            }
            'import' {
                $src = [string]$P.source
                if (-not (Test-Path -LiteralPath (Join-Path $src 'level.dat'))) { throw '選んだフォルダはワールドではありません（level.dat がありません）' }
                $base = [string]$P.name; if (-not $base) { $base = [IO.Path]::GetFileName($src.TrimEnd('\')) }
                $base = ($base -replace '[\\/:*?"<>|]', '_').Trim()
                if (-not (Test-WorldName $base)) { $base = 'imported' }
                $target = $base; $i = 2
                while (Test-Path -LiteralPath (Join-Path $dir $target)) { $target = "$base-$i"; $i++ }
                Set-Step 'ワールドを取り込み'
                Write-JobLog "コピー中: $src → $target"
                Copy-Item -LiteralPath $src -Destination (Join-Path $dir $target) -Recurse
                Remove-Item -LiteralPath (Join-Path $dir "$target\session.lock") -ErrorAction SilentlyContinue
                if ([bool]$P.switch) { Set-ServerProps $dir @{ 'level-name' = $target }; Write-JobLog "「$target」に切り替えました" 'ok' }
                Write-JobLog "取り込みました: $target" 'ok'
            }
            'delete' {
                if ($name -ieq (Get-LevelName $dir)) { throw '使っているワールドは削除できません。先に別のワールドに切り替えてください' }
                Assert-WorldFree $dir $name
                Set-Step 'ワールドを削除'
                foreach ($p in (Get-WorldFolders $dir $name)) { Remove-ToRecycle $p; Write-JobLog "ごみ箱へ: $([IO.Path]::GetFileName($p))" 'ok' }
            }
            default { throw "不明な操作です: $Op" }
        }
        Set-Step '完了'
        $Job.Result = @{ ok = $true }
        $Job.Status = 'done'
    } catch {
        Write-JobLog ("エラー: " + $_.Exception.Message) 'error'
        $Job.Error = $_.Exception.Message
        $Job.Status = 'error'
    }
}

# ---------- 入っているMOD・プラグイン ----------
if (-not $global:CrateModCache) { $global:CrateModCache = @{} }

function Get-ModList([string]$Dir, [string]$Type, [string]$Mc, [switch]$NoUpdates, [switch]$Refresh) {
    $list = New-Object System.Collections.Generic.List[object]
    $folderName = Get-ModFolderName $Type
    if ($Type -eq 'cfpack') { $folderName = 'mods' }
    if (-not $folderName) { return , $list }
    $folder = Join-Path $Dir $folderName
    if (-not (Test-Path -LiteralPath $folder)) { return , $list }
    $files = @(Get-ChildItem -LiteralPath $folder -File | Where-Object { $_.Name -like '*.jar' -or $_.Name -like '*.jar.disabled' } | Sort-Object Name)
    $hashes = New-Object System.Collections.Generic.List[string]
    $byHash = @{}
    foreach ($f in $files) {
        $h = (Get-FileHash -LiteralPath $f.FullName -Algorithm SHA1).Hash.ToLowerInvariant()
        $hashes.Add($h); $byHash[$h] = $f
    }
    # Modrinthで何のMODか調べる（結果は覚えておく）
    $unknown = @($hashes | Where-Object { -not $global:CrateModCache.ContainsKey("v:$_") })
    if ($unknown.Count -gt 0) {
        try {
            $r = Post-Json 'https://api.modrinth.com/v2/version_files' @{ hashes = $unknown; algorithm = 'sha1' }
            foreach ($h in $unknown) { $global:CrateModCache["v:$h"] = $null }
            foreach ($p in $r.PSObject.Properties) { $global:CrateModCache["v:$($p.Name)"] = $p.Value }
        } catch { }
    }
    $pids = New-Object System.Collections.Generic.List[string]
    foreach ($h in $hashes) {
        $v = $global:CrateModCache["v:$h"]
        if ($v -and -not $global:CrateModCache.ContainsKey("p:$($v.project_id)") -and -not $pids.Contains([string]$v.project_id)) { $pids.Add([string]$v.project_id) }
    }
    if ($pids.Count -gt 0) {
        try {
            $ids = [uri]::EscapeDataString((ConvertTo-Json -InputObject @($pids.ToArray()) -Compress))
            foreach ($pj in @(Get-Json "https://api.modrinth.com/v2/projects?ids=$ids")) { $global:CrateModCache["p:$($pj.id)"] = $pj }
        } catch { }
    }
    # 更新の確認
    $updates = @{}
    $loaders = Get-ModLoaders $Type
    if (-not $NoUpdates -and $loaders.Count -gt 0) {
        $known = @($hashes | Where-Object { $global:CrateModCache["v:$_"] })
        $ukey = "u:$Type|$Mc"
        $cached = $global:CrateModCache[$ukey]
        if (-not $Refresh -and $cached -and ((Get-Date) - $cached.at).TotalMinutes -lt 15) { $updates = $cached.data }
        elseif ($known.Count -gt 0) {
            try {
                $body = @{ hashes = $known; algorithm = 'sha1'; loaders = $loaders }
                if ($Type -ne 'velocity') { $body.game_versions = @($Mc) }
                $r = Post-Json 'https://api.modrinth.com/v2/version_files/update' $body
                foreach ($p in $r.PSObject.Properties) { $updates[$p.Name] = $p.Value }
                $global:CrateModCache[$ukey] = @{ at = (Get-Date); data = $updates }
            } catch { }
        }
    }
    foreach ($h in $hashes) {
        $f = $byHash[$h]
        $v = $global:CrateModCache["v:$h"]
        $pj = $null; if ($v) { $pj = $global:CrateModCache["p:$($v.project_id)"] }
        $item = @{
            file = $f.Name; size = $f.Length; enabled = (-not $f.Name.EndsWith('.disabled'))
            title = ''; projectId = ''; version = ''; icon = ''; clientOnly = $false; update = $null
        }
        if ($v) { $item.projectId = [string]$v.project_id; $item.version = [string]$v.version_number }
        if ($pj) { $item.title = [string]$pj.title; $item.icon = [string]$pj.icon_url; $item.clientOnly = ($pj.server_side -eq 'unsupported') }
        $u = $updates[$h]
        if ($v -and $u -and [string]$u.id -ne [string]$v.id) {
            $uf = $u.files | Where-Object { $_.primary } | Select-Object -First 1
            if (-not $uf) { $uf = @($u.files)[0] }
            if ($uf) { $item.update = @{ version = [string]$u.version_number; url = [string]$uf.url; filename = [string]$uf.filename } }
        }
        $list.Add($item)
    }
    return , $list
}
