# AutoSwitch (DPI Switcher) для zapret

[![Последний релиз](https://img.shields.io/github/v/release/modesthatred/zepret-dpi-switcher-skyslamp?label=release)](https://github.com/modesthatred/zepret-dpi-switcher-skyslamp/releases/latest)
[![Лицензия: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

**AutoSwitch** — умная надстройка над [zapret](https://github.com/bol-van/zapret) для Windows.
Она сама запускает `winws.exe` / `winws2.exe` с выбранной стратегией обхода DPI, в реальном
времени проверяет YouTube (и Telegram-канал TgWsProxy), сама переключает стратегии при
обрывах и запоминает, какая из них лучше работает именно в вашей сети.

Работает **скрыто в трее**, не открывает лишних окон, переживает обновления zapret,
подхватывает домены TgWsProxy и умеет **автозапускаться вместе с Windows**.

> **Для кого:** Windows 10/11 x64. Нужны права администратора (zapret использует драйвер
> WinDivert). Права запрашиваются один раз при запуске / установке.

---

## Содержание

- [Быстрая установка (автоустановщик)](#быстрая-установка-автоустановщик)
- [Как это работает](#как-это-работает)
- [Автозапуск с Windows](#автозапуск-с-windows)
- [Расширение браузера — пошагово](#расширение-браузера--пошагово-для-чайников)
- [Что проверяет AutoSwitch](#что-проверяет-autoswitch)
- [Когда AutoSwitch переключает стратегию](#когда-autoswitch-переключает-стратегию)
- [Меню в трее](#меню-в-трее)
- [Конфиг](#конфиг)
- [Telegram и TgWsProxy](#telegram-и-tgwsproxy)
- [Установка вручную (без установщика)](#установка-вручную-без-установщика)
- [Логи и решение проблем](#логи-и-решение-проблем)
- [Сборка из исходников](#сборка-из-исходников)
- [Лицензия и благодарности](#лицензия-и-благодарности)

---

## Быстрая установка (автоустановщик)

1. Откройте страницу **[Releases](https://github.com/modesthatred/zepret-dpi-switcher-skyslamp/releases/latest)**.
2. Скачайте **`AutoSwitch-Setup-v<версия>.exe`** (это и есть автоустановщик).
3. Запустите скачанный файл. Если Windows покажет синее окно SmartScreen
   («Система Windows защитила ваш компьютер»): **Подробнее → Выполнить в любом случае**
   (файл без цифровой подписи, это нормально для открытого проекта).
4. В установщике оставьте папку по умолчанию (`C:\Program Files\AutoSwitch`) и галочку
   **«Запускать AutoSwitch при входе в Windows»**, если хотите автозапуск. Нажмите **Установить**.
5. Установщик сам:
   - скопирует AutoSwitch, расширение, документацию и конфиг;
   - скачает **последний zapret** из [Flowseal/zapret-discord-youtube](https://github.com/Flowseal/zapret-discord-youtube)
     и распакует его в папку установки;
   - создаст задачу автозапуска (если галочка стоит) и ярлыки;
   - добавит программу в «Установка и удаление программ».
6. В конце нажмите **«Запустить DPI Switcher сейчас»** (или запустите ярлык
   **AutoSwitch (DPI Switcher)**). Подтвердите запрос прав администратора (UAC) — он нужен
   для WinDivert. В трее (возле часов, под стрелкой `^`) появится синий значок **DPI**.
7. Готово. YouTube должен работать. Для более точного отслеживания ошибок потока
   установите [расширение браузера](#расширение-браузера--пошагово-для-чайников) (2 минуты).

**Что делает установщик:** скачивает zapret (если его ещё нет в папке установки), ставит
AutoSwitch, создаёт ярлыки, при необходимости — автозапуск.  
**Чего он не делает:** не меняет системные файлы Windows, не трогает оригинальные файлы
zapret (кроме пользовательского `lists\list-general-user.txt`) и не устанавливает расширение
в браузер автоматически — расширение ставится вручную по инструкции ниже.

Если при установке не было интернета и zapret не скачался, установщик покажет окно с ошибкой.
Можно скачать zapret вручную (см. [ручную установку](#установка-вручную-без-установщика))
и положить папку `zapret-discord-youtube-*` рядом с `AutoSwitch.exe`.

---

## Как это работает

```text
┌──────────────────────┐        трафик YouTube / Telegram        ┌─────────────┐
│ Браузер / Telegram / │ ──────────────────────────────────────► │   zapret    │ ──► Интернет
│      TgWsProxy       │                                         │ winws(2).exe│
└──────────┬───────────┘                                         └──────▲──────┘
           │ ошибки/media-сегменты                                   │ какая стратегия
           ▼                                                         │ запущена
┌──────────────────────┐   127.0.0.1:8787    ┌───────────────────────┴───────────────┐
│ AutoSwitch Reporter  │ ──────────────────► │              AutoSwitch               │
│ (расширение Chrome/  │   FAIL / OK / IDLE  │  • пробы YouTube и Telegram           │
│  Edge, необязательно)│                     │  • рейтинг стратегий × disorder       │
└──────────────────────┘                     │  • автопереключение и cooldown        │
                                             │  • синхронизация TgWsProxy → zapret   │
                                             └───────────────────┬───────────────────┘
                                                                 │
                                             YouTube generate_204, googlevideo,
                                             kws1/kws2.<домен TgWsProxy>
                                             (параллельные HTTPS-пробы curl)
```

1. **Находит zapret.** AutoSwitch лежит в отдельной папке (например, `C:\dpi` или
   `C:\Program Files\AutoSwitch`), а zapret — в подпапке `zapret-discord-youtube-*`.
   При `zapretDir: "auto"` выбирается свежайшая версия. Обновился zapret (появилась новая
   папка) — AutoSwitch сам начнёт использовать её.
2. **Запускает winws.** AutoSwitch разбирает `.bat`-файлы стратегий (`general*.bat`) и
   запускает `winws.exe` (zapret 1.x) или `winws2.exe` (zapret 2.x) с нужными аргументами,
   включая Lua-инициализацию и переменные вроде `%YoutubeWSOptions%`.
3. **Постоянно проверяет связь.** В несколько потоков (через `curl.exe`) опрашивает:
   - `https://www.youtube.com/generate_204` — веб-канал YouTube;
   - `https://redirector.googlevideo.com/generate_204` — видео-канал GoogleVideo
     (именно он чаще отваливается с `ERR_CONNECTION_RESET` / `403` / таймаутом);
   - `https://kws1.<домен>/` и `https://kws2.<домен>/` из настроек TgWsProxy (если он есть);
   - `1.1.1.1:443` — базовую проверку «интернет вообще есть».
4. **Слушает реальные ошибки браузера** (если установлено расширение). Расширение следит
   за запросами `googlevideo.com/videoplayback` на активной вкладке YouTube и шлёт на
   `127.0.0.1:8787` события `FAIL` / `OK` / `IDLE`. AutoSwitch не верит одиночному сбою:
   нужны подтверждение и пауза после переключения (антидребезг).
5. **Переключает стратегию.** Если YouTube-каналы падают или задержка стабильно выше
   порога, AutoSwitch мягко перезапускает `winws` со следующей лучшей стратегией.
   «Лучшая» считается по накопленному рейтингу в `AutoSwitch.stats.json`.
6. **Запоминает победителя.** Для каждой пары «стратегия × вариация `multidisorder`»
   ведётся счёт стабильности. Стратегия, проработавшая `stickyMinutes` (10 минут),
   не дёргается из-за медленных проб; упавшая — уходит в `cooldownMinutes` (5 минут),
   чтобы не было пинг-понга. При равном рейтинге выбирается более проверенная и давно
   не использованная.
7. **Подсаживает домены в zapret.** При старте (и периодически) AutoSwitch добавляет
   ручные домены `extraDomains` и CF-домены из `config.json` TgWsProxy в
   `lists\list-general-user.txt`. `winws` читает этот файл как `--hostlist`, поэтому
   поддомены (`kws1…`, `kws203…`) учитываются автоматически. Оригинальные файлы zapret
   не меняются, а после обновления zapret домены добавляются заново.
8. **Работает в трее.** Иконка **DPI** в области уведомлений: живой лог, ручное переключение,
   сброс рейтинга, тюнинг браузера, галочки Telegram-автодоменов и автозапуска.

Подробнее про рейтинг и защиту от дребезга — в разделе
[«Когда AutoSwitch переключает стратегию»](#когда-autoswitch-переключает-стратегию).

---

## Автозапуск с Windows

Автозапуск включается и выключается **галочкой в меню трея**:

1. Нажмите правой кнопкой по значку **DPI** в трее.
2. Нажмите **«Автозапуск с Windows (при входе в систему)»** — галочка появится.
3. Чтобы выключить — нажмите ещё раз (галочка исчезнет).

Как это устроено: создаётся задача **`AutoSwitch`** в Планировщике задач Windows с запуском
при входе в систему, с максимальными правами и в интерактивном режиме. При входе в Windows
AutoSwitch стартует сразу в трее, **без чёрных окон и без повторного запроса UAC** (права
выданы задаче заранее). Если Планировщик недоступен, AutoSwitch создаёт ярлык в папке
автозагрузки (тогда Windows при входе может попросить подтверждение UAC).

То же самое из командной строки (от администратора):

```powershell
AutoSwitch.exe -InstallAutostart    # включить автозапуск
AutoSwitch.exe -UninstallAutostart  # выключить автозапуск
```

При установке через `AutoSwitch-Setup-*.exe` автозапуск можно сразу включить галочкой
в установщике (она отмечена по умолчанию). При удалении AutoSwitch задача автозапуска
удаляется автоматически.

---

## Расширение браузера — пошагово (для чайников)

Полная инструкция с картинками-подсказками и разбором ошибок: **[EXTENSION-INSTALL.md](EXTENSION-INSTALL.md)**.

Если коротко, для Chrome (для Edge — то же самое, но `edge://extensions`):

1. Откройте Chrome.
2. В адресной строке введите `chrome://extensions` и нажмите **Enter**.
3. В правом верхнем углу включите переключатель **«Режим разработчика»**.
4. В левом верхнем углу нажмите **«Загрузить распакованное»**.
5. Откройте папку с AutoSwitch (обычно `C:\Program Files\AutoSwitch`), внутри неё
   выберите папку **`autoswitch-extension`** и нажмите **«Выбрать папку»**.
   Нужно выбрать именно папку `autoswitch-extension` (внутри неё лежит `manifest.json`),
   а не архив и не саму папку AutoSwitch.
6. Готово: в списке появится **AutoSwitch Reporter**. Откройте YouTube и включите видео.

Расширение **необязательное** — без него AutoSwitch тоже работает, но только по
HTTPS-пробам. С расширением он видит реальные обрывы воспроизведения и точнее переключает
стратегию. Если обновили файлы AutoSwitch — на странице расширений нажмите значок
«Обновить» (круговая стрелка) на карточке AutoSwitch Reporter.

---

## Что проверяет AutoSwitch

| Цель | Адрес | Условие «дошло» |
|---|---|---|
| YouTube (веб) | `https://www.youtube.com/generate_204` | HTTP 204 |
| YouTube (видео) | `https://redirector.googlevideo.com/generate_204` | HTTP 204 |
| Telegram/TgWsProxy | `https://kws1.<домен>/`, `https://kws2.<домен>/` | любой HTTP-ответ (404 — норма) |
| Интернет | TCP `1.1.1.1:443` | соединение установлено |

Telegram-цели появляются автоматически, если `telegramAuto: true` и найден
`%APPDATA%\TgWsProxy\config.json` с доменом. Apex-домен (например, `example.dpdns.org`)
у CfProxy обычно не имеет A-записи — это нормально, поэтому проверяются именно `kws1`/`kws2`.

---

## Когда AutoSwitch переключает стратегию

- **YouTube-пробы падают** `failSwitchCount` раз подряд (по умолчанию 3) → переключение.
- **Задержка выше `slowThresholdMs`** `slowSwitchCount` раз подряд (4) → переключение,
  **но** не трогает стратегию, которая уже проработала `stickyMinutes` (10 минут), и не
  переключает по медленным пробам, пока расширение присылает свежий `OK`
  (`browserOkFreshSec`, 6 с).
- **Расширение сообщает о реальных ошибках потока:**
  - 2 ошибки подряд в пределах `browserFailWindowSec` (5 с) → быстрый свитч;
  - 1 ошибка и `browserStallConfirmSec` (8 с) без успешных сегментов → поток завис, свитч;
  - одиночный `FAIL` (оборванный seek, старый запрос) стратегию **не** переключает;
  - первые `browserStabilizeSec` (15 с) после любого свитча ошибки браузера игнорируются —
  старые соединения рвутся при перезапуске `winws`, и раньше это вызывало цепочку свитчей.
- **Telegram-канал** (все `kws`-хосты) недоступен, а YouTube жив → переключение только если
  `telegramSwitch: true` (по умолчанию **false**, чтобы не трогать рабочий YouTube).
- После переключения — `graceCycles` (2) цикла без штрафов, связь должна устаканиться.
- Упавшая стратегия уходит в `cooldownMinutes` (5 минут): к ней не возвращаемся, пока есть
  другие варианты.
- **Вариации `disorder`:** AutoSwitch подменяет позицию `multidisorder` в аргументах
  стратегии вариантами из `disorderVariants` и добавляет вариант «без подмены» (оригинал
  `.bat`). Рейтинг ведётся по паре «стратегия × вариант», так что для вашей сети может
  победить любая комбинация.
- Если `winws` падает 3 раза подряд на стратегии — AutoSwitch переходит к следующей, а не
  зацикливается.

---

## Меню в трее

Правый клик по значку **DPI**:

| Пункт | Что делает |
|---|---|
| `Текущая: <стратегия>` | показывает активную стратегию (не кликается) |
| `Открыть лог-файл (история)` | открывает `AutoSwitch.log` в Блокноте |
| `Открыть живую консоль` | отдельное окно с логом в реальном времени (можно закрыть) |
| `Сменить стратегию вручную` | переключает на следующую лучшую стратегию |
| `Telegram (TgWsProxy): авто-домены в zapret` | галочка: авто-подхват CF-доменов из TgWsProxy |
| `Автозапуск с Windows (при входе в систему)` | галочка: включить/выключить автозапуск |
| `Сбросить рейтинг (новая сеть/комп)` | сбрасывает `AutoSwitch.stats.json` (с двойным подтверждением и резервной копией) |
| `Проверить/оптимизировать браузер` | проверяет и применяет политики Chrome/Edge: QUIC off, DoH on |
| `Откатить настройки браузера` | убирает применённые политики QUIC/DoH |
| `Открыть страницы расширений` | открывает `chrome://extensions` и `edge://extensions` |
| `Выйти` | останавливает `winws` и закрывает AutoSwitch |

Двойной клик по значку **DPI** открывает живую консоль.

---

## Конфиг

Файл `AutoSwitch.config.json` лежит рядом с `AutoSwitch.ps1` (установщик кладёт его в папку
установки). При отсутствии ключей берутся значения по умолчанию.

| Ключ | Смысл | По умолчанию |
|---|---|---|
| `zapretDir` | папка zapret: `"auto"`, имя подпапки или полный путь | `"auto"` |
| `probeIntervalSec` | как часто проверять связь, сек | `2` |
| `slowThresholdMs` | порог «медленно», мс | `1500` (в коде `1200`) |
| `failSwitchCount` | падений подряд до переключения | `3` |
| `slowSwitchCount` | «медленных» проб подряд до переключения | `4` |
| `graceCycles` | циклов без штрафов после переключения | `2` |
| `stickyMinutes` | сколько минут стратегия не меняется из-за задержки | `10` |
| `cooldownMinutes` | кулдаун для упавшей стратегии, мин (`0` = выкл) | `5` |
| `browserListen` | слушать расширение на `127.0.0.1:browserPort` | `true` |
| `browserPort` | порт приёмника расширения | `8787` |
| `browserFailConfirm` | сколько ошибок потока нужно для быстрого свитча | `2` |
| `browserFailWindowSec` | окно подтверждения ошибок, сек | `5` |
| `browserStallConfirmSec` | сколько секунд без `OK` после ошибки считать зависанием (`0` = выкл) | `8` |
| `browserStabilizeSec` | пауза для ошибок браузера после свитча, сек | `15` |
| `browserOkFreshSec` | сколько секунд `OK` браузера считается свежим, сек | `6` |
| `startStrategy` | имя `.bat` для старта (пусто = первый/лучший) | `""` |
| `autoRanking` | вести рейтинг и выбирать лучшую стратегию | `true` |
| `benchmark` | прогнать все стратегии при старте и выбрать лучшую | `false` |
| `benchmarkSeconds` | секунд на стратегию в бенчмарке | `6` |
| `probeTimeoutMs` | таймаут одной пробы, мс | `2000` |
| `autoSwitch` | главный выключатель автопереключения | `true` |
| `injectDomains` | добавлять домены (ручные + TgWsProxy) в `list-general-user.txt` | `true` |
| `telegramProbe` | проверять Telegram-канал (`kws1/kws2`), только информация | `true` |
| `telegramSwitch` | переключать стратегию из-за Telegram | `false` |
| `telegramAuto` | авто-брать CF-домены из `config.json` TgWsProxy | `true` |
| `tgwsConfigPath` | путь к `config.json` TgWsProxy (пусто = `%APPDATA%\TgWsProxy\config.json`) | `""` |
| `tgwsSyncSec` | как часто перечитывать конфиг TgWsProxy, сек | `30` |
| `disorderVariants` | варианты подмены `multidisorder` | 4 варианта |
| `extraDomains` | ручные домены для zapret (в дополнение к авто из TgWsProxy) | `[]` |
| `strategyPool` | набор стратегий (пусто = все `general*.bat`) | 16 стратегий |

Флаги командной строки: `-Tray`, `-Console`, `-Benchmark`, `-InstallAutostart`,
`-UninstallAutostart`, `-ZapretDir "<путь>"`, `-StartStrategy "<файл.bat>"`,
`-IntervalSec N`, `-SlowMs N`.

> Для публичного релиза `extraDomains` по умолчанию пуст: личные домены каждый добавляет сам.
> Домены TgWsProxy подхватываются автоматически при `telegramAuto: true`.

---

## Telegram и TgWsProxy

AutoSwitch умеет автоматически обслуживать связку Telegram + TgWsProxy
([Flowseal/tg-ws-proxy](https://github.com/Flowseal/tg-ws-proxy)):

- читает `%APPDATA%\TgWsProxy\config.json` (или путь из `tgwsConfigPath`);
- берёт домены из `cfproxy_user_domain` и `cfproxy_worker_domain` (если CF-worker включён);
- добавляет их в `lists\list-general-user.txt` zapret — переживает обновления и TgWsProxy,
  и zapret;
- проверяет реальные хосты `kws1.<домен>` и `kws2.<домен>` (любой HTTP-ответ = дошло);
- перечитывает конфиг раз в `tgwsSyncSec` секунд, смена домена подхватывается сама;
- в логе пишет строку вида
  `TgWsProxy: домены [example.dpdns.org] | в zapret: [...] | порт ... | H2=... | TLS CF=...`.

Галочка **«Telegram (TgWsProxy): авто-домены в zapret»** в меню трея включает/выключает
авто-режим (сохраняется в `telegramAuto`). Если выключить, уже добавленные строки в
`list-general-user.txt` остаются; AutoSwitch перестаёт их обновлять и проверять.

**Если `kws1/kws2` отвечают, а видео в Telegram всё равно не грузится** — проблема обычно
не в zapret, а в самом TgWsProxy/Cloudflare. Что проверить:

1. Обновите TgWsProxy до актуальной версии.
2. В настройках TgWsProxy попробуйте выключить «Мультиплексирование медиа (HTTP/2)»
   (`h2: false`).
3. Если не помогло — «Выключить TLS для CF-прокси и CF-worker» (`no_secure: true`).
4. Для аккаунтов без Telegram Premium в `DC → IP` оставьте только `4:149.154.167.220`.
5. В Cloudflare для CfProxy: A-записи `kws1…kws5`, `kws203` — **Proxied**; SSL/TLS —
   **Flexible**; WebSockets — **ON**; не включайте Under Attack.
6. Смотрите `%APPDATA%\TgWsProxy\proxy.log` (например, `HTTP 404` на H2 `/api`,
   `WS pool unavailable`) и лог Telegram Desktop.

---

## Установка вручную (без установщика)

1. Скачайте **zapret-discord-youtube** ([релизы Flowseal](https://github.com/Flowseal/zapret-discord-youtube/releases)),
   распакуйте в папку, например `C:\dpi\zapret-discord-youtube-2.0.0`.
2. Скачайте `AutoSwitch-v<версия>.zip` со страницы
   [Releases](https://github.com/modesthatred/zepret-dpi-switcher-skyslamp/releases/latest)
   и распакуйте **в ту же папку** `C:\dpi` (рядом с папкой zapret). Внутри должны лежать
   `AutoSwitch.exe`, `AutoSwitch.ps1`, `AutoSwitch.config.json` и папка `autoswitch-extension`.
3. Запустите `AutoSwitch.exe` (лучше — от имени администратора; exe сам попросит права).
   Появится значок **DPI** в трее.
4. При желании включите автозапуск галочкой в меню трея (см. выше).
5. Установите расширение по инструкции [EXTENSION-INSTALL.md](EXTENSION-INSTALL.md).

Без `AutoSwitch.exe` можно запускать `AutoSwitch-Tray.vbs` (трей) или `AutoSwitch-Console.bat`
(консоль с логом). Подробности — в [INSTALL.md](INSTALL.md).

---

## Логи и решение проблем

- **Лог:** `AutoSwitch.log` рядом с AutoSwitch (в `C:\Program Files\AutoSwitch` или `C:\dpi`).
  Текущий лог живёт 12 часов, затем архивируется в `logs\AutoSwitch-ГГГГММДД-ЧЧММСС.log`;
  архивы старше 7 дней удаляются.
- **Рейтинг:** `AutoSwitch.stats.json` рядом с AutoSwitch. Сброс — в меню трея
  («Сбросить рейтинг»), старый файл сохраняется как `AutoSwitch.stats.backup-*.json`.
- **Не видно значок в трее:** нажмите `^` возле часов; проверьте, что `AutoSwitch.exe`
  запущен (Диспетчер задач → `AutoSwitch.exe` или `powershell.exe` с `AutoSwitch.ps1`).
- **«Не найдена папка zapret»:** положите папку `zapret-discord-youtube-*` рядом с
  `AutoSwitch.exe` или укажите путь в `zapretDir`.
- **Расширение не влияет на переключения:** проверьте, что `browserListen: true`, порт 8787
  не занят, расширение включено и обновлено; в логе должны быть строки
  `Приёмник браузера: http://127.0.0.1:8787/` и `БРАУЗЕР: ...` при ошибках/восстановлении.
- **Установщик не смог скачать zapret:** проверьте интернет/доступ к GitHub, затем скачайте
  zapret вручную и положите папку `zapret-discord-youtube-*` в папку установки.
- **Telegram-видео виснет:** см. [Telegram и TgWsProxy](#telegram-и-tgwsproxy).

---

## Сборка из исходников

Требования: Windows 10/11 x64, .NET SDK 7+ (для лаунчера), Inno Setup 6/7 (для установщика,
опционально).

```powershell
# 1. Лаунчер AutoSwitch.exe (C#, .NET, self-contained, ~10 МБ)
cd launcher
dotnet publish -c Release -r win-x64 --self-contained true -p:PublishSingleFile=true -o publish
copy publish\AutoSwitch.exe ..\AutoSwitch.exe

# 2. Портативный zip + автоустановщик в dist\
cd ..
powershell -ExecutionPolicy Bypass -File AutoSwitch-MakePackage.ps1 -Installer
```

Если `ISCC.exe` не найден в стандартных путях, передайте его явно:

```powershell
powershell -ExecutionPolicy Bypass -File AutoSwitch-MakePackage.ps1 -Installer -Iscc "C:\Program Files (x86)\Inno Setup 6\ISCC.exe"
```

`AutoSwitch.exe` — тонкий лаунчер: он запускает `AutoSwitch.ps1` без окна и с одним
запросом прав администратора. Основная логика — в `AutoSwitch.ps1`.

Структура репозитория:

```text
AutoSwitch.ps1              основная логика (PowerShell 5.1)
AutoSwitch.config.json      конфиг по умолчанию
AutoSwitch.exe              лаунчер (собран из launcher\)
launcher\                   исходники лаунчера C#
autoswitch-extension\       расширение Chrome/Edge (Manifest V3)
installer\                  Inno Setup скрипт, автоскачивание zapret, очистка при удалении
AutoSwitch-MakePackage.ps1  сборка zip и установщика
README.md, INSTALL.md, EXTENSION-INSTALL.md, CHANGELOG.md, AutoSwitch-ROADMAP.md
```

---

## Лицензия и благодарности

- Лицензия: [MIT](LICENSE).
- [zapret](https://github.com/bol-van/zapret) — bol-van и сообщество.
- [zapret-discord-youtube](https://github.com/Flowseal/zapret-discord-youtube) — Flowseal
  (сборка zapret для Windows и стратегии).
- [tg-ws-proxy](https://github.com/Flowseal/tg-ws-proxy) — Flowseal (TgWsProxy).
- Проект не связан с YouTube, Telegram, Google, Cloudflare и авторами zapret.
