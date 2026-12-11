<#
  AutoSwitch-MakePackage.ps1
  Собирает переносимый пакет AutoSwitch (без привязки к текущей сети/компу)
  в C:\dpi\dist\AutoSwitch-v<версия>.zip.

  Что ВКЛЮЧАЕТ: сам скрипт, лаунчеры, конфиг (чистый шаблон), расширение браузера,
  README/Roadmap, INSTALL.md.
  Что НЕ включает: AutoSwitch.log, logs\, AutoSwitch.stats*.json (это рейтинг под
  конкретную сеть), саму папку zapret (её нужно класть/скачивать отдельно), .git, Old\.

  Запуск: правой кнопкой -> "Выполнить с помощью PowerShell" либо
    powershell -ExecutionPolicy Bypass -File AutoSwitch-MakePackage.ps1
#>

$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path

# версия берём прямо из AutoSwitch.ps1, чтобы не рассинхронизировать вручную
$verLine = Get-Content -LiteralPath (Join-Path $Root 'AutoSwitch.ps1') | Where-Object { $_ -match "^\`$AutoSwitchVersion\s*=\s*'([^']+)'" } | Select-Object -First 1
$version = if ($verLine -match "'([^']+)'") { $matches[1] } else { 'unknown' }

$distDir = Join-Path $Root 'dist'
if (-not (Test-Path -LiteralPath $distDir)) { New-Item -ItemType Directory -Path $distDir -Force | Out-Null }

$stageDir = Join-Path $env:TEMP ('AutoSwitch-package-' + [guid]::NewGuid())
New-Item -ItemType Directory -Path $stageDir -Force | Out-Null

$filesToCopy = @(
    'AutoSwitch.ps1',
    'AutoSwitch.exe',
    'AutoSwitch.bat',
    'AutoSwitch-Console.bat',
    'AutoSwitch-Tray.vbs',
    'AutoSwitch-README.md',
    'AutoSwitch-ROADMAP.md',
    'AutoSwitch-MakePackage.ps1',
    'INSTALL.md'
)
if (-not (Test-Path -LiteralPath (Join-Path $Root 'AutoSwitch.exe'))) {
    Write-Host 'Внимание: AutoSwitch.exe не найден рядом — пакет соберётся без него (fallback на .bat/.vbs).' -ForegroundColor Yellow
    Write-Host 'Собери его из launcher\ (dotnet publish) и положи рядом, если хочешь включить в пакет.' -ForegroundColor DarkYellow
}
foreach ($f in $filesToCopy) {
    $src = Join-Path $Root $f
    if (Test-Path -LiteralPath $src) { Copy-Item -LiteralPath $src -Destination (Join-Path $stageDir $f) -Force }
}

# чистый конфиг-шаблон: берём текущий, но срезаем всё, что относится к конкретной сети/машине
$cfgSrc = Join-Path $Root 'AutoSwitch.config.json'
if (Test-Path -LiteralPath $cfgSrc) {
    Copy-Item -LiteralPath $cfgSrc -Destination (Join-Path $stageDir 'AutoSwitch.config.json') -Force
}
$extraSrc = Join-Path $Root 'AutoSwitch.extra-domains.txt'
if (Test-Path -LiteralPath $extraSrc) {
    Copy-Item -LiteralPath $extraSrc -Destination (Join-Path $stageDir 'AutoSwitch.extra-domains.txt') -Force
}

# расширение браузера целиком
$extSrc = Join-Path $Root 'autoswitch-extension'
if (Test-Path -LiteralPath $extSrc) {
    Copy-Item -LiteralPath $extSrc -Destination (Join-Path $stageDir 'autoswitch-extension') -Recurse -Force
}

# НЕ копируем: AutoSwitch.log, logs\, AutoSwitch.stats*.json, zapret-discord-youtube-*, Old\, .git, dist\

$zipPath = Join-Path $distDir ('AutoSwitch-v{0}.zip' -f $version)
if (Test-Path -LiteralPath $zipPath) { Remove-Item -LiteralPath $zipPath -Force }
Compress-Archive -Path (Join-Path $stageDir '*') -DestinationPath $zipPath -Force
Remove-Item -LiteralPath $stageDir -Recurse -Force

Write-Host ('Готово: {0}' -f $zipPath) -ForegroundColor Green
Write-Host 'Распакуй этот архив в папку рядом с zapret-discord-youtube-* на новом компьютере.' -ForegroundColor DarkGray
