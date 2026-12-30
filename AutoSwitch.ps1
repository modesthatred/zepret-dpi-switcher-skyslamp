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
    * опционально (Benchmark) один раз прогоняет все стратегии и выбирает лучшую;
    * работает скрыто в трее, умеет автозапуск с Windows (галочка в меню трея).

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

$AutoSwitchVersion = '2.6.1'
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

# Ошибка запуска: в консоли — текст и пауза, в трей-режиме (exe, скрыто) — окно MessageBox,
# иначе пользователь видел бы просто "ничего не запустилось".
function Show-StartupError {
    param([string]$Message)
    try { Write-Log ('ОШИБКА ЗАПУСКА: ' + ($Message -replace "`r?`n", ' | ')) 'Red' } catch {}
    if ($Console) {
        Write-Host $Message -ForegroundColor Red
        Read-Host 'Enter для выхода'
        return
    }
    try {
        Add-Type -AssemblyName System.Windows.Forms
        [void][System.Windows.Forms.MessageBox]::Show($Message, 'AutoSwitch — ошибка запуска',
            [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error)
    } catch {
        try {
            Add-Type -AssemblyName PresentationFramework
            [void][System.Windows.MessageBox]::Show($Message, 'AutoSwitch — ошибка запуска', 'OK', 'Error')
        } catch {}
    }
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
    firstRunCheck    = $true  # при первом запуске (нет рейтинга) автоматически проверить стратегии и выбрать рабочую
    preferredStrategies = @('general (ALT14).bat','general (ALT11).bat','general (ALT4).bat','general (ALT12).bat','general (ALT).bat')  # проверенные стратегии: проверяются первыми при первичной проверке и при равном рейтинге
    probeTimeoutMs   = 2000   # таймаут одного запроса
    autoSwitch       = $true  # главный выключатель авто-переключения
    injectDomains    = $true  # подсаживать extraDomains в zapret (list-general-user.txt) при старте
    telegramProbe    = $true  # проверять Telegram-канал (kws1/kws2 из настроек TgWsProxy, только инфо)
    telegramSwitch   = $false # переключать стратегию из-за Telegram (по умолч. ВЫКЛ — чтобы не ломать YouTube)
    telegramAuto     = $true  # авто-брать CF-домены из TgWsProxy (config.json), добавлять в zapret и проверять их
    tgwsConfigPath   = ''     # путь к config.json TgWsProxy (пусто = %APPDATA%\TgWsProxy\config.json)
    tgwsSyncSec      = 30     # как часто перечитывать конфиг TgWsProxy (сек) — переживает обновления/смену домена
    browserListen    = $true  # слушать реальные ошибки из расширения браузера (127.0.0.1)
    browserPort      = 8787   # порт приёмника расширения
    disorderVariants = @('1,midsld-1','1,sld+2,midsld+2,endhost-3','1,midsld','1,midsld+1,sld')  # вариации позиции multidisorder (пусто = не подменять). "Без disorder" (оригинал стратегии) добавляется автоматически как ещё один вариант в рейтинге.
    extraDomains     = @()    # доп. домены для zapret (TgWsProxy подхватывается автоматически при telegramAuto:true)
    stickyMinutes        = 10    # стратегия, проработавшая столько минут, не меняется из-за медленных проб/задержки
    cooldownMinutes      = 5     # не возвращаться к стратегии, упавшей менее N минут назад (0 = выключить)
    browserFailConfirm   = 2     # сколько ошибок потока подряд от расширения нужно для быстрого свитча (антидребезг)
    browserFailWindowSec = 5     # окно (сек), в которое должны уложиться ошибки для подтверждения FAIL
    browserStallConfirmSec = 8   # если одна ошибка потока и OK не приходит столько секунд — считаем поток зависшим (0 = выкл)
    browserStabilizeSec  = 15    # после свитча игнорировать ошибки браузера: старые соединения рвутся при рестарте winws
    browserOkFreshSec    = 6     # сколько секунд OK от браузера считается свежим (пока идут сегменты — не свитчим по задержке)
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

# Сохранить одно значение в AutoSwitch.config.json (для галочек в трее).
# Остальные ключи и массивы не теряем: читаем текущий JSON, меняем только нужное поле.
function Save-ConfigKey {
    param([string]$Key, $Value)
    try {
        $j = $null
        if (Test-Path -LiteralPath $CfgFile) {
            $j = Get-Content -LiteralPath $CfgFile -Raw -Encoding UTF8 | ConvertFrom-Json
        }
        if (-not $j) { $j = New-Object psobject }
        if ($j.PSObject.Properties.Name -contains $Key) { $j.$Key = $Value }
        else { $j | Add-Member -NotePropertyName $Key -NotePropertyValue $Value -Force }
        $j | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $CfgFile -Encoding UTF8
    } catch {
        Write-Log ('Не удалось сохранить {0} в конфиг: {1}' -f $Key, $_.Exception.Message) 'DarkYellow'
    }
}

# ---------- автозапуск с Windows (Планировщик задач + запасной ярлык) ----------
$script:AutostartTaskName = 'AutoSwitch'
function Get-AutostartShortcutPath {
    return (Join-Path ([Environment]::GetFolderPath('Startup')) 'AutoSwitch.lnk')
}

function Test-AutoSwitchAutostart {
    try {
        $task = Get-ScheduledTask -TaskName $script:AutostartTaskName -ErrorAction SilentlyContinue
        if ($task -and $task.State -ne 'Disabled') { return $true }
    } catch {}
    return (Test-Path -LiteralPath (Get-AutostartShortcutPath))
}

# Возвращает 'task' (Планировщик), 'shortcut' (ярлык в автозагрузке) или $null (ошибка).
function Register-AutoSwitchAutostart {
    $exePath = Join-Path $DpiRoot 'AutoSwitch.exe'
    $useExe  = Test-Path -LiteralPath $exePath
    # Если рядом лежит AutoSwitch.exe (нативный лаунчер) — автозапуск ставим через него:
    # его манифест сам просит права администратора один раз, без лишних окон/вложенных powershell.
    # Если exe нет — используем старый способ (powershell.exe -File ...).
    $taskExe  = if ($useExe) { $exePath } else { 'powershell.exe' }
    $taskArgs = if ($useExe) { '' } else { '-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "' + $PSCommandPath + '"' }
    try {
        $action    = if ($taskArgs) { New-ScheduledTaskAction -Execute $taskExe -Argument $taskArgs -WorkingDirectory $DpiRoot }
                     else            { New-ScheduledTaskAction -Execute $taskExe -WorkingDirectory $DpiRoot }
        $trigger   = New-ScheduledTaskTrigger -AtLogOn
        $principal = New-ScheduledTaskPrincipal -UserId ([Security.Principal.WindowsIdentity]::GetCurrent().Name) -LogonType Interactive -RunLevel Highest
        $settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew
        Register-ScheduledTask -TaskName $script:AutostartTaskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force -ErrorAction Stop | Out-Null
        # Убираем старый ярлык, чтобы не было двух автозапусков.
        $oldLnk = Get-AutostartShortcutPath
        if (Test-Path -LiteralPath $oldLnk) { Remove-Item -LiteralPath $oldLnk -Force -ErrorAction SilentlyContinue }
        return 'task'
    } catch {
        try {
            $lnk = Get-AutostartShortcutPath
            $ws  = New-Object -ComObject WScript.Shell
            $sc  = $ws.CreateShortcut($lnk)
            $sc.TargetPath = $taskExe
            $sc.Arguments  = $taskArgs
            $sc.WorkingDirectory = $DpiRoot
            $sc.WindowStyle = 7
            $sc.Description = 'AutoSwitch (zapret)'
            $sc.Save()
            return 'shortcut'
        } catch { return $null }
    }
}

# Возвращает $true, если что-то удалили (задачу или ярлык).
function Unregister-AutoSwitchAutostart {
    $removed = $false
    try {
        if (Get-ScheduledTask -TaskName $script:AutostartTaskName -ErrorAction SilentlyContinue) {
            Unregister-ScheduledTask -TaskName $script:AutostartTaskName -Confirm:$false -ErrorAction Stop
            $removed = $true
        }
    } catch {}
    try {
        $lnk = Get-AutostartShortcutPath
        if (Test-Path -LiteralPath $lnk) {
            Remove-Item -LiteralPath $lnk -Force -ErrorAction Stop
            $removed = $true
        }
    } catch {}
    return $removed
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
    Show-StartupError ("Не найдена папка zapret (zapretDir='{0}').`n`nПоложите папку zapret-discord-youtube-* рядом с AutoSwitch.exe (в папку установки) или переустановите AutoSwitch установщиком — он скачает zapret сам.`n`nПапка AutoSwitch: {1}" -f $Cfg.zapretDir, $DpiRoot)
    exit 1
}
$Bin   = Join-Path $Root 'bin'
$LISTS = Join-Path $Root 'lists'
$LUA   = Join-Path $Root 'lua'
# 2.x использует winws2.exe, 1.x — winws.exe
$WinwsExeName  = if (Test-Path -LiteralPath (Join-Path $Bin 'winws2.exe')) { 'winws2.exe' } else { 'winws.exe' }
$Winws         = Join-Path $Bin $WinwsExeName
$script:WinwsProc = [IO.Path]::GetFileNameWithoutExtension($WinwsExeName)  # 'winws2' или 'winws'

# Свежий архив zapret не содержит пользовательских файлов — их обычно создаёт general.bat
# через service.bat (load_user_lists / load_youtube_ws). Без них winws2 не стартует:
# в аргументах есть --hostlist-exclude=list-exclude-user.txt и т.п. Создаём сами.
function Initialize-ZapretUserFiles {
    $defaults = [ordered]@{
        'ipset-exclude-user.txt' = '203.0.113.113/32'
        'list-exclude-user.txt'  = 'domain.example.abc'
        'list-general-user.txt'  = @('# Never leave this file empty', 'domain.example.abc')
    }
    try {
        if (-not (Test-Path -LiteralPath $LISTS)) { New-Item -ItemType Directory -Path $LISTS -Force | Out-Null }
        foreach ($name in $defaults.Keys) {
            $p = Join-Path $LISTS $name
            if (-not (Test-Path -LiteralPath $p)) {
                Set-Content -LiteralPath $p -Value $defaults[$name] -Encoding ASCII
                Write-Log ('Создан стандартный файл zapret: lists\{0}' -f $name) 'DarkGray'
            }
        }
        $utilsDir = Join-Path $Root 'utils'
        if (-not (Test-Path -LiteralPath $utilsDir)) { New-Item -ItemType Directory -Path $utilsDir -Force | Out-Null }
        $wsFile = Join-Path $utilsDir 'youtube_ws.enabled'
        if (-not (Test-Path -LiteralPath $wsFile)) {
            Set-Content -LiteralPath $wsFile -Value 'mode=ws-disorder' -Encoding ASCII
            Write-Log 'Создан стандартный файл zapret: utils\youtube_ws.enabled (mode=ws-disorder)' 'DarkGray'
        }
    } catch {
        Write-Log ('Не удалось подготовить пользовательские файлы zapret: ' + $_.Exception.Message) 'DarkYellow'
    }
}

# ---------- проверка окружения ----------
if (-not (Test-Path -LiteralPath $Winws)) {
    Show-StartupError ("Не найден {0}.`n`nПапка zapret повреждена или распакована не полностью. Переустановите AutoSwitch установщиком или распакуйте zapret-discord-youtube-* рядом с AutoSwitch.exe." -f $Winws)
    exit 1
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

# ---------- автозапуск (CLI) ----------
if ($InstallAutostart -or $UninstallAutostart) {
    if ($UninstallAutostart) {
        if (Unregister-AutoSwitchAutostart) {
            Write-Host 'Автозапуск удалён (Планировщик/ярлык в автозагрузке).' -ForegroundColor Green
        } else {
            Write-Host 'Автозапуск не был установлен.' -ForegroundColor Yellow
        }
        exit
    }
    $mode = Register-AutoSwitchAutostart
    if ($mode -eq 'task') {
        Write-Host 'Автозапуск установлен (Планировщик: при входе в Windows, скрыто, без UAC).' -ForegroundColor Green
    } elseif ($mode -eq 'shortcut') {
        Write-Host 'Автозапуск установлен (ярлык в автозагрузке).' -ForegroundColor Green
    } else {
        Write-Host 'Не удалось установить автозапуск.' -ForegroundColor Red
        exit 1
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

# Пользовательские файлы zapret должны существовать до первого запуска winws.
Initialize-ZapretUserFiles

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
$script:Cooldown = @{}   # strategyName -> unix-время, до которого не возвращаемся после сбоя (только в памяти)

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
        # Чем дольше стратегия реально проработала до сбоя, тем меньше штраф:
        # час+ почти не наказываем, а случайный сбой на 5-й секунде — сильно.
        $penalty = if ($DurationSec -ge 3600) { 3.0 } elseif ($DurationSec -ge 1800) { 5.0 } elseif ($DurationSec -ge 600) { 8.0 } elseif ($DurationSec -ge 120) { 15.0 } elseif ($DurationSec -ge 30) { 25.0 } else { 35.0 }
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
    $best = $noOverrideIdx; $bestScore = -1.0; $bestSucc = -1.0; $bestFails = [int]::MaxValue
    for ($i = 0; $i -le $noOverrideIdx; $i++) {
        $key = ('{0}|v{1}' -f $StrategyName, $i)
        if ($script:Stats.ContainsKey($key)) {
            $st = $script:Stats[$key]
            $sc = [double]$st.Score; $succ = [double]$st.SuccessSeconds; $fl = [int]$st.Fails
        } else {
            $sc = 100.0; $succ = 0.0; $fl = 0
        }
        if (($sc -gt $bestScore) -or
            (($sc -eq $bestScore) -and (($succ -gt $bestSucc) -or
            (($succ -eq $bestSucc) -and ($fl -lt $bestFails))))) {
            $bestScore = $sc; $bestSucc = $succ; $bestFails = $fl; $best = $i
        }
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

# Применить лучшую вариацию disorder для стратегии (обновляет activeVariantIdx/variantOverride).
function Set-ActiveVariant {
    param([string]$StrategyName)
    $vi = Get-BestVariantIndex -StrategyName $StrategyName
    $script:activeVariantIdx = $vi
    $script:variantOverride = Get-VariantOverrideString -VariantIdx $vi
}

# Запретить возврат к стратегии на cooldownMinutes после сбоя (анти-пинг-понг).
function Set-StrategyCooldown {
    param([string]$StrategyName)
    $mins = [double]$Cfg.cooldownMinutes
    if ($mins -gt 0 -and $StrategyName) {
        $script:Cooldown[$StrategyName] = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() + [long]($mins * 60)
    }
}

# Сбросить счётчики/гистерезис после запуска новой стратегии (авто, ручной свитч, смерть winws).
function Reset-AfterSwitch {
    param([pscustomobject]$Strategy, [string]$Why = 'switch')
    $nowSec = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $nowMs  = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    $script:current = $Strategy
    $script:strategyStartedAt = $nowSec
    $script:lastRewardSec = $nowSec
    $script:failStreak = 0; $script:slowStreak = 0; $script:tgStreak = 0
    $script:grace = $Cfg.graceCycles
    $script:hist.Clear()
    $script:lastSlowIgnoreLog = 0
    # После рестарта winws старые соединения браузера ещё могут падать — не считаем их сигналом к свитчу.
    $script:browserSuppressUntil = $nowMs + [long]([double]$Cfg.browserStabilizeSec * 1000)
    if ($script:bstate) {
        $script:bstate.failChain = 0
        $script:bstate.failChainStart = 0
        $script:bstate.failTimes = @()
        $script:bstate.lastFailTs = 0
        $script:bstate.suppressUntil = $script:browserSuppressUntil
        if ($script:bstate.status -eq 'FAIL') { $script:bstate.status = 'IDLE' }
    }
    $nameList = @($strategies | ForEach-Object { $_.Name })
    $script:idxCur = [array]::IndexOf($nameList, $Strategy.Name)
    Set-TrayText ('[' + $Why + '] ' + $Strategy.Name)
}

function Get-StrategyRankInfo {
    param([string]$StrategyName)
    if ($script:Stats.ContainsKey($StrategyName)) {
        $s = $script:Stats[$StrategyName]
        return [pscustomobject]@{
            Score      = [double]$s.Score
            SuccessSec = [double]$s.SuccessSeconds
            Fails      = [int]$s.Fails
            LastUsed   = [string]$s.LastUsed
        }
    }
    return [pscustomobject]@{ Score = 100.0; SuccessSec = 0.0; Fails = 0; LastUsed = '' }
}

function Get-NextBestStrategy {
    param([pscustomobject]$CurrentStrategy, [array]$AllStrategies)
    if (-not $AllStrategies -or $AllStrategies.Count -eq 0) { return $CurrentStrategy }
    if ($AllStrategies.Count -eq 1) { return $AllStrategies[0] }
    $nowSec = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $cooldownOn = ([double]$Cfg.cooldownMinutes -gt 0)

    if (-not $Cfg.autoRanking) {
        $names = @($AllStrategies | ForEach-Object { $_.Name })
        $idx = [array]::IndexOf($names, $CurrentStrategy.Name)
        $ordered = @()
        for ($off = 1; $off -lt $AllStrategies.Count; $off++) {
            $ordered += $AllStrategies[($idx + $off) % $AllStrategies.Count]
        }
        $free = @($ordered | Where-Object { -not $cooldownOn -or -not $script:Cooldown.ContainsKey($_.Name) -or [long]$script:Cooldown[$_.Name] -le $nowSec })
        if ($free.Count -gt 0) { return $free[0] }
        return $ordered[0]
    }

    $cands = @($AllStrategies | Where-Object { $_.Name -ne $CurrentStrategy.Name } | ForEach-Object {
        $ri = Get-StrategyRankInfo -StrategyName $_.Name
        $coolTill = if ($cooldownOn -and $script:Cooldown.ContainsKey($_.Name)) { [long]$script:Cooldown[$_.Name] } else { [long]0 }
        [pscustomobject]@{
            Strategy    = $_
            Score       = $ri.Score
            SuccessSec  = $ri.SuccessSec
            LastUsed    = $ri.LastUsed
            CoolingTill = $coolTill
            IsCooling   = ($coolTill -gt $nowSec)
        }
    })
    if (-not $cands -or $cands.Count -eq 0) { return $CurrentStrategy }

    $free = @($cands | Where-Object { -not $_.IsCooling })
    if ($free.Count -gt 0) {
        # При равном Score выбираем более проверенную (больше SuccessSeconds), затем давно не использованную.
        $sortedFree = $free | Sort-Object `
            @{Expression = { $_.Score }; Descending = $true }, `
            @{Expression = { $_.SuccessSec }; Descending = $true }, `
            @{Expression = { $_.LastUsed }; Descending = $false }, `
            @{Expression = { $_.Strategy.Name }; Descending = $false }
        return ($sortedFree | Select-Object -First 1).Strategy
    }

    # Все кандидаты на кулдауне — берём того, у кого он закончится раньше (дольше всех не пробовали после сбоя).
    $sortedCool = $cands | Sort-Object `
        @{Expression = { $_.CoolingTill }; Descending = $false }, `
        @{Expression = { $_.Score }; Descending = $true }, `
        @{Expression = { $_.Strategy.Name }; Descending = $false }
    return ($sortedCool | Select-Object -First 1).Strategy
}

# ---------- Telegram / TgWsProxy ----------
# TgWsProxy (Flowseal/tg-ws-proxy) берёт CF-домены из %APPDATA%\TgWsProxy\config.json
# и ходит на kws{dc}.<домен> (apex-домен может вообще не иметь A-записи).
# AutoSwitch сам читает этот конфиг, добавляет домены в zapret (--hostlist понимает
# поддомены) и проверяет реальные kws-хосты. Переживает обновления и TgWsProxy, и zapret.
$script:Tgws = $null
$script:TgwsSignature = '<init>'
$script:TgwsZapretDomains = @()
$script:TgwsProbeUrls = @()
$script:lastTgwsSync = [long]0

function Get-TgwsConfigPath {
    $p = [string]$Cfg.tgwsConfigPath
    if (-not $p -or -not $p.Trim()) { $p = Join-Path $env:APPDATA 'TgWsProxy\config.json' }
    return $p
}

function Read-TgwsInfo {
    if (-not $Cfg.telegramAuto) { return $null }
    $p = Get-TgwsConfigPath
    if (-not (Test-Path -LiteralPath $p)) { return $null }
    try {
        $j = Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json
        $userDomains = @()
        if ($j.cfproxy_user_domain_enabled -ne $false) {
            foreach ($d in @($j.cfproxy_user_domain)) {
                $dd = ("$d").Trim().TrimEnd('.')
                if ($dd) { $userDomains += $dd }
            }
        }
        $workerDomains = @()
        if ($j.cfproxy_worker_enabled -eq $true) {
            foreach ($d in @($j.cfproxy_worker_domain)) {
                $dd = ("$d").Trim().TrimEnd('.')
                if ($dd) { $workerDomains += $dd }
            }
        }
        $userDomains = @($userDomains | Select-Object -Unique)
        $workerDomains = @($workerDomains | Select-Object -Unique)
        $zapretDomains = @(@($userDomains) + @($workerDomains) | Where-Object { $_ } | Select-Object -Unique)
        $probeUrls = @()
        foreach ($d in $userDomains) {
            # CfProxy использует kws{dc}.<domain> (kws2 для DC2 и т.д.); apex обычно без A-записи.
            $probeUrls += ('https://kws1.{0}/' -f $d)
            $probeUrls += ('https://kws2.{0}/' -f $d)
        }
        foreach ($d in $workerDomains) { $probeUrls += ('https://{0}/' -f $d) }
        $probeUrls = @($probeUrls | Select-Object -Unique)
        return [pscustomobject]@{
            ConfigPath    = $p
            UserDomains   = $userDomains
            WorkerDomains = $workerDomains
            ZapretDomains = $zapretDomains
            ProbeUrls     = $probeUrls
            Port          = [int]$j.port
            CfProxy       = ($j.cfproxy -ne $false)
            H2On          = ($j.h2 -ne $false)
            NoSecure      = ($j.no_secure -eq $true)
        }
    } catch { return $null }
}

function Update-ProbeTargets {
    $list = @(
        [pscustomobject]@{ Url = 'https://www.youtube.com/generate_204';              AnyCode = $false }
        [pscustomobject]@{ Url = 'https://redirector.googlevideo.com/generate_204';   AnyCode = $false }
    )
    if ($Cfg.telegramProbe -and $Cfg.telegramAuto) {
        foreach ($u in @($script:TgwsProbeUrls)) {
            if ($u) { $list += [pscustomobject]@{ Url = [string]$u; AnyCode = $true } }
        }
    }
    $script:ProbeTargets = @($list)
}

function Sync-TgwsIntegration {
    param([switch]$Force)
    $nowSec = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $every = [math]::Max(5, [int]$Cfg.tgwsSyncSec)
    if (-not $Force -and (($nowSec - $script:lastTgwsSync) -lt $every)) { return $false }
    $script:lastTgwsSync = $nowSec

    $cfgPath = Get-TgwsConfigPath
    $info = Read-TgwsInfo
    if ($Cfg.telegramAuto -and -not $info -and $script:Tgws -and (Test-Path -LiteralPath $cfgPath)) {
        return $false   # конфиг временно не читается (обновление/блокировка) — оставляем прошлые данные
    }

    $newSig = if ($info) {
        (@($info.ZapretDomains) -join ',') + '|' + (@($info.ProbeUrls) -join ',') + '|' + $info.Port + '|' + $info.CfProxy + '|' + $info.H2On + '|' + $info.NoSecure
    } else { '' }
    if ($newSig -eq $script:TgwsSignature) { return $false }

    $script:Tgws = $info
    $script:TgwsSignature = $newSig
    $script:TgwsZapretDomains = if ($info) { @($info.ZapretDomains) } else { @() }
    $script:TgwsProbeUrls = if ($info -and $Cfg.telegramProbe) { @($info.ProbeUrls) } else { @() }
    Update-ProbeTargets

    if ($info) {
        $allDom = @(@($info.UserDomains) + @($info.WorkerDomains) | Where-Object { $_ }) -join ', '
        if ($allDom) {
            $tlsTxt = if ($info.NoSecure) { 'выкл (HTTP)' } else { 'вкл' }
            Write-Log ('TgWsProxy: домены [{0}] | в zapret: [{1}] | порт {2} | H2={3} | TLS CF={4}' -f $allDom, (@($info.ZapretDomains) -join ', '), $info.Port, $info.H2On, $tlsTxt) 'Cyan'
        } else {
            Write-Log 'TgWsProxy: в конфиге не выбрано ни одного CF-домена' 'DarkYellow'
        }
    } else {
        Write-Log 'TgWsProxy: конфиг не найден или авто-режим выключен' 'DarkGray'
    }
    return $true
}

# ---------- подсадка доменов в zapret (универсально, переживает обновления) ----------
# Доливает extraDomains (ручные + авто из TgWsProxy) в lists\list-general-user.txt, если их там нет.
# Этот файл winws читает как --hostlist (поддомены учитываются автоматически), и перечитывает
# при изменении файла. При обновлении zapret (новая папка версии) AutoSwitch снова всё добавит.
function Add-ExtraDomains {
    if (-not $Cfg.injectDomains) { return }
    $domains = @()
    foreach ($d in @($Cfg.extraDomains)) {
        $dd = ("$d").Trim()
        if ($dd) { $domains += $dd }
    }
    foreach ($d in @($script:TgwsZapretDomains)) {
        $dd = ("$d").Trim()
        if ($dd) { $domains += $dd }
    }
    $domains = @($domains | Select-Object -Unique)
    if ($domains.Count -eq 0) { return }
    $userList = Join-Path $LISTS 'list-general-user.txt'
    if (-not (Test-Path -LiteralPath $LISTS)) { New-Item -ItemType Directory -Path $LISTS -Force | Out-Null }
    if (-not (Test-Path -LiteralPath $userList)) { Set-Content -LiteralPath $userList -Value '# user domains' -Encoding UTF8 }
    $existing = @{}
    foreach ($ln in Get-Content -LiteralPath $userList) { $existing[$ln.Trim().ToLower()] = $true }
    $added = @()
    foreach ($d in $domains) {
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
    $picked = $all
    $pool = $Cfg.strategyPool
    if ($pool -and $pool.Count -gt 0) {
        $sel = @()
        foreach ($n in $pool) {
            $m = $all | Where-Object { $_.Name -eq $n } | Select-Object -First 1
            if ($m) { $sel += $m }
        }
        if ($sel.Count -gt 0) { $picked = $sel }
    }
    # «Проверенные» стратегии из preferredStrategies идут первыми (в своём порядке),
    # остальные — следом в порядке strategyPool. Так первичная проверка сначала пробует
    # то, что уже работало, а не перебирает всё подряд.
    $pref = @($Cfg.preferredStrategies | Where-Object { $_ } | ForEach-Object { "$_".Trim() } | Select-Object -Unique)
    if ($pref.Count -gt 0) {
        $ordered = @()
        foreach ($n in $pref) {
            $m = $picked | Where-Object { $_.Name -eq $n } | Select-Object -First 1
            if ($m) { $ordered += $m }
        }
        foreach ($s in $picked) {
            if (@($ordered | ForEach-Object { $_.Name }) -notcontains $s.Name) { $ordered += $s }
        }
        if ($ordered.Count -gt 0) { return $ordered }
    }
    return $picked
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
    $winwsArgs = Get-WinwsArgs -BatPath $Strategy.Path
    if ($Verbose) { Write-Log ("ARGS: " + $winwsArgs) 'DarkGray' }
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName         = $Winws
    $psi.Arguments        = $winwsArgs
    $psi.WorkingDirectory = $Bin
    $psi.UseShellExecute  = $true
    $psi.WindowStyle      = 'Minimized'
    [void][System.Diagnostics.Process]::Start($psi)
    # ждём, пока winws поднимется и не умрёт сразу (кривые аргументы/порт)
    $t = [Diagnostics.Stopwatch]::StartNew()
    while ($t.ElapsedMilliseconds -lt 5000) {
        if (Get-Process -Name $script:WinwsProc -ErrorAction SilentlyContinue) {
            Start-Sleep -Milliseconds 600
            return [bool](Get-Process -Name $script:WinwsProc -ErrorAction SilentlyContinue)
        }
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

# цели: [0]=YouTube (generate_204), [1]=видео-канал GoogleVideo (redirector.googlevideo.com/generate_204)
# (именно этот канал отваливается с ERR_CONNECTION_RESET / 403 / TIMED_OUT, i.ytimg — лишь картинки)
# Telegram-цели (kws1/kws2 из TgWsProxy) добавляются/обновляются в Update-ProbeTargets.
$script:ProbeTargets = @(
    [pscustomobject]@{ Url = 'https://www.youtube.com/generate_204';              AnyCode = $false }
    [pscustomobject]@{ Url = 'https://redirector.googlevideo.com/generate_204';   AnyCode = $false }
)

# пул runspace'ов создаём один раз и переиспользуем (это и есть "мультипоток")
# запас потоков с запасом: набор целей может вырасти после синхронизации TgWsProxy
$Pool = [runspacefactory]::CreateRunspacePool(1, 16)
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
    # Общий дедлайн на весь раунд, чтобы зависшая проба не растягивала цикл и не подвешивала трей.
    $deadline = [DateTime]::UtcNow.AddMilliseconds($Cfg.probeTimeoutMs + 800)
    $res = foreach ($j in $jobs) {
        try {
            $r = $null
            $waitH = $j.handle.AsyncWaitHandle
            $remainMs = [int][math]::Max(0, ($deadline - [DateTime]::UtcNow).TotalMilliseconds)
            if ($waitH.WaitOne($remainMs)) {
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
    # Telegram: целей может быть несколько (kws1/kws2/worker). Канал считается живым,
    # если отвечает хотя бы один из них (HTTP-код любой — важен сам факт прохождения TLS/DPI).
    $tg = $null
    if ($r.Count -ge 3) {
        $tgParts = @($r[2..($r.Count - 1)])
        $tgOkParts = @($tgParts | Where-Object { $_.ok })
        $tgOk = ($tgOkParts.Count -gt 0)
        $tgSrc = if ($tgOk) { $tgOkParts } else { $tgParts }
        $tgMs = [math]::Round((($tgSrc | Measure-Object -Property ms -Average).Average))
        $tg = [pscustomobject]@{ ok = $tgOk; ms = $tgMs; code = $tgParts[0].code }
    }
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

# Первичная проверка стратегий (один раз, когда рейтинга ещё нет).
# Идём по списку сверху вниз: сначала preferredStrategies, потом strategyPool.
# Первая стратегия, которая реально подняла winws и прошла HTTPS-пробу, сохраняется
# в рейтинг как стартовая — дальше AutoSwitch стартует сразу с неё и не сканирует всё заново.
function Invoke-FirstRunCheck {
    param([array]$Strategies)
    Write-Log ('=== ПЕРВИЧНАЯ ПРОВЕРКА СТРАТЕГИЙ (один раз): проверяю {0} шт. ===' -f $Strategies.Count) 'Cyan'
    $chosen = $null
    $tested = 0
    foreach ($s in $Strategies) {
        $tested++
        Stop-Winws
        Set-ActiveVariant -StrategyName $s.Name
        if (-not (Start-Strategy -Strategy $s)) {
            Write-Log ('  [{0}/{1}] {2}: winws не запустился' -f $tested, $Strategies.Count, $s.Name) 'DarkYellow'
            continue
        }
        Start-Sleep -Milliseconds 1000
        $h = Get-Health
        if (-not $h.ok) { Start-Sleep -Milliseconds 700; $h = Get-Health }
        if ($h.ok) {
            $latTxt = if ($h.yt.ok -and $h.gv.ok) { '{0}мс (yt+gv)' -f $h.lat }
                      elseif ($h.yt.ok) { '{0}мс (только yt)' -f $h.lat }
                      else { '{0}мс (только gv)' -f $h.lat }
            Write-Log ('  [{0}/{1}] {2}: РАБОТАЕТ, {3}' -f $tested, $Strategies.Count, $s.Name, $latTxt) 'Green'
            $chosen = $s
            break
        }
        Write-Log ('  [{0}/{1}] {2}: проба не прошла (yt={3}/{4}, gv={5}/{6})' -f $tested, $Strategies.Count, $s.Name, [int]$h.yt.ok, $h.yt.code, [int]$h.gv.ok, $h.gv.code) 'DarkYellow'
    }
    if ($chosen) {
        # Сразу закрепляем выбор в рейтинге, чтобы при следующем запуске стартовать с него.
        Update-StrategyScore -StrategyName $chosen.Name -DurationSec 30 -Failed $false
        if ($script:activeVariantIdx -ge 0) {
            Update-StrategyScore -Key ('{0}|v{1}' -f $chosen.Name, $script:activeVariantIdx) -DurationSec 30 -Failed $false
        }
        $varTxt = Get-VariantLogText -VariantOverride $script:variantOverride -VariantIdx $script:activeVariantIdx
        Write-Log ('Первичная проверка: выбрана {0}{1} — сохранена как стартовая' -f $chosen.Name, $varTxt) 'Green'
        return $chosen
    }
    Write-Log 'Первичная проверка: ни одна стратегия не прошла пробу — запускаю первую, дальше подключится обычный рейтинг' 'Red'
    return $null
}

# ============================================================
#                            СТАРТ
# ============================================================
$strategies = Get-Strategies
if ($strategies.Count -eq 0) {
    Show-StartupError ("В папке zapret не найдены файлы стратегий general*.bat:`n{0}`n`nПохоже, zapret установлен не полностью. Переустановите zapret или AutoSwitch." -f $Root)
    exit 1
}

Write-Log '===================================================' 'DarkGray'
Write-Log ('AutoSwitch v{0} запущен. Стратегий найдено: {1}' -f $AutoSwitchVersion, $strategies.Count) 'Cyan'
Write-Log ('Папка: {0}' -f $Root) 'DarkGray'
Write-Log ('Интервал проверки: {0}с | порог медленно: {1}мс | авто-свитч: {2}' -f $Cfg.probeIntervalSec, $Cfg.slowThresholdMs, $Cfg.autoSwitch) 'DarkGray'
Write-Log ('Защита от дребезга: sticky={0}м | cooldown={1}м | браузер: FAIL x{2} за {3}с или простой {4}с, пауза после свитча {5}с | свежий OK {6}с' -f $Cfg.stickyMinutes, $Cfg.cooldownMinutes, $Cfg.browserFailConfirm, $Cfg.browserFailWindowSec, $Cfg.browserStallConfirmSec, $Cfg.browserStabilizeSec, $Cfg.browserOkFreshSec) 'DarkGray'
Write-Log '===================================================' 'DarkGray'

# Telegram/TgWsProxy: подхватить CF-домены из его конфига и добавить в zapret (до старта/проверки winws)
Sync-TgwsIntegration -Force | Out-Null
Add-ExtraDomains

# выбор стартовой стратегии
Load-Stats
$current = $null
$alreadyRunning = $false
if ($Cfg.benchmark) {
    $current = Invoke-Benchmark -Strategies $strategies
} elseif ($Cfg.startStrategy) {
    $current = $strategies | Where-Object { $_.Name -eq $Cfg.startStrategy } | Select-Object -First 1
} elseif ($Cfg.firstRunCheck -and $Cfg.autoRanking -and $script:Stats.Count -eq 0 -and (Test-InternetBaseline)) {
    $current = Invoke-FirstRunCheck -Strategies $strategies
    if ($current) { $alreadyRunning = $true }
} elseif ($Cfg.autoRanking -and $script:Stats.Count -gt 0) {
    # Берем стратегию с наивысшим накопленным рейтингом
    # (при равенстве — более проверенную по SuccessSeconds, затем давно не использованную)
    $curCands = @($strategies | ForEach-Object {
        $ri = Get-StrategyRankInfo -StrategyName $_.Name
        [pscustomobject]@{ Strategy = $_; Score = $ri.Score; SuccessSec = $ri.SuccessSec; LastUsed = $ri.LastUsed }
    })
    $curCands = @($curCands | Sort-Object `
        @{Expression = { $_.Score }; Descending = $true }, `
        @{Expression = { $_.SuccessSec }; Descending = $true }, `
        @{Expression = { $_.LastUsed }; Descending = $false }, `
        @{Expression = { $_.Strategy.Name }; Descending = $false })
    # При равном рейтинге (например, всё по 100) уважаем порядок preferredStrategies.
    $top = $curCands[0].Score
    $tied = @($curCands | Where-Object { $_.Score -eq $top -and $_.SuccessSec -eq $curCands[0].SuccessSec -and $_.LastUsed -eq $curCands[0].LastUsed })
    $pref = @($Cfg.preferredStrategies | Where-Object { $_ } | ForEach-Object { "$_".Trim() })
    $pick = $null
    foreach ($n in $pref) {
        $m = $tied | Where-Object { $_.Strategy.Name -eq $n } | Select-Object -First 1
        if ($m) { $pick = $m; break }
    }
    if (-not $pick) { $pick = $curCands[0] }
    $current = $pick.Strategy
}
if (-not $current) { $current = $strategies[0] }

if (-not $alreadyRunning) {
    # Пробуем запустить выбранную; если не поднялась (устаревший рейтинг/сменилась сеть) —
    # перебираем остальные, пока какая-нибудь не запустится. Без ручного выбора в zapret.
    $script:variantOverride = $null
    $script:activeVariantIdx = -1
    $startOrder = @($current) + @($strategies | Where-Object { $_.Name -ne $current.Name })
    $started = $false
    foreach ($cand in $startOrder) {
        Stop-Winws
        Set-ActiveVariant -StrategyName $cand.Name
        if (Start-Strategy -Strategy $cand) {
            if ($cand.Name -ne $current.Name) {
                Write-Log ('Стратегия {0} не запустилась — стартую {1}' -f $current.Name, $cand.Name) 'Yellow'
            }
            $current = $cand
            $started = $true
            break
        }
    }
    if (-not $started) {
        Write-Log ('Не удалось запустить ни одну стратегию (проверено {0} шт.)' -f $startOrder.Count) 'Red'
        Show-StartupError ("AutoSwitch не смог запустить winws ни с одной стратегией.`n`nЧто проверить:`n1) Папка zapret лежит рядом с AutoSwitch.exe и в ней есть bin\winws2.exe (или winws.exe).`n2) Антивирус не удалил winws2.exe / WinDivert64.sys.`n3) AutoSwitch запущен от имени администратора.`n`nЛог: {0}" -f $LogFile)
        exit 1
    }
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
$script:strategyStartedAt = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()   # реальное время старта стратегии (не сбрасывается при начислении бонуса!)
$script:lastRewardSec      = $script:strategyStartedAt
$script:lastSlowIgnoreLog  = 0
$script:browserSuppressUntil = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() + [long]([double]$Cfg.browserStabilizeSec * 1000)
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
    # TgWsProxy мог обновиться/сменить домен — периодически перечитываем его конфиг (не чаще tgwsSyncSec).
    # winws сам перечитывает list-general-user.txt при изменении файла, рестарт не нужен.
    if (Sync-TgwsIntegration) { Add-ExtraDomains }

    # winws умер сам по себе (проверяем $script:WinwsProc, т.е. winws2 для Запрета 2)
    if (-not (Get-Process -Name $script:WinwsProc -ErrorAction SilentlyContinue)) {
        $script:winwsDeaths++
        if ($script:winwsDeaths -ge 3) {
            # стратегия не держит winws — переходим к следующей по рейтингу, а не зацикливаемся
            Write-Log ('winws не держится на {0} — перехожу на другую стратегию' -f $script:current.Name) 'Magenta'
            Set-StrategyCooldown -StrategyName $script:current.Name
            $next = Get-NextBestStrategy -CurrentStrategy $script:current -AllStrategies $strategies
            $started = $false
            $tries = 0
            while (-not $started -and $tries -lt $strategies.Count) {
                $tries++
                Stop-Winws
                Set-ActiveVariant -StrategyName $next.Name
                if (Start-Strategy -Strategy $next) {
                    $started = $true
                } else {
                    Write-Log ('Не удалось запустить {0}, пробую следующую' -f $next.Name) 'Red'
                    Set-StrategyCooldown -StrategyName $next.Name
                    $next = Get-NextBestStrategy -CurrentStrategy $script:current -AllStrategies $strategies
                }
            }
            $script:winwsDeaths = 0
            if ($started) {
                Reset-AfterSwitch -Strategy $next -Why 'switch'
                Write-Log ('Теперь активна: {0}' -f $script:current.Name) 'Green'
            } else {
                Write-Log 'Не удалось запустить ни одну стратегию после падения winws' 'Red'
            }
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

    # реальный сигнал из браузера (расширение).
    # Антидребезг: одна ошибка (часто это оборванный seek/старый запрос) НЕ переключает стратегию;
    # нужно browserFailConfirm ошибок подряд в пределах browserFailWindowSec.
    # Сразу после свитча (browserStabilizeSec) ошибки старых соединений игнорируются.
    $bs = $script:bstate
    $nowMs = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    $browserOKFresh = $false
    $browserFail = $false
    $browserFailFast = $false
    $browserFailChain = 0
    $browserFailSpanMs = 0
    $browserFailAgeMs = 0
    $browserFailErr = ''
    if ($bs) {
        $okFresh = ([long]$bs.okTs -gt 0) -and (($nowMs - [long]$bs.okTs) -lt ([double]$Cfg.browserOkFreshSec * 1000))
        $browserOKFresh = [bool]($okFresh -and ($bs.status -eq 'OK'))
        $suppressed = ($nowMs -lt [long]$script:browserSuppressUntil)
        if (-not $suppressed -and $bs.status -eq 'FAIL' -and ([long]$bs.lastFailTs -gt 0)) {
            $browserFailChain = [int]$bs.failChain
            $chainStart = [long]$bs.failChainStart
            $browserFailSpanMs = [math]::Max(0, ([long]$bs.lastFailTs - $chainStart))
            $browserFailAgeMs = [math]::Max(0, ($nowMs - $chainStart))
            $needFails = [math]::Max(1, [int]$Cfg.browserFailConfirm)
            $windowMs = [double]$Cfg.browserFailWindowSec * 1000
            # Быстрый путь: 2+ ошибки подряд в пределах окна (антидребезг от одиночного сбоя).
            $fastOk = (($nowMs - [long]$bs.lastFailTs) -lt [math]::Max(4000.0, $windowMs)) -and
                      ($browserFailChain -ge $needFails) -and ($browserFailSpanMs -le $windowMs)
            # Медленный путь: одна ошибка (например ERR_TIMED_OUT) и OK так и не пришёл — поток реально завис.
            $stallMs = [double]$Cfg.browserStallConfirmSec * 1000
            $stallOk = ($stallMs -gt 0) -and ($browserFailChain -ge 1) -and
                       ($browserFailAgeMs -ge $stallMs) -and ($browserFailAgeMs -le ($stallMs + 15000))
            if ($fastOk -or $stallOk) {
                $browserFail = $true
                $browserFailFast = [bool]$fastOk
                $browserFailErr = [string]$bs.topErr
            }
        }
    }
    if ($browserFail) {
        $h.ok = $false; $h.slow = $false
    }
    elseif ($browserOKFresh) {
        # Если curl видит отвал (yt=False/gv=False), не даем старому OK маскировать реальный сбой
        if ($h.yt.ok -or $h.gv.ok) { $h.ok = $true; $h.slow = $false }
    }

    # ведём окно задержки
    if ($h.ok) {
        [void]$script:hist.Add($h.lat)
        while ($script:hist.Count -gt $Cfg.historySize) { $script:hist.RemoveAt(0) }
    }
    $avg = if ($script:hist.Count) { [math]::Round(($script:hist | Measure-Object -Average).Average) } else { $h.lat }

    # Поощряем стратегию за каждые 30 секунд стабильной работы.
    # strategyStartedAt НЕ трогаем — это реальное время старта стратегии (нужно для sticky/штрафа).
    $nowSec = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    if ($h.ok -and -not $h.slow -and ($nowSec - $script:lastRewardSec) -ge 30) {
        $tickSec = [math]::Min(60, [math]::Max(30, $nowSec - $script:lastRewardSec))
        Update-StrategyScore -StrategyName $script:current.Name -DurationSec $tickSec -Failed $false
        if ($script:activeVariantIdx -ge 0) {
            Update-StrategyScore -Key ('{0}|v{1}' -f $script:current.Name, $script:activeVariantIdx) -DurationSec $tickSec -Failed $false
        }
        $script:lastRewardSec = $nowSec
    }

    $status = if ($h.ok -and -not $h.slow) { 'OK' } elseif ($h.ok -and $h.slow) { 'SLOW' } else { 'FAIL' }
    $color  = if ($status -eq 'OK') { 'Green' } elseif ($status -eq 'SLOW') { 'Yellow' } else { 'Red' }
    $tgTxt  = if ($h.tg) { ' | tg={0}({1}мс)' -f $h.tg.ok, $h.tg.ms } else { '' }
    Write-Host ('  [{0}] {1} | avg={2}мс | yt={3}({4}к) {5}мс gv={6}({7}к) {8}мс{9}' -f $status, $script:current.Name, $avg, $h.yt.ok, $h.yt.code, $h.yt.ms, $h.gv.ok, $h.gv.code, $h.gv.ms, $tgTxt) -ForegroundColor $color
    Set-TrayText ('[{0}] {1} {2}мс' -f $status, $script:current.Name, $avg)

    if (-not $Cfg.autoSwitch) { return }

    $uptimeSec = [math]::Max(0, $nowSec - $script:strategyStartedAt)
    $sticky = ([double]$Cfg.stickyMinutes -gt 0) -and ($uptimeSec -ge ([double]$Cfg.stickyMinutes * 60))

    # накопление серий
    if (-not $h.ok) { $script:failStreak++; $script:slowStreak = 0 }
    elseif ($h.slow) {
        $script:failStreak = 0
        if ($sticky -or $browserOKFresh) {
            # Sticky winner / свежий OK браузера: задержка не повод рвать работающий поток
            $script:slowStreak = 0
            if (($nowSec - $script:lastSlowIgnoreLog) -ge 120) {
                $script:lastSlowIgnoreLog = $nowSec
                $whyKeep = if ($sticky) { 'sticky: стратегия работает уже {0} мин' -f [math]::Floor($uptimeSec / 60) } else { 'браузер подтверждает свежие загрузки медиа' }
                Write-Log ('Задержка {0}мс, но стратегию не меняю ({1})' -f $avg, $whyKeep) 'DarkYellow'
            }
        } else { $script:slowStreak++ }
    }
    else { $script:failStreak = 0; $script:slowStreak = 0 }

    # Telegram-домен падает, но YouTube жив -> обычно это НЕ чинится сменой стратегии,
    # поэтому по умолчанию НЕ переключаем (telegramSwitch=false), только инфо.
    if ($h.tg -and $Cfg.telegramSwitch) {
        if (-not $h.tg.ok -and $h.ok) { $script:tgStreak++ } else { $script:tgStreak = 0 }
    } else { $script:tgStreak = 0 }

    $doSwitch = ($script:failStreak -ge $Cfg.failSwitchCount) -or ($script:slowStreak -ge $Cfg.slowSwitchCount) -or ($script:tgStreak -ge $Cfg.failSwitchCount) -or $browserFail
    if (-not $doSwitch) { return }

    # --- ПЕРЕКЛЮЧЕНИЕ ---
    $nowSec = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $durSec = [math]::Max(1, ($nowSec - $script:strategyStartedAt))
    $upTxt = if ($durSec -ge 60) { '{0}м' -f [math]::Floor($durSec / 60) } else { '{0}с' -f $durSec }
    Update-StrategyScore -StrategyName $script:current.Name -DurationSec $durSec -Failed $true
    if ($script:activeVariantIdx -ge 0) {
        Update-StrategyScore -Key ('{0}|v{1}' -f $script:current.Name, $script:activeVariantIdx) -DurationSec $durSec -Failed $true
    }
    # не возвращаемся к упавшей стратегии cooldownMinutes
    Set-StrategyCooldown -StrategyName $script:current.Name

    $next = Get-NextBestStrategy -CurrentStrategy $script:current -AllStrategies $strategies

    # выбираем лучшую вариацию disorder для следующей стратегии
    Set-ActiveVariant -StrategyName $next.Name

    $curScore = if ($script:Stats.ContainsKey($script:current.Name)) { [math]::Round($script:Stats[$script:current.Name].Score, 1) } else { 100 }
    $nextScore = if ($script:Stats.ContainsKey($next.Name)) { [math]::Round($script:Stats[$next.Name].Score, 1) } else { 100 }
    $varTxt = (Get-VariantLogText -VariantOverride $script:variantOverride -VariantIdx $script:activeVariantIdx) -replace '^ \| disorder: ', ' disorder='

    $reason = if ($browserFail -and $browserFailFast) { 'браузер: {0} ошиб(ки) подряд за {1}с, {2}' -f $browserFailChain, [math]::Round($browserFailSpanMs / 1000.0, 1), $browserFailErr }
              elseif ($browserFail) { 'браузер: {0}, нет успешных сегментов {1}с' -f $browserFailErr, [math]::Round($browserFailAgeMs / 1000.0, 1) }
              elseif ($script:failStreak -ge $Cfg.failSwitchCount) { 'связь падает ({0} подряд)' -f $script:failStreak }
              elseif ($script:tgStreak -ge $Cfg.failSwitchCount) { 'Telegram-домен недоступен ({0} подряд)' -f $script:tgStreak }
              else { 'задержка высокая ({0} подряд, avg={1}мс)' -f $script:slowStreak, $avg }
    Write-Log ('ПЕРЕКЛЮЧЕНИЕ: {0} (ранг: {1}) -> {2} (ранг: {3}){4} [{5} | отработала {6}]' -f $script:current.Name, $curScore, $next.Name, $nextScore, $varTxt, $reason, $upTxt) 'Magenta'

    Stop-Winws
    $started = $false
    $tries = 0
    while (-not $started -and $tries -lt $strategies.Count) {
        $tries++
        if ($tries -gt 1) { Stop-Winws }
        Set-ActiveVariant -StrategyName $next.Name
        if (Start-Strategy -Strategy $next) {
            $started = $true
        } else {
            Write-Log ('Не удалось запустить {0}, пробую следующую' -f $next.Name) 'Red'
            Set-StrategyCooldown -StrategyName $next.Name
            $next = Get-NextBestStrategy -CurrentStrategy $script:current -AllStrategies $strategies
        }
    }
    if ($started) {
        Reset-AfterSwitch -Strategy $next -Why 'switch'
        Write-Log ('Теперь активна: {0}' -f $script:current.Name) 'Green'
    } else {
        Write-Log 'Не удалось запустить ни одну стратегию — остаюсь на текущей (перезапущу позже)' 'Red'
        $script:failStreak = 0; $script:slowStreak = 0; $script:tgStreak = 0
        $script:grace = $Cfg.graceCycles
    }
}

# ---------- приёмник браузера ----------
function Start-BrowserListener {
    if (-not $Cfg.browserListen) { return }
    $prefix = 'http://127.0.0.1:{0}/' -f $Cfg.browserPort
    $script:bstate = [hashtable]::Synchronized(@{
        lastTs = 0; status = 'IDLE'; oks = 0; fails = 0; topErr = ''; videoId = ''; listenerError = ''; lastLogTs = 0
        okTs = 0; lastFailTs = 0; failChain = 0; failChainStart = 0; failTimes = @(); suppressUntil = 0; lastEvent = ''
    })
    $script:bstate.suppressUntil = [long]$script:browserSuppressUntil
    $listenerScript = {
        param($state, $prefix, $logFile, $failWindowMs)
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
                        $now = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
                        $prev = [string]$state.status
                        $st = [string]$j.status
                        $hasEvt = $j.PSObject.Properties.Name -contains 'event'
                        $evt = if ($hasEvt -and $j.event) { [string]$j.event } elseif ($st -eq 'FAIL') { 'fail' } else { 'ok' }
                        $state.lastTs = $now
                        $state.oks = $j.oks; $state.fails = $j.fails
                        if ($j.PSObject.Properties.Name -contains 'topErr') { $state.topErr = [string]$j.topErr }
                        if ($j.PSObject.Properties.Name -contains 'videoId') { $state.videoId = [string]$j.videoId }
                        $state.lastEvent = $evt
                        if ($evt -eq 'fail') {
                            # После свитча старые соединения ещё могут сыпать ошибками — не считаем их.
                            if ($now -ge [long]$state.suppressUntil) {
                                # Скользящее окно: храним только ошибки за последние failWindowMs (антидребезг).
                                $old = @($state.failTimes)
                                $fresh = @($old | Where-Object { ($now - [long]$_) -le [long]$failWindowMs })
                                $fresh += $now
                                $state.failTimes = @($fresh)
                                $state.failChain = @($fresh).Count
                                $state.failChainStart = [long]$fresh[0]
                                $state.lastFailTs = $now
                                $state.status = 'FAIL'
                            }
                        } elseif ($evt -eq 'ok') {
                            $state.okTs = $now
                            $state.failChain = 0
                            $state.failChainStart = 0
                            $state.failTimes = @()
                            $state.lastFailTs = 0
                            $state.status = 'OK'
                        } elseif ($evt -eq 'idle') {
                            $state.failChain = 0
                            $state.failChainStart = 0
                            $state.failTimes = @()
                            $state.lastFailTs = 0
                            $state.status = 'IDLE'
                        }
                        $isFail = ($state.status -eq 'FAIL')
                        $recovered = ($prev -eq 'FAIL' -and $state.status -eq 'OK')
                        if (($isFail -or $recovered) -and ($now - $state.lastLogTs) -gt 15000) {
                            $state.lastLogTs = $now
                            try { Add-Content -LiteralPath $logFile -Value ('{0}  БРАУЗЕР: status={1} fails={2} chain={3} topErr={4} video={5}' -f (Get-Date -Format 'HH:mm:ss'), $state.status, $state.fails, $state.failChain, $state.topErr, $state.videoId) -Encoding UTF8 } catch {}
                        }
                    } catch {}
                }
                $buf = [Text.Encoding]::UTF8.GetBytes('ok')
                $resp.ContentLength64 = $buf.Length
                $resp.OutputStream.Write($buf, 0, $buf.Length); $resp.Close()
            } catch {}
        }
    }
    $failWindowMs = [long]([double]$Cfg.browserFailWindowSec * 1000)
    $ps = [powershell]::Create().AddScript($listenerScript).AddArgument($script:bstate).AddArgument($prefix).AddArgument($LogFile).AddArgument($failWindowMs)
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
# Пишем скрипт во временный .ps1 и запускаем через -File — так надёжнее, чем передавать
# многословную строку с кавычками через -Command (там легко сломать экранирование и
# получить ту самую "белиберду" вместо скрипта, как в старой версии).
function Start-LiveConsole {
    $tmp = Join-Path $env:TEMP ('AutoSwitch-console-{0}.ps1' -f [guid]::NewGuid())
    $scriptLines = @(
        '$Host.UI.RawUI.WindowTitle = "AutoSwitch - живая консоль (можно закрыть, AutoSwitch продолжит работать)"',
        '$Host.UI.RawUI.BackgroundColor = "Black"',
        '$Host.UI.RawUI.ForegroundColor = "Green"',
        'Clear-Host',
        'Write-Host "Это ЖИВОЙ лог. Закрытие этого окна НЕ остановит AutoSwitch (он работает скрыто в трее)." -ForegroundColor Yellow',
        'Write-Host "---------------------------------------------------------------" -ForegroundColor DarkGray',
        ('Get-Content -LiteralPath "{0}" -Wait -Tail 40' -f $LogFile)
    )
    Set-Content -LiteralPath $tmp -Value $scriptLines -Encoding UTF8
    Start-Process powershell.exe -ArgumentList @('-NoProfile', '-NoExit', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $tmp + '"'))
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
        Set-ActiveVariant -StrategyName $next.Name
        Write-Log ('Ручное переключение -> {0}' -f $next.Name) 'Magenta'
        Stop-Winws
        if (Start-Strategy -Strategy $next) {
            Reset-AfterSwitch -Strategy $next -Why 'manual'
            Write-Log ('Теперь активна: {0}' -f $script:current.Name) 'Green'
        } else {
            Write-Log ('Не удалось запустить {0}' -f $next.Name) 'Red'
        }
        $miCurrent.Text = ('Текущая: ' + $script:current.Name)
    })

    $script:miTg = New-Object System.Windows.Forms.ToolStripMenuItem
    $script:miTg.Text = 'Telegram (TgWsProxy): авто-домены в zapret'
    $script:miTg.Checked = [bool]$Cfg.telegramAuto
    $script:miTg.ToolTipText = 'Автоматически читать домены из настроек TgWsProxy, добавлять их в zapret (list-general-user.txt) и проверять Telegram-канал. Переживает обновления TgWsProxy и zapret.'
    $script:miTg.add_Click({
        $Cfg.telegramAuto = -not [bool]$Cfg.telegramAuto
        $script:miTg.Checked = [bool]$Cfg.telegramAuto
        Save-ConfigKey -Key 'telegramAuto' -Value ([bool]$Cfg.telegramAuto)
        $script:lastTgwsSync = [long]0
        [void](Sync-TgwsIntegration -Force)
        Add-ExtraDomains
        if ($Cfg.telegramAuto) { Write-Log 'Telegram (TgWsProxy): авто-домены включены' 'Cyan' }
        else                   { Write-Log 'Telegram (TgWsProxy): авто-домены выключены (строки в zapret остаются)' 'Yellow' }
    })
    $null = $menu.Items.Add($script:miTg)

    $script:miAutostart = New-Object System.Windows.Forms.ToolStripMenuItem
    $script:miAutostart.Text = 'Автозапуск с Windows (при входе в систему)'
    $script:miAutostart.Checked = Test-AutoSwitchAutostart
    $script:miAutostart.ToolTipText = 'Добавить/убрать AutoSwitch из автозапуска Windows. Включённый автозапуск создаёт задачу в Планировщике (старт в трее при входе, без запроса UAC).'
    $script:miAutostart.add_Click({
        try {
            if (Test-AutoSwitchAutostart) {
                if (Unregister-AutoSwitchAutostart) { Write-Log 'Автозапуск с Windows выключен' 'Yellow' }
            } else {
                $mode = Register-AutoSwitchAutostart
                if ($mode -eq 'task') {
                    Write-Log 'Автозапуск с Windows включён (Планировщик: при входе в систему, скрыто, без UAC)' 'Green'
                } elseif ($mode -eq 'shortcut') {
                    Write-Log 'Автозапуск с Windows включён (ярлык в автозагрузке; при входе Windows попросит права)' 'Yellow'
                } else {
                    Write-Log 'Не удалось включить автозапуск с Windows' 'Red'
                }
            }
        } catch {
            Write-Log ('Автозапуск: ошибка ' + $_.Exception.Message) 'Red'
        }
        $script:miAutostart.Checked = Test-AutoSwitchAutostart
    })
    $null = $menu.Items.Add($script:miAutostart)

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