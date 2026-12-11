<#
  AutoSwitch.ps1  —  умная надстройка над zapret (winws.exe)

  Что делает:
    * находит все стратегии general*.bat в папке zapret;
    * запускает winws.exe с аргументами выбранной стратегии;
    * в реальном времени, в МУЛЬТИПОТОКЕ, проверяет реальную связь с YouTube
      (полноценный HTTPS-запрос к /generate_204 — именно так YouTube сам себя пингует);
    * меряет задержку каждого запроса;
    * если связь пропадает ИЛИ задержка > порога (по умолчанию 500 мс) — сам
      переключается на следующую стратегию (убивает winws и запускает заново);
    * делает это бесконечно, подбирая лучшую стратегию "в моменте";
    * опционально (Benchmark) один раз прогоняет все стратегии и выбирает лучшую.

  Требования: Windows + PowerShell (встроен). Запуск с правами администратора
  (winws требует админа для драйвера WinDivert). AutoSwitch.bat сам поднимет права.

  Конфиг: AutoSwitch.config.json рядом со скриптом (создаётся автоматически).
#>

param(
    [string]$ConfigPath,
    [string]$ZapretDir,
    [switch]$Benchmark,
    [string]$StartStrategy,
    [int]$IntervalSec,
    [int]$SlowMs,
    [switch]$Console,
    [switch]$InstallAutostart,
    [switch]$UninstallAutostart,
    [switch]$Verbose
)

$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'

# ---------- пути ----------
# AutoSwitch лежит в папке DPI (например C:\dpi), а zapret — в подпапке версии.
# Папку zapret задаём в конфиге (zapretDir) или через -ZapretDir.
#   'auto'           — сам выбрать свежайшую папку zapret-discord-youtube-*
#   'имя_подпапки'   — конкретная подпапка в папке DPI
#   'C:\путь\zapret' — полный путь
$DpiRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$CfgFile = if ($ConfigPath) { $ConfigPath } else { Join-Path $DpiRoot 'AutoSwitch.config.json' }
$LogFile = Join-Path $DpiRoot 'AutoSwitch.log'
$LogDir  = Join-Path $DpiRoot 'logs'

$AutoSwitchVersion = '2.3.0'
$script:LogRotateHours = 12   # текущий лог живёт 12 часов, потом уходит в архив
$script:LogKeepDays    = 7    # архивы храним неделю

function Invoke-LogRotation {
    try {
        if (Test-Path -LiteralPath $LogFile) {
            $item = Get-Item -LiteralPath $LogFile
            if (((Get-Date) - $item.CreationTime).TotalHours -ge $script:LogRotateHours) {
                if (-not (Test-Path -LiteralPath $LogDir)) { New-Item -ItemType Directory -Path $LogDir -Force | Out-Null }
                $dest = Join-Path $LogDir ('AutoSwitch-{0}.log' -f $item.CreationTime.ToString('yyyyMMdd-HHmmss'))
                Move-Item -LiteralPath $LogFile -Destination $dest -Force
            }
        }
        if (Test-Path -LiteralPath $LogDir) {
            Get-ChildItem -LiteralPath $LogDir -Filter 'AutoSwitch-*.log' -File -ErrorAction SilentlyContinue |
                Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-$script:LogKeepDays) } |
                Remove-Item -Force -ErrorAction SilentlyContinue
        }
    } catch {}
}

function Write-Log {
    param([string]$Msg, [string]$Color = 'Gray')
    if (-not $script:nextLogCheck -or (Get-Date) -ge $script:nextLogCheck) {
        $script:nextLogCheck = (Get-Date).AddMinutes(5)
        Invoke-LogRotation
    }
    $line = '{0}  {1}' -f (Get-Date -Format 'HH:mm:ss'), $Msg
    try { Add-Content -LiteralPath $LogFile -Value $line -Encoding UTF8 } catch {}
    Write-Host $line -ForegroundColor $Color
}

# перехват ЛЮБОЙ завершающей ошибки -> в лог (чтобы красная надпись не терялась)
trap {
    Write-Log ('ОШИБКА: ' + $_.Exception.Message) 'Red'
    Write-Log ('  ' + $_.InvocationInfo.PositionMessage) 'Red'
    Write-Log ('  ' + $_.ScriptStackTrace) 'Red'
    if ($script:ni) { try { $script:ni.Visible = $false } catch {} }
    exit 1
}

# ---------- конфиг ----------
$DefaultConfig = [ordered]@{
    zapretDir        = 'auto'  # папка zapret: 'auto' | имя подпапки | полный путь
    probeIntervalSec = 2      # как часто проверять связь (сек)
    slowThresholdMs  = 1200   # задержка, выше которой считаем "медленно"
    failSwitchCount  = 3      # сколько подряд неудачных проверок до переключения
    slowSwitchCount  = 4      # сколько подряд "медленных" проверок до переключения
    graceCycles      = 2      # сколько проверок НЕ судить после переключения (связь должна устаканиться)
    historySize      = 5      # окно усреднения задержки
    startStrategy    = ''     # имя .bat для старта (пусто = первый по списку / лучший)
    strategyPool     = @('general (ALT).bat','general (ALT4).bat','general (ALT11).bat','general (ALT12).bat')  # небольшой набор стратегий (пусто = все)
    autoRanking      = $true  # вести историю стабильности и ротировать по рейтингу
    benchmark        = $false # прогнать все стратегии и выбрать лучшую при старте
    benchmarkSeconds = 6      # сколько секунд тестировать каждую стратегию в бенчмарке
    probeTimeoutMs   = 2000   # таймаут одного запроса
    autoSwitch       = $true  # главный выключатель авто-переключения
    injectDomains    = $true  # подсаживать extraDomains в zapret (list-general-user.txt) при старте
    telegramProbe    = $true  # проверять Telegram-домен (только инфо)
    telegramSwitch   = $false # переключать стратегию из-за Telegram (по умолч. ВЫКЛ — чтобы не ломать YouTube)
    browserListen    = $true  # слушать реальные ошибки из расширения браузера (127.0.0.1)
    browserPort      = 8787   # порт приёмника расширения
    disorderVariants = @('1,midsld-1','1,sld+2,midsld+2,endhost-3','1,midsld','1,midsld+1,sld')  # вариации позиции multidisorder (пусто = не подменять). "Без disorder" (оригинал стратегии) добавляется автоматически как ещё один вариант в рейтинге.
    extraDomains     = @('modesthate.dpdns.org')  # домены TgWsProxy/прочего для zapret и проверки
}

if (Test-Path -LiteralPath $CfgFile) {
    try {
        $json = Get-Content -LiteralPath $CfgFile -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($k in @($DefaultConfig.Keys)) {
            if ($json.PSObject.Properties.Name -contains $k) { $DefaultConfig[$k] = $json.$k }
        }
    } catch { Write-Log "Не удалось прочитать конфиг, беру значения по умолчанию" 'DarkYellow' }
}

# аргументы командной строки перекрывают конфиг
if ($ZapretDir)         { $DefaultConfig['zapretDir'] = $ZapretDir }
if ($Benchmark)         { $DefaultConfig['benchmark'] = $true }
if ($StartStrategy)     { $DefaultConfig['startStrategy'] = $StartStrategy }
if ($IntervalSec -gt 0) { $DefaultConfig['probeIntervalSec'] = $IntervalSec }
if ($SlowMs -gt 0)      { $DefaultConfig['slowThresholdMs'] = $SlowMs }

$Cfg = $DefaultConfig

# доп. домены можно держать в отдельном файле (удобно править без конфига)
$ExtraDomainsFile = Join-Path $DpiRoot 'AutoSwitch.extra-domains.txt'
if (Test-Path -LiteralPath $ExtraDomainsFile) {
    $extra = Get-Content -LiteralPath $ExtraDomainsFile |
        Where-Object { $_.Trim() -and -not $_.Trim().StartsWith('#') } |
        ForEach-Object { $_.Trim() }
    if ($extra) { $Cfg.extraDomains = @(@($Cfg.extraDomains) + @($extra) | Select-Object -Unique) }
}

# ---------- резолв папки zapret ----------
# zapret 2.x переименовал winws.exe -> winws2.exe, поэтому принимаем оба.
function Test-ZapretExe {
    param([string]$Dir)
    if (-not $Dir) { return $false }
    return (Test-Path -LiteralPath (Join-Path $Dir 'bin\winws.exe')) -or (Test-Path -LiteralPath (Join-Path $Dir 'bin\winws2.exe'))
}

