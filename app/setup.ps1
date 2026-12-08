# Crate のセットアップ：Crate.exe を作り、スタートメニューとデスクトップにショートカットを置く
param([switch]$Uninstall)
$ErrorActionPreference = 'Stop'
$AppDir = $PSScriptRoot
$Root = Split-Path -Parent $AppDir
$Exe = Join-Path $Root 'Crate.exe'
$StartLnk = Join-Path ([Environment]::GetFolderPath('Programs')) 'Crate.lnk'
$DeskLnk = Join-Path ([Environment]::GetFolderPath('Desktop')) 'Crate.lnk'

function New-Lnk([string]$Path) {
    $sh = New-Object -ComObject WScript.Shell
    $sc = $sh.CreateShortcut($Path)
    $sc.TargetPath = $Exe
    $sc.WorkingDirectory = $Root
    $sc.IconLocation = "$Exe,0"
    $sc.Description = 'Crate - マイクラ鯖づくり'
    $sc.Save()
}

if ($Uninstall) {
    Remove-Item -LiteralPath $StartLnk, $DeskLnk -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath (Join-Path ([Environment]::GetFolderPath('Startup')) 'Crate (background).lnk') -ErrorAction SilentlyContinue
    Write-Host 'ショートカットを削除しました（Crate フォルダはそのまま残っています）'
    return
}

Write-Host 'Crate.exe を作っています…'
$csc = @(
    (Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'),
    (Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe')
) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $csc) { throw 'C# コンパイラ（.NET Framework 4）が見つかりません' }

$tmp = Join-Path $env:TEMP 'crate-build.exe'
$ErrorActionPreference = 'Continue'
$out = & $csc /nologo /target:winexe /codepage:65001 /optimize+ "/win32icon:$(Join-Path $AppDir 'crate.ico')" "/out:$tmp" /r:System.Windows.Forms.dll (Join-Path $AppDir 'launcher.cs') 2>&1
$ErrorActionPreference = 'Stop'
if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $tmp)) { $out | ForEach-Object { Write-Host $_ }; throw 'Crate.exe を作れませんでした' }
Move-Item -LiteralPath $tmp -Destination $Exe -Force
Write-Host "  → $Exe"

New-Lnk $StartLnk; Write-Host '  → スタートメニューに追加'
New-Lnk $DeskLnk; Write-Host '  → デスクトップに追加'

# PC起動時の自動起動を使っていたら Crate.exe 経由に置き換える
$boot = Join-Path ([Environment]::GetFolderPath('Startup')) 'Crate (background).lnk'
if (Test-Path -LiteralPath $boot) {
    $sh = New-Object -ComObject WScript.Shell
    $sc = $sh.CreateShortcut($boot); $sc.TargetPath = $Exe; $sc.Arguments = '-Background'; $sc.WorkingDirectory = $Root; $sc.IconLocation = "$Exe,0"; $sc.Save()
    Write-Host '  → PC起動時の自動起動も Crate.exe に切り替え'
}
Write-Host ''
Write-Host 'できました。デスクトップかスタートメニューの「Crate」から起動できます。'
