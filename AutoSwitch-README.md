# AutoSwitch — умная надстройка над zapret (winws.exe)

Лежит в папке DPI (например `C:\dpi`), а не внутри zapret. При обновлении zapret
(новая папка `zapret-discord-youtube-*`) ничего переносить руками не надо — AutoSwitch
сам находит нужную папку. Работает **скрыто в трее** и может **автозапускаться** с Windows.

## Запуск — `AutoSwitch.exe` (рекомендуется)
Двойной клик по `AutoSwitch.exe` — запускает скрыто в трее. Один запрос прав
администратора (манифест exe сам его просит), без цепочки
vbs→cmd→powershell→UAC→powershell, которая была раньше (меньше поводов для
срабатывания антивируса на «подозрительную» цепочку процессов).
- Без аргументов — трей-режим.
- `AutoSwitch.exe -Console` — видимое окно с живым логом (для отладки).
- Любые другие аргументы (`-InstallAutostart`, `-Benchmark`, ...) прокидываются
  как есть в `AutoSwitch.ps1`.

Если `AutoSwitch.exe` ещё не собран (например, свежий `git clone` без публикации
лаунчера) — `AutoSwitch.bat`/`AutoSwitch-Tray.vbs` автоматически используют его,
если он есть, и в противном случае падают на старый способ через `powershell.exe`.

### Два старых режима (на случай, если exe нет)
- **Трей:** `AutoSwitch-Tray.vbs` (двойной клик) — запускает скрыто, иконка в трее.
- **Консоль (видимое окно):** `AutoSwitch.bat` — для отладки, видно живой лог.
  Закрытие окна = winws остаётся, но автопереключение отключается.

## Автозапуск с Windows (без UAC)
Однократно, от администратора:
```
AutoSwitch.exe -InstallAutostart
```
Создаёт задачу в Планировщике (при входе в Windows, скрыто, с правами — без запроса UAC).
Если рядом лежит `AutoSwitch.exe` — задача запускает именно его (без вложенного
powershell). Удалить:
```
AutoSwitch.exe -UninstallAutostart
```
После установки при каждом входе в Windows AutoSwitch сам стартует в трее.

## Сборка `AutoSwitch.exe` из исходников
Нативный лаунчер лежит в `launcher\` (C#, .NET). Собрать:
```
cd launcher
dotnet publish -c Release -r win-x64 --self-contained true -p:PublishSingleFile=true -o publish
copy publish\AutoSwitch.exe ..\AutoSwitch.exe
```
Получится один exe (~10 МБ, без отдельной установки .NET на машине пользователя).

## Как определяется папка zapret — `zapretDir` в `AutoSwitch.config.json`
- `"auto"` (по умолчанию) — среди подпапок с `bin\winws.exe` берёт **свежайшую**
  (по версии `1.10.4`→`1.10.5`, затем по дате).
- `"zapret-discord-youtube-1.10.4"` — конкретная подпапка в папке DPI.
- `"C:\путь\zapret"` — полный путь.
Флаг: `AutoSwitch.bat -ZapretDir "zapret-discord-youtube-1.10.5"`.

## Что проверяет (пробы, в мультипотоке)
- `https://www.youtube.com/generate_204` — веб-канал YouTube.
- `https://redirector.googlevideo.com/generate_204` — видео-канал (то, что реально
  отваливается с ERR_CONNECTION_RESET / 403).
- `https://modesthate.dpdns.org/` — домен TgWsProxy (Telegram-медиа); любой HTTP-ответ = дошло.
- `1.1.1.1:443` — базовая проверка «интернет есть». Если её нет — не переключает.

## Когда переключает
- YouTube-каналы падают N раз подряд — `failSwitchCount` (2);
- задержка выше порога N раз подряд — `slowSwitchCount` (3);
- Telegram-домен недоступен, но YouTube жив (DPI-специфично) — N раз.
После свитча — grace-период (`graceCycles`, 2), потом снова судит.

## Конфиг — `AutoSwitch.config.json`
| Ключ | Смысл |
|---|---|
| `zapretDir` | папка zapret: `auto` / имя подпапки / полный путь |
| `probeIntervalSec` | как часто проверять (сек), 4 |
| `slowThresholdMs` | порог «медленно», 500 |
| `failSwitchCount` | падений подряд до свитча, 2 |
| `slowSwitchCount` | «медленных» подряд до свитча, 3 |
| `graceCycles` | не судить после свитча, 2 |
| `startStrategy` | имя .bat для старта (пусто = первый / лучший) |
| `benchmark` | `true` — прогнать ВСЕ стратегии и выбрать лучшую |
| `benchmarkSeconds` | секунд на стратегию в бенчмарке, 6 |
| `injectDomains` | подсаживать домены в zapret при старте, true |
| `telegramProbe` | проверять Telegram-домен (только инфо), true |
| `telegramSwitch` | переключать стратегию из-за Telegram (по умолч. **false** — чтобы не ломать YouTube), false |
| `strategyPool` | небольшой набор стратегий (пусто = все). По умолч. 5 шт. |
| `extraDomains` | домены (TgWsProxy и пр.), `["modesthate.dpdns.org"]` |
| `autoSwitch` | главный выключатель авто-свитча, true |

Флаги: `-Tray`, `-InstallAutostart`, `-UninstallAutostart`, `-Benchmark`,
`-ZapretDir "..."`, `-StartStrategy "general (ALT4).bat"`, `-IntervalSec 3`, `-SlowMs 400`.