function Resolve-ZapretDir {
    param([string]$Spec)
    # 1) абсолютный путь
    if ($Spec -and $Spec -ne 'auto' -and (Test-Path -LiteralPath $Spec -PathType Container)) {
        $cand = (Resolve-Path -LiteralPath $Spec).Path
        if (Test-ZapretExe $cand) { return $cand }
    }
    # 2) имя подпапки в папке DPI
    if ($Spec -and $Spec -ne 'auto') {
        $cand = Join-Path $DpiRoot $Spec
        if (Test-ZapretExe $cand) { return $cand }
    }
    # 3) авто: подпапки с winws(2).exe -> свежайшая по версии, затем по дате
    $cands = @()
    foreach ($d in Get-ChildItem -LiteralPath $DpiRoot -Directory -ErrorAction SilentlyContinue) {
        if (Test-ZapretExe $d.FullName) {
            $ver = 0
            if ($d.Name -match '(\d+)\.(\d+)\.(\d+)') {
                $ver = [int]$matches[1] * 10000 + [int]$matches[2] * 100 + [int]$matches[3]
            }
            $cands += [pscustomobject]@{ Path = $d.FullName; Ver = $ver; Time = $d.LastWriteTime }
        }
    }
    if ($cands.Count -eq 0) { return $null }
    return ($cands | Sort-Object Ver, Time -Descending | Select-Object -First 1).Path
}

$Root = Resolve-ZapretDir -Spec $Cfg.zapretDir
if (-not $Root) {
    Write-Host ("ОШИБКА: не найдена папка zapret (zapretDir='{0}'). Положите AutoSwitch в папку DPI (например C:\dpi), где лежат папки zapret-discord-youtube-*." -f $Cfg.zapretDir) -ForegroundColor Red
    Read-Host 'Enter для выхода'; exit 1
}
$Bin   = Join-Path $Root 'bin'
$LISTS = Join-Path $Root 'lists'
$LUA   = Join-Path $Root 'lua'
# 2.x использует winws2.exe, 1.x — winws.exe
$WinwsExeName  = if (Test-Path -LiteralPath (Join-Path $Bin 'winws2.exe')) { 'winws2.exe' } else { 'winws.exe' }
$Winws         = Join-Path $Bin $WinwsExeName
$script:WinwsProc = [IO.Path]::GetFileNameWithoutExtension($WinwsExeName)  # 'winws2' или 'winws'

# ---------- проверка окружения ----------
if (-not (Test-Path -LiteralPath $Winws)) {
    Write-Host "ОШИБКА: не найден $Winws." -ForegroundColor Red
    Read-Host 'Enter для выхода'; exit 1
}

# права администратора
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
          ).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    $argList = @('-NoProfile')
    if (-not $Console) { $argList += @('-WindowStyle', 'Hidden') }
    $argList += @('-ExecutionPolicy', 'Bypass', '-File', ('"' + $PSCommandPath + '"'))
    if ($Console)             { $argList += '-Console' }
    if ($InstallAutostart)    { $argList += '-InstallAutostart' }
    if ($UninstallAutostart)  { $argList += '-UninstallAutostart' }
    if ($Benchmark)           { $argList += '-Benchmark' }
    if ($StartStrategy)       { $argList += ('-StartStrategy "' + $StartStrategy + '"') }
    if ($ZapretDir)           { $argList += ('-ZapretDir "' + $ZapretDir + '"') }
    if ($IntervalSec -gt 0)   { $argList += ('-IntervalSec ' + $IntervalSec) }
    if ($SlowMs -gt 0)        { $argList += ('-SlowMs ' + $SlowMs) }
    if ($ConfigPath)          { $argList += ('-ConfigPath "' + $ConfigPath + '"') }
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'powershell.exe'
    $psi.Arguments = $argList -join ' '
    $psi.Verb = 'RunAs'
    if (-not $Console) { $psi.WindowStyle = [System.Diagnostics.ProcessWindowStyle]::Hidden }
    [void][System.Diagnostics.Process]::Start($psi)
    exit
}

# ---------- автозапуск ----------
if ($InstallAutostart -or $UninstallAutostart) {
    $taskName = 'AutoSwitch'
    # Если рядом лежит AutoSwitch.exe (нативный лаунчер) — автозапуск ставим через него:
    # его манифест сам просит права администратора один раз, без лишних окон/вложенных powershell.
    # Если exe нет — используем старый способ (powershell.exe -File ...).
    $exePath = Join-Path $DpiRoot 'AutoSwitch.exe'
    $useExe  = Test-Path -LiteralPath $exePath
    $taskExe  = if ($useExe) { $exePath } else { 'powershell.exe' }
    $taskArgs = if ($useExe) { '' } else { '-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "' + $PSCommandPath + '"' }
    if ($UninstallAutostart) {
        try {
            Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction Stop
            Write-Host 'Автозапуск (Планировщик) удалён.' -ForegroundColor Green
        } catch {
            $lnk = Join-Path ([Environment]::GetFolderPath('Startup')) 'AutoSwitch.lnk'
            if (Test-Path -LiteralPath $lnk) { Remove-Item -LiteralPath $lnk -Force; Write-Host 'Автозапуск (ярлык) удалён.' -ForegroundColor Green }
            else { Write-Host 'Автозапуск не был установлен.' -ForegroundColor Yellow }
        }
        exit
    }
    try {
        $action    = if ($taskArgs) { New-ScheduledTaskAction -Execute $taskExe -Argument $taskArgs -WorkingDirectory $DpiRoot }
                     else            { New-ScheduledTaskAction -Execute $taskExe -WorkingDirectory $DpiRoot }
        $trigger   = New-ScheduledTaskTrigger -AtLogOn
        $principal = New-ScheduledTaskPrincipal -UserId ([Security.Principal.WindowsIdentity]::GetCurrent().Name) -LogonType Interactive -RunLevel Highest
        $settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew
        Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force -ErrorAction Stop | Out-Null
        Write-Host 'Автозапуск установлен (Планировщик: при входе в Windows, скрыто, без UAC).' -ForegroundColor Green
    } catch {
        Write-Host ('Планировщик недоступен (' + $_.Exception.Message + '). Делаю ярлык в автозагрузке...') -ForegroundColor DarkYellow
        $lnk = Join-Path ([Environment]::GetFolderPath('Startup')) 'AutoSwitch.lnk'
        $ws  = New-Object -ComObject WScript.Shell
        $sc  = $ws.CreateShortcut($lnk)
        $sc.TargetPath = $taskExe
        $sc.Arguments  = $taskArgs
        $sc.WorkingDirectory = $DpiRoot
        $sc.WindowStyle = 7
        $sc.Description = 'AutoSwitch (zapret)'
        $sc.Save()
        Write-Host ('Автозапуск установлен (ярлык): ' + $lnk) -ForegroundColor Green
    }
    exit
}

# ---------- один экземпляр (с автозахватом) ----------
$script:mutex = New-Object System.Threading.Mutex($false, 'Local\AutoSwitchZapret')
try { $gotMutex = $script:mutex.WaitOne(0) }
catch [System.Threading.AbandonedMutexException] { $gotMutex = $true }
if (-not $gotMutex) {
    Write-Log 'Другой экземпляр AutoSwitch уже запущен — завершаю его и беру управление...' 'Yellow'
    # завершаем другие powershell с AutoSwitch.ps1 (кроме себя)
    Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -like '*AutoSwitch.ps1*' } |
        ForEach-Object { try { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue } catch {} }
    # winws перезапустится ниже (имя exe зависит от версии: winws / winws2)
    Get-Process -Name @('winws','winws2') -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 1500
    try { $gotMutex = $script:mutex.WaitOne(0) }
    catch [System.Threading.AbandonedMutexException] { $gotMutex = $true }
}
if (-not $gotMutex) {
    Write-Log 'Не удалось завершить другой экземпляр. Завершаю этот.' 'Yellow'
    exit
}

# служба zapret мешает — AutoSwitch сам её убирает (winws под службой не перезапускается нормально)
$svc = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
if ($svc) {
    Write-Log 'Обнаружена служба "zapret" — удаляю её (конфликтует с AutoSwitch)...' 'Yellow'
    try { net stop 'zapret' >$null 2>&1 } catch {}
    try { sc.exe delete 'zapret' >$null 2>&1 } catch {}
    Start-Sleep -Milliseconds 800
    Write-Log 'Служба zapret удалена.' 'Green'
}
# подчищаем остатки WinDivert
try { sc.exe delete 'WinDivert'   >$null 2>&1 } catch {}
try { sc.exe delete 'WinDivert14' >$null 2>&1 } catch {}

# включаем TCP timestamps (как это делает service.bat)
try { netsh interface tcp set global timestamps=enabled >$null 2>&1 } catch {}

