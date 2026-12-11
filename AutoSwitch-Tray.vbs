' AutoSwitch-Tray.vbs — запуск AutoSwitch скрыто (трей), без окна консоли.
' Двойной клик = запустить/перезапустить в трее.
Set sh = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")
dir = fso.GetParentFolderName(WScript.ScriptFullName)
cmd = "powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File """ & dir & "\AutoSwitch.ps1"" -Tray"
sh.Run cmd, 0, False