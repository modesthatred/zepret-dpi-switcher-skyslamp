# Установка AutoSwitch на новый компьютер

## Шаг 1. zapret
Скачай и распакуй zapret (discord-youtube сборку) с официального источника:
https://github.com/bol-van/zapret (или готовую сборку `zapret-discord-youtube`,
например с её релизов) — куда угодно, например `C:\dpi\zapret-discord-youtube-2.0.0`.

Важно: AutoSwitch сам находит эту папку автоматически (`zapretDir: auto`) — просто
положи её **рядом** с AutoSwitch (см. шаг 2), не внутри неё.

## Шаг 2. AutoSwitch
1. Создай папку, например `C:\dpi` (если её ещё нет).
2. Распакуй `AutoSwitch-v<версия>.zip` прямо в эту папку — чтобы рядом лежали:
   ```
   C:\dpi\AutoSwitch.ps1
   C:\dpi\AutoSwitch.exe
   C:\dpi\autoswitch-extension\
   C:\dpi\zapret-discord-youtube-2.0.0\   <- из шага 1
   ```
3. Запусти `AutoSwitch.exe` (двойной клик) — появится иконка в трее «DPI».
   При первом запуске Windows попросит права администратора один раз (это
   нормально, winws/winws2 требует их для драйвера WinDivert).
   Если `AutoSwitch.exe` не входил в архив (старая сборка пакета) — используй
   `AutoSwitch-Tray.vbs` вместо него.

## Шаг 3. (опционально) автозапуск с Windows
Один раз от администратора:
```
AutoSwitch.exe -InstallAutostart
```
Убрать автозапуск:
```
AutoSwitch.exe -UninstallAutostart
```

## Шаг 4. (опционально) расширение браузера
Для точного определения реальных обрывов потока (не только по пробам):
1. `chrome://extensions` (или `edge://extensions`) → включить «Режим разработчика».
2. «Загрузить распакованное» → выбрать папку `autoswitch-extension` рядом с AutoSwitch.

## Важно про рейтинг стратегий
Архив **не содержит** `AutoSwitch.stats.json` — это обучение под конкретную сеть/провайдера.
На новом компьютере/сети AutoSwitch начнёт учиться заново с нуля (это нормально, и
правильно — старый рейтинг был подобран под другую сеть). Если всё же перенёс файл
`AutoSwitch.stats.json` со старого компа и хочешь сбросить его — в трее есть кнопка
«Сбросить рейтинг (новая сеть/комп)».

## Как собрать пакет для переноса (для себя же, на будущее)
На компьютере с рабочей версией AutoSwitch:
```
powershell -ExecutionPolicy Bypass -File AutoSwitch-MakePackage.ps1
```
Появится `dist\AutoSwitch-v<версия>.zip` — его и переносить на новый комп (шаг 2 выше).