# ---------- game filter (как в service.bat) ----------
function Get-GameFilter {
    $f = Join-Path $Root 'utils\game_filter.enabled'
    $tcp = 12; $udp = 12; $game = 12
    if (Test-Path -LiteralPath $f) {
        $mode = 'disabled'; $tcpR = '1024-65535'; $udpR = '1024-65535'
        foreach ($ln in Get-Content -LiteralPath $f) {
            if ($ln -match '^mode=(.*)')   { $mode = $matches[1].Trim() }
            if ($ln -match '^tcp=(.*)')    { $tcpR = $matches[1].Trim() }
            if ($ln -match '^udp=(.*)')    { $udpR = $matches[1].Trim() }
        }
        switch ($mode) {
            'all' { $game = $tcpR; $tcp = $tcpR; $udp = $udpR }
            'tcp' { $game = $tcpR; $tcp = $tcpR; $udp = 12 }
            'udp' { $game = $udpR; $tcp = 12;  $udp = $udpR }
            default { $game = 12; $tcp = 12; $udp = 12 }
        }
    }
    return @{ tcp = $tcp; udp = $udp; game = $game }
}
$GF = Get-GameFilter

# ---------- статистика и адаптивный рейтинг стратегий ----------
$StatsFile = Join-Path $DpiRoot 'AutoSwitch.stats.json'
$script:Stats = @{}

function Load-Stats {
    if (Test-Path -LiteralPath $StatsFile) {
        try {
            $json = Get-Content -LiteralPath $StatsFile -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($prop in $json.PSObject.Properties) {
                $script:Stats[$prop.Name] = [ordered]@{
                    Score          = [double]$prop.Value.Score
                    SuccessSeconds = [double]$prop.Value.SuccessSeconds
                    Fails          = [int]$prop.Value.Fails
                    LastUsed       = "$($prop.Value.LastUsed)"
                }
            }
        } catch {}
    }
}

function Save-Stats {
    try {
        $script:Stats | ConvertTo-Json -Depth 3 | Set-Content -LiteralPath $StatsFile -Encoding UTF8
    } catch {}
}

