# Установка AutoSwitch (DPI Switcher)

Есть два способа: **автоустановщик** (рекомендуется) и **ручная установка** из zip.
Полное описание возможностей — в [README.md](README.md), установка расширения — в
[EXTENSION-INSTALL.md](EXTENSION-INSTALL.md).

---

## Вариант 1. Автоустановщик (рекомендуется)

1. Откройте [Releases](https://github.com/modesthatred/zepret-dpi-switcher-skyslamp/releases/latest)
   и скачайте **`AutoSwitch-Setup-v<версия>.exe`**.
2. Запустите файл. Если SmartScreen предупреждает о неизвестном издателе:
   **Подробнее → Выполнить в любом случае** (файл не подписан сертификатом, это нормально
   для открытого проекта).
3. В окне установки:
   - папку можно оставить по умолчанию (`C:\Program Files\AutoSwitch`);
   - галочка **«Запускать AutoSwitch при входе в Windows»** уже стоит — оставьте, если
     хотите автозапуск (потом её всегда можно переключить в меню трея);
   - **«Создать ярлык на рабочем столе»** — по желанию.
4. Нажмите **Установить**. Установщик:
   - скопирует AutoSwitch, расширение, конфиг и документацию;
   - скачает и распакует последний **zapret-discord-youtube** с GitHub;
   - создаст задачу автозапуска (если галочка стоит), ярлыки и деинсталлятор.
5. В конце нажмите **«Запустить DPI Switcher сейчас»**. Подтвердите UAC (нужен для WinDivert).
   В трее появится синий значок **DPI**.
6. Установите расширение браузера по шагам из [EXTENSION-INSTALL.md](EXTENSION-INSTALL.md)
   (необязательно, но рекомендуется).

**Удаление:** «Параметры → Приложения → Установленные приложения → AutoSwitch (DPI Switcher) →
Удалить» (или ярлык «Удалить AutoSwitch» в меню Пуск). Деинсталлятор остановит AutoSwitch и
`winws`, уберёт автозапуск, скачанный zapret, логи и рейтинг.

---

## Вариант 2. Ручная установка (портативный zip)

1. Скачайте **zapret-discord-youtube** со страницы
   [Flowseal/zapret-discord-youtube/releases](https://github.com/Flowseal/zapret-discord-youtube/releases)
   (файл `zapret-discord-youtube-<версия>.zip`) и распакуйте, например, в
   `C:\dpi\zapret-discord-youtube-2.0.0`.
2. Скачайте **`AutoSwitch-v<версия>.zip`** из
   [Releases](https://github.com/modesthatred/zepret-dpi-switcher-skyslamp/releases/latest)
   и распакуйте **в ту же папку** `C:\dpi`. Должно получиться:

   ```text
   C:\dpi\AutoSwitch.exe
   C:\dpi\AutoSwitch.ps1
   C:\dpi\AutoSwitch.config.json
   C:\dpi\autoswitch-extension\
   C:\dpi\zapret-discord-youtube-2.0.0\bin\winws2.exe
   ```

   Если версия zapret другая — не страшно: при `zapretDir: "auto"` AutoSwitch сам найдёт
   свежайшую папку `zapret-discord-youtube-*` рядом с собой.
3. Запустите `AutoSwitch.exe`. Он сам запросит права администратора (они нужны для WinDivert)
   и свернётся в трей со значком **DPI**. Окна консоли не будет.
4. Автозапуск: правый клик по значку **DPI** → **«Автозапуск с Windows (при входе в систему)»**.
   Галочка появится — готово. Выключить — нажать ещё раз.
5. Расширение браузера — по инструкции [EXTENSION-INSTALL.md](EXTENSION-INSTALL.md).

### Если `AutoSwitch.exe` отсутствует или не запускается

- `AutoSwitch-Tray.vbs` — запуск в трей без exe (через `powershell.exe`, запросит UAC).
- `AutoSwitch-Console.bat` — запуск с видимым окном и живым логом (для отладки).
- Флаги: `AutoSwitch.exe -InstallAutostart`, `-UninstallAutostart`, `-Console`, `-Benchmark`,
  `-ZapretDir "<путь>"`, `-StartStrategy "<файл.bat>"`.

---

## Автозапуск: как это работает

- Включение/выключение — галочка **«Автозапуск с Windows (при входе в систему)»** в меню трея.
- Создаётся задача **`AutoSwitch`** в Планировщике задач: запуск при входе в систему, скрыто,
  с правами администратора (поэтому при входе в Windows нет повторного запроса UAC).
- Если Планировщик недоступен, создаётся ярлык `AutoSwitch.lnk` в папке автозагрузки
  (в этом случае Windows может запросить UAC при входе).
- Ручные команды: `AutoSwitch.exe -InstallAutostart` и `AutoSwitch.exe -UninstallAutostart`.
- При удалении через установщик задача автозапуска удаляется.

---

## Если что-то не работает

- **«Не найдена папка zapret»** — положите папку `zapret-discord-youtube-*` рядом с
  `AutoSwitch.exe` или пропишите полный путь в `zapretDir` в `AutoSwitch.config.json`.
- **Значок не виден** — нажмите `^` возле часов на панели задач.
- **Не скачался zapret в установщике** — проверьте интернет/доступ к GitHub и поставьте
  zapret вручную (вариант 2), затем запустите `AutoSwitch.exe`.
- **Лог:** `AutoSwitch.log` в папке AutoSwitch.
