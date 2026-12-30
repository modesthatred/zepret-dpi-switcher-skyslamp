# AutoSwitch uninstall helper. Runs before Inno Setup removes app files:
# stops AutoSwitch/winws, removes the autostart task/shortcut and runtime data (logs/stats/zapret).
# Downloaded zapret and user-modified lists are removed together with the app.
param(
    [string]$InstallDir = (Split-Path -Parent $PSScriptRoot)
)

$ErrorActionPreference = 'SilentlyContinue'

# Останавливаем AutoSwitch (powershell с AutoSwitch.ps1) и winws/winws2, иначе файлы заняты.
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
    Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -like '*AutoSwitch.ps1*' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
Get-Process -Name 'winws', 'winws2' -ErrorAction SilentlyContinue |
    ForEach-Object { Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue }

# Убираем автозапуск (задачу Планировщика и запасной ярлык).
try { Unregister-ScheduledTask -TaskName 'AutoSwitch' -Confirm:$false -ErrorAction Stop } catch {}
$lnk = Join-Path ([Environment]::GetFolderPath('Startup')) 'AutoSwitch.lnk'
if (Test-Path -LiteralPath $lnk) { Remove-Item -LiteralPath $lnk -Force -ErrorAction SilentlyContinue }

Start-Sleep -Milliseconds 800

if ($InstallDir -and (Test-Path -LiteralPath $InstallDir)) {
    $InstallDir = (Resolve-Path -LiteralPath $InstallDir).Path

    # Скачанный установщиком zapret (не трогаем чужие папки вне InstallDir).
    Get-ChildItem -LiteralPath $InstallDir -Directory -Filter 'zapret-discord-youtube-*' -ErrorAction SilentlyContinue |
        ForEach-Object { Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction SilentlyContinue }

    # Логи, рейтинг, служебные файлы установщика.
    foreach ($name in @('AutoSwitch.log', 'AutoSwitch.stats.json', 'zapret-install.log', 'zapret-install.ok')) {
        Remove-Item -LiteralPath (Join-Path $InstallDir $name) -Force -ErrorAction SilentlyContinue
    }
    Get-ChildItem -LiteralPath $InstallDir -Filter 'AutoSwitch.stats.backup-*.json' -File -ErrorAction SilentlyContinue |
        Remove-Item -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath (Join-Path $InstallDir 'logs') -Recurse -Force -ErrorAction SilentlyContinue
}

exit 0