# Полный сброс накопленного рейтинга (например, при переезде на другую сеть/комп).
# Делает резервную копию старого файла рядом (на случай случайного нажатия),
# не трогает конфиг/лог/домены.
function Reset-Stats {
    try {
        if (Test-Path -LiteralPath $StatsFile) {
            $backup = Join-Path $DpiRoot ('AutoSwitch.stats.backup-{0}.json' -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
            Copy-Item -LiteralPath $StatsFile -Destination $backup -Force -ErrorAction SilentlyContinue
        }
    } catch {}
    $script:Stats = @{}
    Save-Stats
    Write-Log 'Рейтинг стратегий сброшен (новая сеть/комп). Старая копия сохранена рядом (AutoSwitch.stats.backup-*.json).' 'Yellow'
}

function Update-StrategyScore {
    param([string]$StrategyName, [string]$Key, [double]$DurationSec, [bool]$Failed)
    $k = if ($Key) { $Key } else { $StrategyName }
    if (-not $script:Stats.ContainsKey($k)) {
        $script:Stats[$k] = [ordered]@{
            Score          = 100.0
            SuccessSeconds = 0.0
            Fails          = 0
            LastUsed       = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
        }
    }
    $st = $script:Stats[$k]
    $st.LastUsed = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
    if ($Failed) {
        $st.Fails++
        # Штраф за сбой, но если стратегия продержалась долго — штраф меньше
        $penalty = if ($DurationSec -gt 300) { 10.0 } elseif ($DurationSec -gt 60) { 20.0 } else { 35.0 }
        $st.Score = [math]::Max(5.0, $st.Score - $penalty)
    } else {
        $st.SuccessSeconds += $DurationSec
        # Поощрение за каждую минуту стабильной работы
        $bonus = ($DurationSec / 60.0) * 2.0
        $st.Score = [math]::Min(200.0, $st.Score + $bonus)
    }
    Save-Stats
}

# лучшая вариация disorder для конкретной стратегии (по накопленному рейтингу).
# Индекс $variants.Count (на единицу больше последнего реального варианта) означает
# "без подмены" — оригинальное значение multidisorder из .bat/service.bat. Он тоже
# участвует в конкурсе на равных: вдруг для конкретной стратегии/сети стабильнее
# вообще не трогать disorder.
function Get-BestVariantIndex {
    param([string]$StrategyName)
    $variants = $Cfg.disorderVariants
    if (-not $variants -or $variants.Count -eq 0) { return -1 }
    $noOverrideIdx = $variants.Count
    $best = $noOverrideIdx; $bestScore = -1.0
    for ($i = 0; $i -le $noOverrideIdx; $i++) {
        $key = ('{0}|v{1}' -f $StrategyName, $i)
        $sc = if ($script:Stats.ContainsKey($key)) { [double]$script:Stats[$key].Score } else { 100.0 }
        if ($sc -gt $bestScore) { $bestScore = $sc; $best = $i }
    }
    return $best
}

# По индексу вариации возвращает строку для подмены multidisorder:pos=... или $null,
# если индекс "вне списка" — значит выбран вариант "без подмены" (оригинал стратегии).
function Get-VariantOverrideString {
    param([int]$VariantIdx)
    $variants = $Cfg.disorderVariants
    if (-not $variants -or $variants.Count -eq 0) { return $null }
    if ($VariantIdx -ge 0 -and $VariantIdx -lt $variants.Count) { return $variants[$VariantIdx] }
    return $null  # индекс == $variants.Count -> "без подмены"
}

# Текст для лога: отличает "подмена выключена в конфиге" (VariantIdx = -1) от
# "выбран вариант 'без override'" (VariantIdx >= 0, но VariantOverride = $null).
function Get-VariantLogText {
    param([string]$VariantOverride, [int]$VariantIdx)
    if ($VariantIdx -lt 0) { return '' }
    if ($VariantOverride) { return ' | disorder: ' + $VariantOverride }
    return ' | disorder: оригинал (без подмены)'
}

function Get-NextBestStrategy {
    param([pscustomobject]$CurrentStrategy, [array]$AllStrategies)
    if (-not $Cfg.autoRanking -or $AllStrategies.Count -le 1) {
        $idx = [array]::IndexOf(($AllStrategies | ForEach-Object { $_.Name }), $CurrentStrategy.Name)
        return $AllStrategies[($idx + 1) % $AllStrategies.Count]
    }
    # Сортируем все кроме текущей по Score (по убыванию)
    $candidates = $AllStrategies | Where-Object { $_.Name -ne $CurrentStrategy.Name }
    $sorted = $candidates | Sort-Object -Descending {
        if ($script:Stats.ContainsKey($_.Name)) { [double]$script:Stats[$_.Name].Score } else { 100.0 }
    }
    return $sorted[0]
}

# ---------- подсадка доменов в zapret (универсально, переживает обновления) ----------
# Каждый запуск доливает extraDomains в lists\list-general-user.txt, если их там нет.
# Этот файл winws читает как --hostlist, поэтому домен получает desync.
# При обновлении zapret (новая папка версии) AutoSwitch снова всё добавит.
function Add-ExtraDomains {
    if (-not $Cfg.injectDomains) { return }
    if (-not $Cfg.extraDomains -or $Cfg.extraDomains.Count -eq 0) { return }
    $userList = Join-Path $LISTS 'list-general-user.txt'
    if (-not (Test-Path -LiteralPath $LISTS)) { New-Item -ItemType Directory -Path $LISTS -Force | Out-Null }
    if (-not (Test-Path -LiteralPath $userList)) { Set-Content -LiteralPath $userList -Value '# user domains' -Encoding UTF8 }
    $existing = @{}
    foreach ($ln in Get-Content -LiteralPath $userList) { $existing[$ln.Trim().ToLower()] = $true }
    $added = @()
    foreach ($d in $Cfg.extraDomains) {
        $dd = "$d".Trim()
        if ($dd -and -not $existing.ContainsKey($dd.ToLower())) {
            Add-Content -LiteralPath $userList -Value $dd -Encoding UTF8
            $added += $dd
        }
    }
    if ($added.Count -gt 0) { Write-Log ("Добавлены домены в zapret: {0}" -f ($added -join ', ')) 'Cyan' }
}

# ---------- список стратегий ----------
function Get-Strategies {
    $all = Get-ChildItem -LiteralPath $Root -Filter 'general*.bat' -File |
        Where-Object { $_.Name -notlike 'service*' } |
        Sort-Object Name |
        ForEach-Object { [pscustomobject]@{ Name = $_.Name; Path = $_.FullName } }
    $pool = $Cfg.strategyPool
    if ($pool -and $pool.Count -gt 0) {
        $sel = @()
        foreach ($n in $pool) {
            $m = $all | Where-Object { $_.Name -eq $n } | Select-Object -First 1
            if ($m) { $sel += $m }
        }
        if ($sel.Count -gt 0) { return $sel }
    }
    return $all
}

# ---------- парсинг аргументов winws из .bat ----------
# ---------- YouTube WS (2.x): читаем utils\youtube_ws.enabled как service.bat ----------
function Get-YoutubeWS {
    $f = Join-Path $Root 'utils\youtube_ws.enabled'
    $mode = 'ws-disorder'
    if (Test-Path -LiteralPath $f) {
        foreach ($ln in Get-Content -LiteralPath $f) {
            if ($ln -match '^\s*mode\s*=\s*([a-z0-9-]+)') { $mode = $matches[1].Trim() }
        }
    }
    $actions = ''; $extra = ''
    switch ($mode) {
        'disabled'     { }
        'ws-fake'      { $actions = '--lua-desync=fake:blob=gz:tcp_seq=-10000:tcp_ack=-66000:ip_id=zero:repeats=5 --lua-desync=multidisorder:pos=1,midsld:ip_id=zero'; $extra = '--blob=gz:0x00000000' }
        'ws-disorder2' { $actions = '--lua-desync=multidisorder:pos=1,sld+2,midsld+2,endhost-3:ip_id=zero' }
        default        { $actions = '--lua-desync=multidisorder:pos=1,midsld-1:ip_id=zero' }
    }
    if ($mode -eq 'disabled') { return @{ Options = ''; Profile = '' } }
    $options = '--wf-tcp-empty=1 --ipcache-hostname=1 --lua-init=@"..\lua\wssize-compensate.lua" --lua-init=@"..\lua\wssize-retry.lua"'
    if ($extra) { $options = "$options $extra" }
    $profile = ('--name=GooglevideoWS --filter-tcp=443 --hostlist-domains=googlevideo.com --payload=all --in-range=-s1 --lua-desync=wssize_first_retry --lua-desync=wssize_compensate --in-range=x --lua-desync=wssize:wsize=1:scale=1 --payload=tls_client_hello {0} --new' -f $actions)
    return @{ Options = $options; Profile = $profile }
}

function Get-WinwsArgs {
    param([string]$BatPath)
    $raw = Get-Content -LiteralPath $BatPath -Raw -Encoding UTF8
    $m = [regex]::Match($raw, 'winws2?\.exe')
    if (-not $m.Success) { throw "В $BatPath не найден winws(2).exe" }
    # разбор как в service.bat: строки команды идут до последней без '^', пустые пропускаем
    $lines = $raw.Substring($m.Index + $m.Length) -split "\r?\n"
    $parts = @()
    $capture = $false
    foreach ($ln in $lines) {
        $l = $ln
        if (-not $capture) {
            if ($l.Trim() -eq '') { continue }
            $l = $l.TrimStart()
            if ($l.StartsWith('"')) { $l = $l.Substring(1) }
            $capture = $true
        }
        if ($l.Trim() -eq '') { continue }
        $cont = $l.TrimEnd().EndsWith('^')
        if ($cont) { $l = $l.TrimEnd(); $l = $l.Substring(0, $l.Length - 1) }
        $parts += $l.Trim()
        if (-not $cont) { break }
    }
    $rest = $parts -join ' '

    # подстановка переменных
    $binPat  = $Bin   + '\'
    $listPat = $LISTS + '\'
    $luaPat  = $LUA   + '\'
    $ws = Get-YoutubeWS
    $rest = $rest.Replace('%GameFilterTCP%', [string]$GF.tcp)
    $rest = $rest.Replace('%GameFilterUDP%', [string]$GF.udp)
    $rest = $rest.Replace('%GameFilter%',    [string]$GF.game)
    $rest = $rest.Replace('%YoutubeWSOptions%', $ws.Options)
    $rest = $rest.Replace('%YoutubeWSProfile%', $ws.Profile)
    $rest = $rest.Replace('%BIN%',   $binPat)
    $rest = $rest.Replace('%LISTS%', $listPat)
    $rest = $rest.Replace('%LUA%',   $luaPat)
    $rest = $rest.Replace('%~dp0bin\',   $binPat)
    $rest = $rest.Replace('%~dp0lists\', $listPat)
    $rest = $rest.Replace('%~dp0lua\',   $luaPat)
    $rest = $rest.Replace('%~dp0', $Root + '\')

    # тюнинг: подменяем позицию multidisorder на выбранную вариацию (если задана)
    if ($script:variantOverride -and ($rest -match 'multidisorder:pos=')) {
        $rest = [regex]::Replace($rest, 'multidisorder:pos=[^ :"]+', ('multidisorder:pos=' + $script:variantOverride))
    }

    $rest = [regex]::Replace($rest, '\s+', ' ')
    return $rest.Trim()
}

# ---------- запуск / остановка winws ----------
function Stop-Winws {
    $p = Get-Process -Name $script:WinwsProc -ErrorAction SilentlyContinue
    if ($p) {
        $p | Stop-Process -Force -ErrorAction SilentlyContinue
        $t = [Diagnostics.Stopwatch]::StartNew()
        while (Get-Process -Name $script:WinwsProc -ErrorAction SilentlyContinue) {
            if ($t.ElapsedMilliseconds -gt 4000) { break }
            Start-Sleep -Milliseconds 150
        }
        Start-Sleep -Milliseconds 700   # даём WinDivert освободить хэндлы
    }
}

function Start-Strategy {
    param([pscustomobject]$Strategy)
    $args = Get-WinwsArgs -BatPath $Strategy.Path
    if ($Verbose) { Write-Log ("ARGS: " + $args) 'DarkGray' }
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName         = $Winws
    $psi.Arguments        = $args
    $psi.WorkingDirectory = $Bin
    $psi.UseShellExecute  = $true
    $psi.WindowStyle      = 'Minimized'
    [void][System.Diagnostics.Process]::Start($psi)
    # ждём, пока winws поднимется
    $t = [Diagnostics.Stopwatch]::StartNew()
    while ($t.ElapsedMilliseconds -lt 5000) {
        if (Get-Process -Name $script:WinwsProc -ErrorAction SilentlyContinue) { Start-Sleep -Milliseconds 400; return $true }
        Start-Sleep -Milliseconds 200
    }
    return $false
}

# ---------- мультипоточные пробы ----------
# curl.exe (Schannel) ближе к браузеру и терпимее к fooling=badseq, чем .NET HttpClient.
$ProbeScript = {
    param($Url, $TimeoutMs, $AnyCode)
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $curl = Join-Path $env:SystemRoot 'System32\curl.exe'
    if (Test-Path -LiteralPath $curl) {
        $secs = [math]::Max(1, [int][math]::Floor($TimeoutMs / 1000))
        $code = & $curl -s -o NUL -w '%{http_code}' --max-time $secs --ssl-no-revoke $Url 2>$null
        $sw.Stop()
        $ci = 0
        [void][int]::TryParse([string]$code, [ref]$ci)
        $ok = if ($AnyCode) { $ci -ne 0 } else { ($ci -ge 200 -and $ci -lt 400) }
        return [pscustomobject]@{ ok = $ok; ms = [math]::Round($sw.Elapsed.TotalMilliseconds); code = $ci }
    }
    # fallback: .NET HttpClient
    $handler = New-Object System.Net.Http.HttpClientHandler
    $handler.UseProxy = $false
    $client = New-Object System.Net.Http.HttpClient($handler)
    $client.Timeout = [TimeSpan]::FromMilliseconds($TimeoutMs)
    try {
        $resp = $client.GetAsync($Url).GetAwaiter().GetResult()
        $sw.Stop()
        $code = [int]$resp.StatusCode
        $ok = if ($AnyCode) { $code -ne 0 } else { ($code -ge 200 -and $code -lt 400) }
        return [pscustomobject]@{ ok = $ok; ms = [math]::Round($sw.Elapsed.TotalMilliseconds); code = $code }
    } catch {
        $sw.Stop()
        return [pscustomobject]@{ ok = $false; ms = $TimeoutMs; code = 0 }
    } finally {
        $client.Dispose()
    }
}

# цели: [0]=YouTube (generate_204), [1]=Google/i.ytimg CDN (i.ytimg.com/vi_webp/...)
# далее — домены TgWsProxy (любой ответ)
$ProbeTargets = @(
    [pscustomobject]@{ Url = 'https://www.youtube.com/generate_204'; AnyCode = $false }
    [pscustomobject]@{ Url = 'https://i.ytimg.com/generate_204';     AnyCode = $true }
)
if ($Cfg.telegramProbe -and $Cfg.extraDomains) {
    foreach ($d in $Cfg.extraDomains) {
        if ("$d".Trim()) {
            $ProbeTargets += [pscustomobject]@{ Url = ('https://' + "$d".Trim() + '/'); AnyCode = $true }
        }
    }
}

# пул runspace'ов создаём один раз и переиспользуем (это и есть "мультипоток")
$Pool = [runspacefactory]::CreateRunspacePool(1, $ProbeTargets.Count + 3)
$Pool.Open()

# базовая проверка "интернет вообще есть" (TCP до 1.1.1.1, не блокируется)
function Test-InternetBaseline {
    $c = New-Object System.Net.Sockets.TcpClient
    try {
        $t = $c.ConnectAsync('1.1.1.1', 443)
        if ($t.Wait(1500)) { return $true }
        return $false
    } catch { return $false } finally { $c.Close() }
}

function Invoke-Probes {
    $jobs = @()
    foreach ($t in $ProbeTargets) {
        $ps = [powershell]::Create().AddScript($ProbeScript).AddArgument($t.Url).AddArgument($Cfg.probeTimeoutMs).AddArgument($t.AnyCode)
        $ps.RunspacePool = $Pool
        $jobs += [pscustomobject]@{ ps = $ps; handle = $ps.BeginInvoke() }
    }
    $res = foreach ($j in $jobs) {
        try {
            $r = $null
            # Даем таймаут на извлечение, чтобы не зависнуть в UI потоке
            $waitH = $j.handle.AsyncWaitHandle
            if ($waitH.WaitOne($Cfg.probeTimeoutMs + 500)) {
                $r = $j.ps.EndInvoke($j.handle)
            }
            if (-not $r) {
                $r = [pscustomobject]@{ ok = $false; ms = $Cfg.probeTimeoutMs; code = 0 }
            }
            $r
        }
        catch { [pscustomobject]@{ ok = $false; ms = $Cfg.probeTimeoutMs; code = 0 } }
        finally {
            try { $j.ps.Dispose() } catch {}
        }
    }
    return @($res)
}

# ---------- оценка здоровья ----------
# ok = YouTube отвечает. Задержка не должна ломать рабочий просмотр.
function Get-Health {
    $r = Invoke-Probes
    $yt = $r[0]; $gv = $r[1]
    $ok = $yt.ok -or $gv.ok
    $lat = if ($yt.ok -and $gv.ok) { [math]::Round((($yt.ms + $gv.ms) / 2)) }
           elseif ($yt.ok) { $yt.ms }
           elseif ($gv.ok) { $gv.ms }
           else { [math]::Round((($yt.ms + $gv.ms) / 2)) }
    # Считаем 'slow' только если есть реальный обвал (> slowThresholdMs), 
    # чтобы не рвать буфер на вполне нормальных 600-800мс
    $slow = $ok -and ($lat -gt $Cfg.slowThresholdMs)
    $tg = if ($r.Count -ge 3) { $r[2] } else { $null }
    return [pscustomobject]@{ ok = $ok; slow = $slow; lat = $lat; yt = $yt; gv = $gv; tg = $tg }
}

# ---------- бенчмарк: прогон всех стратегий ----------
function Invoke-Benchmark {
    param([array]$Strategies)
    Write-Log '=== БЕНЧМАРК: тестирую все стратегии (это займёт время) ===' 'Cyan'
    $scores = @()
    foreach ($s in $Strategies) {
        Write-Host ("  Тест: {0} ... " -f $s.Name) -NoNewline -ForegroundColor Cyan
        Stop-Winws
        if (-not (Start-Strategy -Strategy $s)) { Write-Host 'не запустилась' -ForegroundColor Red; $scores += [pscustomobject]@{ s = $s; score = -1 }; continue }
        Start-Sleep -Seconds 2   # прогрев
        $latSum = 0; $okCount = 0; $n = [math]::Max(1, [int]($Cfg.benchmarkSeconds / $Cfg.probeIntervalSec))
        for ($i = 0; $i -lt $n; $i++) {
            $h = Get-Health
            if ($h.ok) { $okCount++; $latSum += $h.lat }
            Start-Sleep -Seconds $Cfg.probeIntervalSec
        }
        # score: выше = лучше (доля успехов / средняя задержка)
        $avgLat = if ($okCount -gt 0) { $latSum / $okCount } else { 99999 }
        $score = ($okCount / $n) * 1000 - $avgLat
        Write-Host ("ok={0}/{1} avg={2}мс score={3}" -f $okCount, $n, [math]::Round($avgLat), [math]::Round($score)) -ForegroundColor Green
        $scores += [pscustomobject]@{ s = $s; score = $score }
    }
    $best = $scores | Sort-Object score -Descending | Select-Object -First 1
    Write-Log ("ЛУЧШАЯ: {0}" -f $best.s.Name) 'Green'
    return $best.s
}

# ============================================================
#                            СТАРТ
# ============================================================
$strategies = Get-Strategies
if ($strategies.Count -eq 0) { Write-Host 'Не найдены general*.bat' -ForegroundColor Red; Read-Host 'Enter'; exit 1 }

Write-Log '===================================================' 'DarkGray'
Write-Log ('AutoSwitch v{0} запущен. Стратегий найдено: {1}' -f $AutoSwitchVersion, $strategies.Count) 'Cyan'
Write-Log ('Папка: {0}' -f $Root) 'DarkGray'
Write-Log ('Интервал проверки: {0}с | порог медленно: {1}мс | авто-свитч: {2}' -f $Cfg.probeIntervalSec, $Cfg.slowThresholdMs, $Cfg.autoSwitch) 'DarkGray'
Write-Log '===================================================' 'DarkGray'

# выбор стартовой стратегии
Load-Stats
$current = $null
if ($Cfg.benchmark) {
    $current = Invoke-Benchmark -Strategies $strategies
} elseif ($Cfg.startStrategy) {
    $current = $strategies | Where-Object { $_.Name -eq $Cfg.startStrategy } | Select-Object -First 1
} elseif ($Cfg.autoRanking -and $script:Stats.Count -gt 0) {
    # Берем стратегию с наивысшим накопленным рейтингом
    $sorted = $strategies | Sort-Object -Descending {
        if ($script:Stats.ContainsKey($_.Name)) { [double]$script:Stats[$_.Name].Score } else { 100.0 }
    }
    $current = $sorted[0]
}
if (-not $current) { $current = $strategies[0] }

# выбираем лучшую вариацию disorder для стартовой стратегии
$script:variantOverride = $null
$script:activeVariantIdx = -1
$vi = Get-BestVariantIndex -StrategyName $current.Name
if ($vi -ge 0) { $script:activeVariantIdx = $vi; $script:variantOverride = Get-VariantOverrideString -VariantIdx $vi }

Add-ExtraDomains

Stop-Winws
if (-not (Start-Strategy -Strategy $current)) {
    Write-Log ("Не удалось запустить стратегию {0}" -f $current.Name) 'Red'
    Read-Host 'Enter для выхода'; exit 1
}
$variantTxt = Get-VariantLogText -VariantOverride $script:variantOverride -VariantIdx $script:activeVariantIdx
Write-Log ("Активна стратегия: {0}{1}" -f $current.Name, $variantTxt) 'Green'

# ---------- состояние ----------
Load-Stats
$script:failStreak = 0
$script:slowStreak = 0
$script:tgStreak   = 0
$script:grace      = $Cfg.graceCycles
$script:hist       = New-Object System.Collections.ArrayList
$script:current    = $current
$script:strategyStartedAt = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
$nameList          = @($strategies | ForEach-Object { $_.Name })
$script:idxCur     = [array]::IndexOf($nameList, $current.Name)
$script:ni         = $null
$script:stop       = $false
$script:winwsDeaths = 0
$script:bstate     = $null

function Set-TrayText {
    param([string]$Text)
    if ($script:ni) {
        if ($Text.Length -gt 63) { $Text = $Text.Substring(0, 63) }
        try { $script:ni.Text = $Text } catch {}
    }
}

function Do-Cycle {
    # winws умер сам по себе (проверяем $script:WinwsProc, т.е. winws2 для Запрета 2)
    if (-not (Get-Process -Name $script:WinwsProc -ErrorAction SilentlyContinue)) {
        $script:winwsDeaths++
        if ($script:winwsDeaths -ge 3) {
            # стратегия не держит winws — переходим к следующей, а не зацикливаемся
            $script:idxCur = ($script:idxCur + 1) % $strategies.Count
            $next = $strategies[$script:idxCur]
            Write-Log ('winws не держится на {0} — перехожу на {1}' -f $script:current.Name, $next.Name) 'Magenta'
            Stop-Winws
            if (Start-Strategy -Strategy $next) { $script:current = $next }
            $script:winwsDeaths = 0
            $script:failStreak = 0; $script:slowStreak = 0; $script:tgStreak = 0
            $script:grace = $Cfg.graceCycles
            $script:hist.Clear()
            Set-TrayText ('[switch] ' + $script:current.Name)
            return
        }
        Write-Log ('winws не запущен ({0}/3) — перезапускаю текущую' -f $script:winwsDeaths) 'DarkYellow'
        Start-Strategy -Strategy $script:current | Out-Null
        $script:grace = $Cfg.graceCycles
        Set-TrayText ('winws restart | ' + $script:current.Name)
        return
    }
    else { $script:winwsDeaths = 0 }

    # grace-период после переключения: просто наблюдаем, не судим
    if ($script:grace -gt 0) {
        $h = Get-Health
        $tgTxt = if ($h.tg) { ' | tg={0}({1}мс)' -f $h.tg.ok, $h.tg.ms } else { '' }
        Write-Host ('  [grace {0}] {1} | yt={2}({3}к) {4}мс | gv={5}({6}к) {7}мс{8}' -f $script:grace, $script:current.Name, $h.yt.ok, $h.yt.code, $h.yt.ms, $h.gv.ok, $h.gv.code, $h.gv.ms, $tgTxt) -ForegroundColor DarkGray
        $script:grace--
        Set-TrayText ('[grace] ' + $script:current.Name)
        return
    }

    # проверка "интернет вообще есть"
    if (-not (Test-InternetBaseline)) {
        Write-Host '  [нет интернета] базовый канал 1.1.1.1 недоступен — жду, не переключаю' -ForegroundColor DarkYellow
        Set-TrayText ('нет интернета | ' + $script:current.Name)
        return
    }

    $h = Get-Health

    # реальный сигнал из браузера (расширение) — если в браузере сбой потока, форсируем свитч
    $bs = $script:bstate
    $nowMs = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    $browserFresh = $bs -and $bs.lastTs -and (($nowMs - $bs.lastTs) -lt 4000)
    $browserReportsFail = $browserFresh -and ($bs.status -eq 'FAIL')
    if ($browserReportsFail) {
        $h.ok = $false; $h.slow = $false
    }
    elseif ($browserFresh -and $bs.status -eq 'OK') {
        # Если curl видит отвал (yt=False/gv=False), не даем старому OK маскировать реальный сбой
        if ($h.yt.ok -or $h.gv.ok) { $h.ok = $true; $h.slow = $false }
    }

    # ведём окно задержки
    if ($h.ok) {
        [void]$script:hist.Add($h.lat)
        while ($script:hist.Count -gt $Cfg.historySize) { $script:hist.RemoveAt(0) }
    }
    $avg = if ($script:hist.Count) { [math]::Round(($script:hist | Measure-Object -Average).Average) } else { $h.lat }

    # Поощряем стратегию за каждые 30 секунд стабильной работы
    $nowSec = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    if ($h.ok -and ($nowSec - $script:strategyStartedAt) -ge 30) {
        Update-StrategyScore -StrategyName $script:current.Name -DurationSec 30 -Failed $false
        if ($script:activeVariantIdx -ge 0) {
            Update-StrategyScore -Key ('{0}|v{1}' -f $script:current.Name, $script:activeVariantIdx) -DurationSec 30 -Failed $false
        }
        $script:strategyStartedAt = $nowSec
    }

    $status = if ($h.ok -and -not $h.slow) { 'OK' } elseif ($h.ok -and $h.slow) { 'SLOW' } else { 'FAIL' }
    $color  = if ($status -eq 'OK') { 'Green' } elseif ($status -eq 'SLOW') { 'Yellow' } else { 'Red' }
    $tgTxt  = if ($h.tg) { ' | tg={0}({1}мс)' -f $h.tg.ok, $h.tg.ms } else { '' }
    Write-Host ('  [{0}] {1} | avg={2}мс | yt={3}({4}к) {5}мс gv={6}({7}к) {8}мс{9}' -f $status, $script:current.Name, $avg, $h.yt.ok, $h.yt.code, $h.yt.ms, $h.gv.ok, $h.gv.code, $h.gv.ms, $tgTxt) -ForegroundColor $color
    Set-TrayText ('[{0}] {1} {2}мс' -f $status, $script:current.Name, $avg)

    if (-not $Cfg.autoSwitch) { return }

    # накопление серий
    if (-not $h.ok) { $script:failStreak++; $script:slowStreak = 0 }
    elseif ($h.slow) { $script:slowStreak++; $script:failStreak = 0 }
    else { $script:failStreak = 0; $script:slowStreak = 0 }

    # Telegram-домен падает, но YouTube жив -> обычно это НЕ чинится сменой стратегии,
    # поэтому по умолчанию НЕ переключаем (telegramSwitch=false), только инфо.
    if ($h.tg -and $Cfg.telegramSwitch) {
        if (-not $h.tg.ok -and $h.ok) { $script:tgStreak++ } else { $script:tgStreak = 0 }
    } else { $script:tgStreak = 0 }

    $doSwitch = ($script:failStreak -ge $Cfg.failSwitchCount) -or ($script:slowStreak -ge $Cfg.slowSwitchCount) -or ($script:tgStreak -ge $Cfg.failSwitchCount) -or $browserReportsFail
    if (-not $doSwitch) { return }

    # --- ПЕРЕКЛЮЧЕНИЕ ---
    $nowSec = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $durSec = [math]::Max(1, ($nowSec - $script:strategyStartedAt))
    Update-StrategyScore -StrategyName $script:current.Name -DurationSec $durSec -Failed $true
    if ($script:activeVariantIdx -ge 0) {
        Update-StrategyScore -Key ('{0}|v{1}' -f $script:current.Name, $script:activeVariantIdx) -DurationSec $durSec -Failed $true
    }

    $next = Get-NextBestStrategy -CurrentStrategy $script:current -AllStrategies $strategies
    $nameList = @($strategies | ForEach-Object { $_.Name })
    $script:idxCur = [array]::IndexOf($nameList, $next.Name)

    # выбираем лучшую вариацию disorder для следующей стратегии
    $vi = Get-BestVariantIndex -StrategyName $next.Name
    $script:activeVariantIdx = $vi
    $script:variantOverride = Get-VariantOverrideString -VariantIdx $vi

    $curScore = if ($script:Stats.ContainsKey($script:current.Name)) { [math]::Round($script:Stats[$script:current.Name].Score, 1) } else { 100 }
    $nextScore = if ($script:Stats.ContainsKey($next.Name)) { [math]::Round($script:Stats[$next.Name].Score, 1) } else { 100 }
    $varTxt = (Get-VariantLogText -VariantOverride $script:variantOverride -VariantIdx $script:activeVariantIdx) -replace '^ \| disorder: ', ' disorder='

    $reason = if ($browserReportsFail) { 'браузер: поток не грузится' }
              elseif ($script:failStreak -ge $Cfg.failSwitchCount) { 'связь падает ({0} подряд)' -f $script:failStreak }
              elseif ($script:tgStreak -ge $Cfg.failSwitchCount) { 'Telegram-домен недоступен ({0} подряд)' -f $script:tgStreak }
              else { 'задержка высокая ({0} подряд, avg={1}мс)' -f $script:slowStreak, $avg }
    Write-Log ('ПЕРЕКЛЮЧЕНИЕ: {0} (ранг: {1}) -> {2} (ранг: {3}){4} [{5}]' -f $script:current.Name, $curScore, $next.Name, $nextScore, $varTxt, $reason) 'Magenta'

    Stop-Winws
    if (Start-Strategy -Strategy $next) {
        $script:current = $next
        $script:strategyStartedAt = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        Write-Log ('Теперь активна: {0}' -f $script:current.Name) 'Green'
    } else {
        Write-Log ('Не удалось запустить {0}, пробую следующую' -f $next.Name) 'Red'
    }
    $script:failStreak = 0; $script:slowStreak = 0; $script:tgStreak = 0; $script:grace = $Cfg.graceCycles
    $script:hist.Clear()
    Set-TrayText ('[switch] ' + $script:current.Name)
}

# ---------- приёмник браузера ----------
function Start-BrowserListener {
    if (-not $Cfg.browserListen) { return }
    $prefix = 'http://127.0.0.1:{0}/' -f $Cfg.browserPort
    $script:bstate = [hashtable]::Synchronized(@{ lastTs = 0; status = 'IDLE'; oks = 0; fails = 0; topErr = ''; videoId = ''; listenerError = ''; lastLogTs = 0 })
    $listenerScript = {
        param($state, $prefix, $logFile)
        $l = New-Object System.Net.HttpListener
        $l.Prefixes.Add($prefix)
        try { $l.Start() } catch { $state.listenerError = $_.Exception.Message; return }
        while ($l.IsListening) {
            try {
                $ctx = $l.GetContext()
                $req = $ctx.Request; $resp = $ctx.Response
                $resp.Headers['Access-Control-Allow-Origin'] = '*'
                if ($req.HttpMethod -eq 'POST') {
                    $sr = New-Object IO.StreamReader($req.InputStream, $req.ContentEncoding)
                    $body = $sr.ReadToEnd(); $sr.Close()
                    try {
                        $j = $body | ConvertFrom-Json
                        $prev = $state.status
                        $state.lastTs = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
                        $state.status = $j.status
                        $state.oks = $j.oks; $state.fails = $j.fails
                        $state.topErr = $j.topErr; $state.videoId = $j.videoId
                        $now = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
                        $isFail = ($state.status -eq 'FAIL')
                        $recovered = ($prev -eq 'FAIL' -and $state.status -ne 'FAIL')
                        if (($isFail -or $recovered) -and ($now - $state.lastLogTs) -gt 15000) {
                            $state.lastLogTs = $now
                            try { Add-Content -LiteralPath $logFile -Value ('{0}  БРАУЗЕР: status={1} fails={2} soft={3} topErr={4} video={5}' -f (Get-Date -Format 'HH:mm:ss'), $state.status, $state.fails, $state.soft, $state.topErr, $state.videoId) -Encoding UTF8 } catch {}
                        }
                    } catch {}
                }
                $buf = [Text.Encoding]::UTF8.GetBytes('ok')
                $resp.ContentLength64 = $buf.Length
                $resp.OutputStream.Write($buf, 0, $buf.Length); $resp.Close()
            } catch {}
        }
    }
    $ps = [powershell]::Create().AddScript($listenerScript).AddArgument($script:bstate).AddArgument($prefix).AddArgument($LogFile)
    $ps.RunspacePool = $Pool
    [void]$ps.BeginInvoke()
    Write-Log ('Приёмник браузера: http://127.0.0.1:{0}/ (расширение шлёт сюда)' -f $Cfg.browserPort) 'DarkGray'
}

Start-BrowserListener

# ---------- тюнинг браузера (политики Chrome/Edge) ----------
# Chrome и Edge читают политики из реестра: QuicAllowed=0 (выключить QUIC),
# DnsOverHttpsMode/Templates (включить DoH). Требует прав администратора.
$script:BrowserPolicyDefs = @(
    @{ Name = 'QuicAllowed';           Value = 0;                           Type = 'DWord';  Label = 'QUIC выключен' },
    @{ Name = 'DnsOverHttpsMode';      Value = 'secure';                    Type = 'String'; Label = 'DoH включён (secure)' },
    @{ Name = 'DnsOverHttpsTemplates'; Value = 'https://1.1.1.1/dns-query'; Type = 'String'; Label = 'DoH сервер: 1.1.1.1' }
)
$script:BrowserPaths = @(
    @{ Name = 'Chrome'; Path = 'HKLM:\SOFTWARE\Policies\Google\Chrome' },
    @{ Name = 'Edge';   Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' }
)

# Проверяет текущее состояние, НИЧЕГО не меняет. Возвращает отчёт по каждому браузеру.
function Test-BrowserPolicies {
    $report = @()
    foreach ($b in $script:BrowserPaths) {
        $missing = @()
        $installed = $false
        foreach ($exePattern in @(
            'C:\Program Files\Google\Chrome\Application\chrome.exe','C:\Program Files (x86)\Google\Chrome\Application\chrome.exe',
            'C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe','C:\Program Files\Microsoft\Edge\Application\msedge.exe'
        )) { if ((Test-Path -LiteralPath $exePattern) -and $exePattern -match $b.Name) { $installed = $true } }
        if ($b.Name -eq 'Chrome' -and -not $installed) { $installed = (Test-Path -LiteralPath 'C:\Program Files\Google\Chrome\Application\chrome.exe') -or (Test-Path -LiteralPath 'C:\Program Files (x86)\Google\Chrome\Application\chrome.exe') }
        if ($b.Name -eq 'Edge' -and -not $installed)   { $installed = (Test-Path -LiteralPath 'C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe') -or (Test-Path -LiteralPath 'C:\Program Files\Microsoft\Edge\Application\msedge.exe') }
        foreach ($v in $script:BrowserPolicyDefs) {
            $cur = $null
            try { $cur = (Get-ItemProperty -LiteralPath $b.Path -Name $v.Name -ErrorAction Stop).($v.Name) } catch {}
            if ("$cur" -ne "$($v.Value)") { $missing += $v.Label }
        }
        $report += [pscustomobject]@{ Name = $b.Name; Installed = $installed; Missing = $missing; Optimized = ($missing.Count -eq 0) }
    }
    return $report
}

function Set-BrowserPolicies {
    param([switch]$Undo)
    foreach ($b in $script:BrowserPaths) {
        try {
            if (-not (Test-Path -LiteralPath $b.Path)) { New-Item -Path $b.Path -Force | Out-Null }
            foreach ($v in $script:BrowserPolicyDefs) {
                if ($Undo) {
                    Remove-ItemProperty -LiteralPath $b.Path -Name $v.Name -ErrorAction SilentlyContinue
                } else {
                    $kind = if ($v.Type -eq 'DWord') { [Microsoft.Win32.RegistryValueKind]::DWord } else { [Microsoft.Win32.RegistryValueKind]::String }
                    New-ItemProperty -LiteralPath $b.Path -Name $v.Name -Value $v.Value -PropertyType $kind -Force | Out-Null
                }
            }
            if ($Undo) { Write-Log ('Браузер {0}: настройки откатаны' -f $b.Name) 'Yellow' }
            else       { Write-Log ('Браузер {0}: QUIC выключен, DoH включён (перезапусти браузер)' -f $b.Name) 'Green' }
        } catch { Write-Log ('Браузер {0}: ошибка {1}' -f $b.Name, $_.Exception.Message) 'Red' }
    }
}

# ---------- иконка трея ----------
# Генерируем свою иконку с подписью "DPI" программно, без внешних файлов.
function New-TrayIcon {
    try {
        Add-Type -AssemblyName System.Drawing
        $bmp = New-Object System.Drawing.Bitmap 32, 32
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $g.Clear([System.Drawing.Color]::Transparent)
        $brushBg = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(255, 30, 110, 200))
        $g.FillEllipse($brushBg, 0, 0, 31, 31)
        $font = New-Object System.Drawing.Font 'Segoe UI', 10, ([System.Drawing.FontStyle]::Bold)
        $brushText = [System.Drawing.Brushes]::White
        $sf = New-Object System.Drawing.StringFormat
        $sf.Alignment = [System.Drawing.StringAlignment]::Center
        $sf.LineAlignment = [System.Drawing.StringAlignment]::Center
        $g.DrawString('DPI', $font, $brushText, (New-Object System.Drawing.RectangleF 0, 0, 32, 32), $sf)
        $g.Dispose()
        $hIcon = $bmp.GetHicon()
        return [System.Drawing.Icon]::FromHandle($hIcon)
    } catch {
        return [System.Drawing.SystemIcons]::Application
    }
}

# ---------- живая консоль (отдельное окно, не влияет на работу AutoSwitch) ----------
function Start-LiveConsole {
    $cmd = '$Host.UI.RawUI.WindowTitle = "AutoSwitch - живая консоль (можно закрыть, AutoSwitch продолжит работать)"; ' +
           'Write-Host "Это ЖИВОЙ лог. Закрытие этого окна НЕ остановит AutoSwitch (он работает скрыто в трее)." -ForegroundColor Yellow; ' +
           'Write-Host "---------------------------------------------------------------" -ForegroundColor DarkGray; ' +
           ('Get-Content -LiteralPath "{0}" -Wait -Tail 40' -f $LogFile)
    Start-Process powershell.exe -ArgumentList @('-NoProfile', '-NoExit', '-Command', $cmd)
}

# ---------- запуск ----------
if (-not $Console) {
    Write-Log 'Режим: ТРЕЙ (скрыто, иконка в области уведомлений)' 'Cyan'
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    $script:ni = New-Object System.Windows.Forms.NotifyIcon
    $script:ni.Icon = New-TrayIcon
    $script:ni.Visible = $true
    $script:ni.Text = ('DPI Switcher | ' + $script:current.Name)
    try {
        $script:ni.ShowBalloonTip(3000, 'DPI Switcher', ('Активна: ' + $script:current.Name), [System.Windows.Forms.ToolTipIcon]::Info)
    } catch {}
    Write-Log 'Иконка трея показана (DPI Switcher). Если не видно — нажми ^ у часов.' 'Green'

    $menu = New-Object System.Windows.Forms.ContextMenuStrip
    $menu.ShowItemToolTips = $true

    $miCurrent = $menu.Items.Add(('Текущая: ' + $script:current.Name))
    $miCurrent.Enabled = $false

    $null = $menu.Items.Add('-') # разделитель

    $miLog = $menu.Items.Add('Открыть лог-файл (история)')
    $miLog.ToolTipText = 'Открывает сохранённый на диске AutoSwitch.log в блокноте'
    $miLogOpen = { Start-Process notepad.exe $LogFile }
    $miLog.add_MouseDown({ param($sender, $e) if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Left) { & $miLogOpen } })
    $miLog.add_Click($miLogOpen)

    $miConsole = $menu.Items.Add('Открыть живую консоль')
    $miConsole.ToolTipText = 'Отдельное окно с логом в реальном времени. Можно закрыть — AutoSwitch продолжит работать в трее'
    $miConsoleOpen = { Start-LiveConsole }
    $miConsole.add_MouseDown({ param($sender, $e) if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Left) { & $miConsoleOpen } })
    $miConsole.add_Click($miConsoleOpen)

    $null = $menu.Items.Add('-')

    $miNext = $menu.Items.Add('Сменить стратегию вручную')
    $miNext.add_Click({
        $next = Get-NextBestStrategy -CurrentStrategy $script:current -AllStrategies $strategies
        $vi = Get-BestVariantIndex -StrategyName $next.Name
        $script:activeVariantIdx = $vi
        $script:variantOverride = Get-VariantOverrideString -VariantIdx $vi
        Write-Log ('Ручное переключение -> {0}' -f $next.Name) 'Magenta'
        Stop-Winws
        if (Start-Strategy -Strategy $next) {
            $script:current = $next
            $script:strategyStartedAt = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        }
        $miCurrent.Text = ('Текущая: ' + $script:current.Name)
        Set-TrayText ('[manual] ' + $script:current.Name)
    })

    $miResetStats = $menu.Items.Add('Сбросить рейтинг (новая сеть/комп)')
    $miResetStats.ToolTipText = 'Удаляет накопленную статистику стратегий, чтобы начать обучение заново на новом интернете'
    $miResetStats.add_Click({
        $res1 = [System.Windows.Forms.MessageBox]::Show(
            "Это удалит весь накопленный рейтинг стратегий (кто из них у тебя стабильнее работает).`r`nИспользуй только при переезде на другой комп/сеть/провайдера.`r`n`r`nПродолжить?",
            'DPI Switcher — сброс рейтинга', [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Warning, [System.Windows.Forms.MessageBoxDefaultButton]::Button2)
        if ($res1 -ne [System.Windows.Forms.DialogResult]::Yes) { return }
        $res2 = [System.Windows.Forms.MessageBox]::Show(
            'Точно? Это действие нельзя отменить одним кликом (хотя старая копия сохранится рядом на всякий случай).',
            'DPI Switcher — подтверждение', [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Warning, [System.Windows.Forms.MessageBoxDefaultButton]::Button2)
        if ($res2 -ne [System.Windows.Forms.DialogResult]::Yes) { return }
        Reset-Stats
        [void][System.Windows.Forms.MessageBox]::Show('Готово. Рейтинг обнулён, старая копия сохранена рядом с AutoSwitch (AutoSwitch.stats.backup-*.json).', 'DPI Switcher')
    })

    $miBrowser = $menu.Items.Add('Проверить/оптимизировать браузер')
    $miBrowser.add_Click({
        $report = Test-BrowserPolicies
        $lines = @()
        $anyNotOptimized = $false
        foreach ($r in $report) {
            if (-not $r.Installed) { continue }
            if ($r.Optimized) {
                $lines += ('{0}: уже оптимизирован (QUIC off, DoH on)' -f $r.Name)
            } else {
                $anyNotOptimized = $true
                $lines += ('{0}: НЕ оптимизирован — не хватает: {1}' -f $r.Name, ($r.Missing -join ', '))
            }
        }
        if ($lines.Count -eq 0) { $lines += 'Chrome и Edge не найдены в стандартных папках.' }
        $text = $lines -join "`r`n"

        if ($anyNotOptimized) {
            $res = [System.Windows.Forms.MessageBox]::Show(
                ($text + "`r`n`r`nПрименить рекомендуемые настройки (выключить QUIC, включить DoH)?"),
                'DPI Switcher — проверка браузера',
                [System.Windows.Forms.MessageBoxButtons]::YesNo,
                [System.Windows.Forms.MessageBoxIcon]::Question)
            if ($res -eq [System.Windows.Forms.DialogResult]::Yes) {
                Set-BrowserPolicies
                [void][System.Windows.Forms.MessageBox]::Show('Готово. Перезапусти браузер, чтобы изменения применились.', 'DPI Switcher')
            }
        } else {
            [void][System.Windows.Forms.MessageBox]::Show($text, 'DPI Switcher — проверка браузера', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Information)
        }
    })

    $miBrowserUndo = $menu.Items.Add('Откатить настройки браузера')
    $miBrowserUndo.add_Click({
        $res = [System.Windows.Forms.MessageBox]::Show('Убрать настройки QUIC/DoH, применённые AutoSwitch?', 'DPI Switcher', [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Question)
        if ($res -eq [System.Windows.Forms.DialogResult]::Yes) {
            Set-BrowserPolicies -Undo
            [void][System.Windows.Forms.MessageBox]::Show('Настройки браузера откатаны. Перезапусти браузер.', 'DPI Switcher')
        }
    })

    $miExt = $menu.Items.Add('Открыть страницы расширений')
    $miExt.add_Click({
        $chrome = @('C:\Program Files\Google\Chrome\Application\chrome.exe','C:\Program Files (x86)\Google\Chrome\Application\chrome.exe') | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
        if ($chrome) { try { Start-Process $chrome 'chrome://extensions/' } catch {} }
        $edge = @('C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe','C:\Program Files\Microsoft\Edge\Application\msedge.exe') | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
        if ($edge) { try { Start-Process $edge 'edge://extensions/' } catch {} }
    })

    $null = $menu.Items.Add('-')

    $miExit = $menu.Items.Add('Выйти')
    $miExit.add_MouseDown({
        param($sender, $e)
        if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Left) {
            $script:stop = $true
            Stop-Winws
            [System.Windows.Forms.Application]::Exit()
        }
    })
    $miExit.add_Click({
        $script:stop = $true
        Stop-Winws
        [System.Windows.Forms.Application]::Exit()
    })

    $script:ni.ContextMenuStrip = $menu

    # Двойной клик по иконке трея открывает живую консоль (как раньше показывало окно cmd)
    $script:ni.add_DoubleClick({
        Start-LiveConsole
    })

    $script:timer = New-Object System.Windows.Forms.Timer
    $script:timer.Interval = [int]($Cfg.probeIntervalSec * 1000)
    $script:timer.add_Tick({
        if (-not $script:stop) {
            Do-Cycle
            $miCurrent.Text = ('Текущая: ' + $script:current.Name)
        }
    })
    $script:timer.Start()

    # прячем консоль, если вдруг открылась
    try {
        $sig = '[DllImport("kernel32.dll")] public static extern System.IntPtr GetConsoleWindow(); [DllImport("kernel32.dll")] public static extern bool ShowWindow(System.IntPtr hWnd, int nCmdShow);'
        $k = Add-Type -MemberDefinition $sig -Name K32 -Namespace A -PassThru
        $hwnd = $k::GetConsoleWindow()
        if ($hwnd -ne [IntPtr]::Zero) { [void]$k::ShowWindow($hwnd, 0) }
    } catch {}

    [System.Windows.Forms.Application]::Run()
    $script:timer.Stop()
    $script:ni.Visible = $false
    $script:ni.Dispose()
    exit
}
else {
    Write-Log 'Режим: КОНСОЛЬ (видимое окно, без иконки в трее)' 'Cyan'
    while (-not $script:stop) {
        Do-Cycle
        if ($script:stop) { break }
        Start-Sleep -Seconds $Cfg.probeIntervalSec
    }
}