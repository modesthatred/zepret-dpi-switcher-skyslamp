# Builds AutoSwitch-Setup-v<version>.exe with Inno Setup 6/7 (ISCC.exe).
# Usually called by AutoSwitch-MakePackage.ps1 -Installer; can also be run directly.
param(
    [Parameter(Mandatory = $true)][string]$StageDir,
    [Parameter(Mandatory = $true)][string]$Version,
    [string]$Iscc
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$distDir = Join-Path $root 'dist'
if (-not (Test-Path -LiteralPath $distDir)) { New-Item -ItemType Directory -Path $distDir -Force | Out-Null }

$StageDir = (Resolve-Path -LiteralPath $StageDir).Path

if (-not $Iscc) {
    $candidates = @()
    if ($env:INNO_SETUP_HOME) { $candidates += (Join-Path $env:INNO_SETUP_HOME 'ISCC.exe') }
    $candidates += @(
        (Join-Path ${env:ProgramFiles(x86)} 'Inno Setup 6\ISCC.exe'),
        (Join-Path $env:ProgramFiles 'Inno Setup 6\ISCC.exe'),
        (Join-Path ${env:ProgramFiles(x86)} 'Inno Setup 7\ISCC.exe'),
        (Join-Path $env:ProgramFiles 'Inno Setup 7\ISCC.exe'),
        (Join-Path $env:LOCALAPPDATA 'Programs\Inno Setup 6\ISCC.exe'),
        (Join-Path $env:LOCALAPPDATA 'Programs\Inno Setup 7\ISCC.exe')
    )
    $cmd = Get-Command ISCC.exe -ErrorAction SilentlyContinue
    if ($cmd) { $candidates += $cmd.Source }
    $Iscc = $candidates | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
}
if (-not $Iscc -or -not (Test-Path -LiteralPath $Iscc)) {
    throw 'ISCC.exe (Inno Setup 6/7) не найден. Установите Inno Setup или передайте -Iscc "путь\ISCC.exe".'
}

$iss = Join-Path $PSScriptRoot 'AutoSwitch.iss'
Write-Host ('Inno Setup: {0}' -f $Iscc) -ForegroundColor DarkGray
Write-Host ('Сборка установщика AutoSwitch v{0}...' -f $Version) -ForegroundColor Cyan

& $Iscc "/DAppVersion=$Version" "/DStageDir=$StageDir" "/O$distDir" $iss
if ($LASTEXITCODE -ne 0) { throw ('ISCC завершился с ошибкой, код ' + $LASTEXITCODE) }

$out = Join-Path $distDir ('AutoSwitch-Setup-v{0}.exe' -f $Version)
if (-not (Test-Path -LiteralPath $out)) { throw ('Установщик не найден после сборки: ' + $out) }
$item = Get-Item -LiteralPath $out
$hash = (Get-FileHash -LiteralPath $out -Algorithm SHA256).Hash
Write-Host ('Установщик: {0} ({1:N1} МБ)' -f $item.FullName, ($item.Length / 1MB)) -ForegroundColor Green
Write-Host ('SHA256: {0}' -f $hash) -ForegroundColor DarkGray
