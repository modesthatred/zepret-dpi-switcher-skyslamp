using System;
using System.Diagnostics;
using System.IO;
using System.Linq;

namespace AutoSwitch.Launcher
{
    // Маленький нативный лаунчер вместо цепочки vbs -> cmd -> powershell -> UAC -> powershell.
    // Манифест (app.manifest) сам просит права администратора один раз при запуске этого exe,
    // поэтому дочерний powershell.exe наследует повышенный токен и больше никаких
    // дополнительных окон/запросов UAC не возникает.
    internal static class Program
    {
        [STAThread]
        private static int Main(string[] args)
        {
            try
            {
                string exeDir = AppContext.BaseDirectory;
                string scriptPath = Path.Combine(exeDir, "AutoSwitch.ps1");
                if (!File.Exists(scriptPath))
                {
                    MessageBoxShim.Show(
                        $"Не найден AutoSwitch.ps1 рядом с AutoSwitch.exe:\n{scriptPath}\n\n" +
                        "Убедись, что AutoSwitch.exe лежит в той же папке, что и AutoSwitch.ps1.",
                        "AutoSwitch");
                    return 1;
                }

                bool console = args.Any(a => string.Equals(a, "-Console", StringComparison.OrdinalIgnoreCase));
                bool waitForExit = args.Any(a => a.StartsWith("-Install", StringComparison.OrdinalIgnoreCase)
                                               || a.StartsWith("-Uninstall", StringComparison.OrdinalIgnoreCase));

                var psArgs = new System.Collections.Generic.List<string>
                {
                    "-NoProfile",
                    "-ExecutionPolicy", "Bypass",
                };
                if (!console) psArgs.AddRange(new[] { "-WindowStyle", "Hidden" });
                psArgs.AddRange(new[] { "-File", Quote(scriptPath) });

                // если явных аргументов нет — запускаем трей-режим по умолчанию
                if (args.Length == 0)
                {
                    psArgs.Add("-Tray");
                }
                else
                {
                    foreach (var a in args) psArgs.Add(a);
                }

                var psi = new ProcessStartInfo
                {
                    FileName = "powershell.exe",
                    Arguments = string.Join(' ', psArgs),
                    WorkingDirectory = exeDir,
                    UseShellExecute = false,
                    CreateNoWindow = !console,
                    WindowStyle = console ? ProcessWindowStyle.Normal : ProcessWindowStyle.Hidden,
                };

                using var proc = Process.Start(psi);
                if (waitForExit && proc != null)
                {
                    // для -InstallAutostart/-UninstallAutostart ждём результат и показываем его пользователю
                    proc.WaitForExit();
                }
                return 0;
            }
            catch (Exception ex)
            {
                MessageBoxShim.Show("Не удалось запустить AutoSwitch:\n" + ex.Message, "AutoSwitch");
                return 1;
            }
        }

        private static string Quote(string s) => "\"" + s + "\"";
    }

    // Простейшая обёртка над MessageBox без зависимости от System.Windows.Forms /
    // WPF (чтобы билд оставался маленьким и без лишних рантаймов).
    internal static class MessageBoxShim
    {
        [System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)]
        private static extern int MessageBoxW(IntPtr hWnd, string text, string caption, uint type);

        public static void Show(string text, string caption) => MessageBoxW(IntPtr.Zero, text, caption, 0x10 /*MB_ICONERROR*/);
    }
}
