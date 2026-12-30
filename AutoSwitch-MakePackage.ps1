<#
  AutoSwitch-MakePackage.ps1
  Собирает релизные файлы AutoSwitch в C:\dpi\dist:
    * AutoSwitch-v<версия>.zip       — переносимый пакет (без zapret, логов и рейтинга);
    * AutoSwitch-Setup-v<версия>.exe — автоустановщик (с ключом -Installer).

  Установщик (Inno Setup) сам:
    * копирует AutoSwitch, расширение, документацию и конфиг;
    * скачивает и распаковывает последний zapret (Flowseal/zapret-discord-youtube);
    * по галочке ставит автозапуск с Windows (та же задача Планировщика, что и в трее);
    * создаёт ярлыки, установщик/деинсталлятор в «Установка и удаление программ».

  Использование (из папки с AutoSwitch):
    powershell -ExecutionPolicy Bypass -File AutoSwitch-MakePackage.ps1
    powershell -ExecutionPolicy Bypass -File AutoSwitch-MakePackage.ps1 -Installer
    powershell -ExecutionPolicy Bypass -File AutoSwitch-MakePackage.ps1 -Installer -Iscc "C:\Program Files (x86)\Inno Setup 6\ISCC.exe"
#>
param(
    [switch]$Installer,
    [string]$Iscc
)

$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path

# Берём версию из AutoSwitch.ps1, чтобы не синхронизировать вручную.
$verLine = Get-Content -LiteralPath (Join-Path $Root 'AutoSwitch.ps1') -Encoding UTF8 | Where-Object { $_ -match "^\`$AutoSwitchVersion\s*=\s*'([^']+)'" } | Select-Object -First 1
$version = if ($verLine -match "'([^']+)'") { $matches[1] } else { 'unknown' }

$distDir = Join-Path $Root 'dist'
if (-not (Test-Path -LiteralPath $distDir)) { New-Item -ItemType Directory -Path $distDir -Force | Out-Null }

$stageDir = Join-Path $distDir '_stage'
if (Test-Path -LiteralPath $stageDir) { Remove-Item -LiteralPath $stageDir -Recurse -Force }
New-Item -ItemType Directory -Path $stageDir -Force | Out-Null

$filesToCopy = @(
    'AutoSwitch.ps1',
    'AutoSwitch.exe',
    'AutoSwitch.bat',
    'AutoSwitch-Console.bat',
    'AutoSwitch-Tray.vbs',
    'AutoSwitch.config.json',
    'AutoSwitch.extra-domains.txt',
    'README.md',
    'INSTALL.md',
    'EXTENSION-INSTALL.md',
    'CHANGELOG.md',
    'LICENSE',
    'AutoSwitch-ROADMAP.md',
    'AutoSwitch-MakePackage.ps1'
)
if (-not (Test-Path -LiteralPath (Join-Path $Root 'AutoSwitch.exe'))) {
    Write-Host 'Внимание: AutoSwitch.exe не найден рядом — пакет будет без exe (fallback на .bat/.vbs).' -ForegroundColor Yellow
    Write-Host 'Соберите его из launcher\ (dotnet publish) и положите рядом, если нужен exe.' -ForegroundColor DarkYellow
}
foreach ($f in $filesToCopy) {
    $src = Join-Path $Root $f
    if (-not (Test-Path -LiteralPath $src)) { throw ('Не найден обязательный файл: ' + $src) }
    Copy-Item -LiteralPath $src -Destination (Join-Path $stageDir $f) -Force
}

# Расширение браузера
$extSrc = Join-Path $Root 'autoswitch-extension'
if (-not (Test-Path -LiteralPath $extSrc)) { throw ('Не найдена папка расширения: ' + $extSrc) }
Copy-Item -LiteralPath $extSrc -Destination (Join-Path $stageDir 'autoswitch-extension') -Recurse -Force

# Скрипты установщика/деинсталлятора (нужны setup.exe и полезны в портативном пакете)
$instSrc = Join-Path $Root 'installer'
$instDst = Join-Path $stageDir 'installer'
New-Item -ItemType Directory -Path $instDst -Force | Out-Null
foreach ($f in @('install-zapret.ps1', 'cleanup.ps1')) {
    Copy-Item -LiteralPath (Join-Path $instSrc $f) -Destination (Join-Path $instDst $f) -Force
}

# Портативный zip (содержимое — в корне архива, без вложенной папки)
$zipPath = Join-Path $distDir ('AutoSwitch-v{0}.zip' -f $version)
if (Test-Path -LiteralPath $zipPath) { Remove-Item -LiteralPath $zipPath -Force }
Compress-Archive -Path (Join-Path $stageDir '*') -DestinationPath $zipPath -Force
$zipItem = Get-Item -LiteralPath $zipPath
Write-Host ('Портативный пакет: {0} ({1:N1} КБ)' -f $zipItem.FullName, ($zipItem.Length / 1KB)) -ForegroundColor Green

try {
    if ($Installer) {
        & (Join-Path $instSrc 'Build-Installer.ps1') -StageDir $stageDir -Version $version -Iscc $Iscc
        if ($LASTEXITCODE -and $LASTEXITCODE -ne 0) { throw ('Сборка установщика не удалась, код ' + $LASTEXITCODE) }
    }
} finally {
    if (Test-Path -LiteralPath $stageDir) { Remove-Item -LiteralPath $stageDir -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Host ''
Write-Host 'Готово. Файлы в dist\' -ForegroundColor Green
Write-Host 'Помните: zapret в пакет не входит — установщик скачает его сам, а для zip его нужно положить рядом вручную.' -ForegroundColor DarkGray