## Универсальность + переживание обновлений
При каждом старте AutoSwitch доливает `extraDomains` в `lists\list-general-user.txt`
папки zapret (если их там нет). winws читает этот файл как `--hostlist` → домен
получает desync. Новая версия zapret → `zapretDir:auto` сам выберет её и снова добавит.

## Telegram-медиа (TgWsProxy)
TgWsProxy гоняет трафик через домен в Cloudflare (`modesthate.dpdns.org`);
`149.154.167.220` — дата-центры Telegram (напрямую в РФ блокируются, отсюда прокси).
- Домен в zapret → winws делает desync и для соединения с Cloudflare-краем.
- Пингатор проверяет домен и учитывает его падение при выборе стратегии.
- IP Telegram пинговать НЕ надо — они всегда «красные» без прокси.

### Проверить в Cloudflare (если медиа виснет)
1. DNS: `modesthate` → CNAME на `*.workers.dev`, облако **оранжевое (Proxied)**.
2. SSL/TLS → **Full (strict)** (не Flexible — иначе цикл редиректов/обрыв WS).
3. Security: **не Under Attack** (иначе challenge'ит WebSocket → медиа виснет).
4. Network → **WebSockets ON**.
5. Cache для пути прокси → **Bypass**.
6. Worker держит долгоживущие WS-соединения и роутит путь TgWsProxy.

## Расширение браузера (реальные ошибки потока)
Чтобы AutoSwitch знал **реальную** картину (а не только `generate_204`), есть расширение:
папка `C:\dpi\autoswitch-extension\`.

Установка (Chrome/Edge):
1. Открой `chrome://extensions` (или `edge://extensions`).
2. Включи «Режим разработчика».
3. «Загрузить распакованное» → выбери `C:\dpi\autoswitch-extension`.
4. Открой YouTube — расширение шлёт на `127.0.0.1:8787` компактную сводку:
   статус `OK/FAIL/IDLE`, счётчики OK/FAIL и **топ-3 кода ошибок** (например
   `ERR_CONNECTION_RESET`, `HTTP_403`).

Как это использует AutoSwitch:
- `browserListen:true` — слушает `127.0.0.1:8787`.
- Если браузер говорит `FAIL` (медиа-поток режется) — AutoSwitch переключает стратегию,
  даже если curl-пробы «зелёные».
- Если браузер говорит `OK` — не дёргается из-за медленных curl-проб.
- Расширение можно не ставить — тогда работает только curl-проба (как раньше).

## Заметки
- Если стоит **служба** `zapret` (service.bat → Install Service) — AutoSwitch теперь
  **сам её удаляет** при старте (конфликтует). Ничего делать не надо.
- Чтобы сократить набор стратегий — отредактируй `strategyPool` в конфиге (пусто = все).
- Telegram по умолчанию **не** переключает стратегию (`telegramSwitch:false`) — чтобы
  рабочий YouTube не слетал. Включи `telegramSwitch:true`, если захочешь обратное.
- **Ротация логов:** текущий `AutoSwitch.log` живёт 12 часов (от момента создания),
  затем уходит в `logs\AutoSwitch-yyyyMMdd-HHmmss.log`; архивы старше 7 дней удаляются.
- **Вариации disorder:** `disorderVariants` в конфиге подменяют позицию `multidisorder`
  внутри стратегии; рейтинг ведётся по паре «стратегия × вариация». В конкурсе участвует
  ещё один вариант — «без подмены» (оригинал `.bat`/`service.bat`), он соревнуется наравне
  с явными вариациями: если для твоей сети стабильнее вообще не трогать disorder, со
  временем победит именно он.
- **Сброс рейтинга:** в меню трея — «Сбросить рейтинг (новая сеть/комп)», с двойным
  подтверждением (на случайный клик). Перед сбросом старый `AutoSwitch.stats.json`
  копируется рядом (`AutoSwitch.stats.backup-ГГГГММДД-ЧЧММСС.json`) — можно вернуть вручную.
- **Доп. домены:** можно добавлять в `AutoSwitch.extra-domains.txt` (по строке), не трогая конфиг.
- **Тюнинг браузера:** в меню трея есть «Оптимизировать браузер (QUIC off, DoH)» и откат;
  применяется политиками Chrome/Edge, нужен перезапуск браузера.
- План развития: `AutoSwitch-ROADMAP.md`.
- **Перенос на другой компьютер:** см. `INSTALL.md`. Собрать переносимый пакет —
  `AutoSwitch-MakePackage.ps1` (кладёт zip в `dist\`, без лога/рейтинга/zapret).
- **Один экземпляр:** если AutoSwitch уже висит в трее, второй запуск просто завершится (защита от «войны» за winws).
- **winws не держится** (падает) — после 3 неудачных перезапусков AutoSwitch **переходит к следующей** стратегии, а не зацикливается на одной.
- **Проба через `curl.exe`** (Schannel, как у браузера) — терпимее к `fooling=badseq`, меньше ложных «связь падает».
- Лог: `AutoSwitch.log` в папке DPI.
- Проверено: парсер аргументов .bat, идемпотентная подсадка доменов, мультипоточные
  пробы, резолв папки zapret (`auto`), трей+таймер. Синтаксис PS 5.1 — 0 ошибок.