' AutoSwitch-Tray.vbs — запуск AutoSwitch скрыто (трей), без окна консоли.
' Двойной клик = запустить/перезапустить в трее.
' Оставлен для совместимости/диагностики; рекомендуемый способ запуска —
' AutoSwitch.exe (один UAC-запрос, без цепочки vbs->cmd->powershell).
Set sh = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")
dir = fso.GetParentFolderName(WScript.ScriptFullName)
exePath = dir & "\AutoSwitch.exe"
If fso.FileExists(exePath) Then
    sh.Run """" & exePath & """", 0, False
Else
    cmd = "powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File """ & dir & "\AutoSwitch.ps1"" -Tray"
    sh.Run cmd, 0, False
End If
