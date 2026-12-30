# AutoSwitch installer helper: downloads latest zapret (Flowseal/zapret-discord-youtube)
# and unpacks it into the AutoSwitch install folder. Also applies the autostart choice.
# Invoked by AutoSwitch-Setup (Inno Setup) after files are copied. Requires admin.
param(
    [Parameter(Mandatory = $true)][string]$InstallDir,
    [switch]$Autostart,
    [switch]$NoAutostart,
    [string]$ZapretRepo = 'Flowseal/zapret-discord-youtube',
    [string]$FallbackVersion = '2.0.0'
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch {}

if (-not (Test-Path -LiteralPath $InstallDir)) { New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null }
$InstallDir = (Resolve-Path -LiteralPath $InstallDir).Path
$logFile = Join-Path $InstallDir 'zapret-install.log'
$okFile  = Join-Path $InstallDir 'zapret-install.ok'

function Write-InstallLog {
    param([string]$Message)
    try {
        Add-Content -LiteralPath $logFile -Value ('{0}  {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message) -Encoding UTF8
    } catch {}
}

function Show-InstallError {
    param([string]$Message)
    try {
        Add-Type -AssemblyName System.Windows.Forms
        [void][System.Windows.Forms.MessageBox]::Show($Message, 'AutoSwitch — установка zapret',
            [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error)
    } catch {}
}

function Test-ZapretDir {
    param([string]$Dir)
    return (Test-Path -LiteralPath (Join-Path $Dir 'bin\winws.exe')) -or (Test-Path -LiteralPath (Join-Path $Dir 'bin\winws2.exe'))
}

function Get-ZapretDownloadInfo {
    $api = "https://api.github.com/repos/$ZapretRepo/releases/latest"
    try {
        $rel = Invoke-RestMethod -Uri $api -Headers @{ 'User-Agent' = 'AutoSwitch-Installer'; 'Accept' = 'application/vnd.github+json' } -TimeoutSec 30
        $asset = @($rel.assets) | Where-Object { $_.name -match '\.zip$' } | Select-Object -First 1
        if ($asset -and $asset.browser_download_url) {
            $ver = ("$($rel.tag_name)" -replace '[^0-9A-Za-z._-]', '_').Trim('_')
            if (-not $ver) { $ver = $FallbackVersion }
            return [pscustomobject]@{ Url = [string]$asset.browser_download_url; Version = $ver; Source = 'GitHub API (последний релиз)' }
        }
        Write-InstallLog 'В последнем релизе zapret нет .zip-ассета — использую запасную ссылку.'
    } catch {
        Write-InstallLog ('GitHub API недоступен: ' + $_.Exception.Message)
    }
    return [pscustomobject]@{
        Url     = "https://github.com/$ZapretRepo/releases/download/$FallbackVersion/zapret-discord-youtube-$FallbackVersion.zip"
        Version = $FallbackVersion
        Source  = 'запасная ссылка'
    }
}

function Invoke-DownloadWithRetry {
    param([string[]]$Urls, [string]$Destination)
    $lastErr = $null
    foreach ($u in $Urls) {
        for ($attempt = 1; $attempt -le 3; $attempt++) {
            try {
                Write-InstallLog ("Скачивание zapret: {0} (попытка {1})" -f $u, $attempt)
                if (Test-Path -LiteralPath $Destination) { Remove-Item -LiteralPath $Destination -Force -ErrorAction SilentlyContinue }
                Invoke-WebRequest -Uri $u -OutFile $Destination -UseBasicParsing -TimeoutSec 180 -Headers @{ 'User-Agent' = 'AutoSwitch-Installer' }
                $len = (Get-Item -LiteralPath $Destination).Length
                if ($len -gt 100000) { return $true }
                $lastErr = "файл слишком маленький ($len байт)"
            } catch {
                $lastErr = $_.Exception.Message
            }
            Write-InstallLog ("  не вышло: {0}" -f $lastErr)
            Start-Sleep -Seconds 2
        }
    }
    throw ("Не удалось скачать zapret: {0}" -f $lastErr)
}

$exitCode = 0
$archive = $null
$extractDir = $null

try {
    $existing = @(Get-ChildItem -LiteralPath $InstallDir -Directory -Filter 'zapret-discord-youtube-*' -ErrorAction SilentlyContinue |
        Where-Object { Test-ZapretDir $_.FullName })

    if ($existing.Count -gt 0) {
        Write-InstallLog ("zapret уже установлен: {0} — скачивание не нужно." -f $existing[0].FullName)
        Set-Content -LiteralPath $okFile -Value $existing[0].FullName -Encoding UTF8
    } else {
        $info = Get-ZapretDownloadInfo
        $fallbackUrl = "https://github.com/$ZapretRepo/releases/download/$FallbackVersion/zapret-discord-youtube-$FallbackVersion.zip"
        $urls = @($info.Url)
        if ($urls -notcontains $fallbackUrl) { $urls += $fallbackUrl }
        Write-InstallLog ("Источник: {0} — {1}" -f $info.Source, $info.Url)

        $archive = Join-Path $env:TEMP ('zapret-dl-' + [guid]::NewGuid().ToString('N') + '.zip')
        Invoke-DownloadWithRetry -Urls $urls -Destination $archive

        $extractDir = Join-Path $env:TEMP ('zapret-unpack-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $extractDir -Force | Out-Null
        Write-InstallLog 'Распаковка архива...'
        try {
            Expand-Archive -LiteralPath $archive -DestinationPath $extractDir -Force -ErrorAction Stop
        } catch {
            Write-InstallLog ('Expand-Archive не сработал (' + $_.Exception.Message + '), пробую tar.exe...')
            & tar.exe -xf $archive -C $extractDir 2>$null
        }

        $winws = Get-ChildItem -LiteralPath $extractDir -Recurse -File -ErrorAction SilentlyContinue |
            Where-Object { ($_.Name -eq 'winws.exe' -or $_.Name -eq 'winws2.exe') -and $_.Directory.Name -eq 'bin' } |
            Select-Object -First 1
        if (-not $winws) { throw 'В архиве zapret не найден bin\winws.exe или bin\winws2.exe.' }

        $zapretRoot = $winws.Directory.Parent.FullName
        $target = Join-Path $InstallDir ("zapret-discord-youtube-{0}" -f $info.Version)
        if (Test-Path -LiteralPath $target) {
            if (Test-ZapretDir $target) {
                Write-InstallLog ("Папка {0} уже существует и рабочая — использую её." -f $target)
            } else {
                Remove-Item -LiteralPath $target -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
        if (-not (Test-Path -LiteralPath $target)) {
            Copy-Item -LiteralPath $zapretRoot -Destination $target -Recurse -Force
        }
        if (-not (Test-ZapretDir $target)) { throw ("zapret распакован, но {0}\bin\winws(2).exe не найден." -f $target) }

        Write-InstallLog ("zapret установлен: {0}" -f $target)
        Set-Content -LiteralPath $okFile -Value $target -Encoding UTF8
    }
} catch {
    $exitCode = 1
    $msg = $_.Exception.Message
    Write-InstallLog ('ОШИБКА установки zapret: ' + $msg)
    Show-InstallError ("Не удалось автоматически скачать и распаковать zapret.`r`n`r`n{0}`r`n`r`nЛог: {1}`r`n`r`nЧто делать: скачайте zapret вручную (github.com/Flowseal/zapret-discord-youtube), положите папку zapret-discord-youtube-* рядом с AutoSwitch.exe и перезапустите AutoSwitch." -f $msg, $logFile)
} finally {
    if ($archive) { Remove-Item -LiteralPath $archive -Force -ErrorAction SilentlyContinue }
    if ($extractDir) { Remove-Item -LiteralPath $extractDir -Recurse -Force -ErrorAction SilentlyContinue }
}

# Apply the autostart checkbox using the exact same code path as the tray toggle.
# Only when zapret is in place: AutoSwitch.ps1 resolves zapret before its autostart block.
$autoScript = Join-Path $InstallDir 'AutoSwitch.ps1'
if ($exitCode -eq 0 -and ($Autostart -or $NoAutostart) -and (Test-Path -LiteralPath $autoScript)) {
    $arg = if ($Autostart -and -not $NoAutostart) { '-InstallAutostart' } else { '-UninstallAutostart' }
    try {
        $p = Start-Process -FilePath 'powershell.exe' -ArgumentList @(
            '-NoProfile', '-WindowStyle', 'Hidden', '-ExecutionPolicy', 'Bypass',
            '-File', ('"' + $autoScript + '"'), $arg
        ) -WindowStyle Hidden -Wait -PassThru
        Write-InstallLog ("Автозапуск: {0} (exit={1})" -f $arg, $p.ExitCode)
    } catch {
        Write-InstallLog ('Автозапуск: ошибка ' + $_.Exception.Message)
    }
} elseif ($exitCode -ne 0 -and $NoAutostart) {
    # zapret не установлен, но старый автозапуск всё же нужно убрать (без запуска AutoSwitch.ps1).
    try { Unregister-ScheduledTask -TaskName 'AutoSwitch' -Confirm:$false -ErrorAction Stop } catch {}
    $lnk = Join-Path ([Environment]::GetFolderPath('Startup')) 'AutoSwitch.lnk'
    if (Test-Path -LiteralPath $lnk) { Remove-Item -LiteralPath $lnk -Force -ErrorAction SilentlyContinue }
}

exit $exitCode
