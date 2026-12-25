using System;
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Threading;
using System.Windows.Forms;

internal static class TaskFlowLauncher
{
    private static string LogPath;
    private static void Log(string text) {
        File.AppendAllText(LogPath, DateTime.Now.ToString("s") + " " + text + Environment.NewLine);
    }
    private static void OpenPage(string url) {
        Log("Opening browser: " + url);
        Process.Start(new ProcessStartInfo(url) { UseShellExecute = true });
    }
    private static bool Ready(string url)
    {
        try {
            var request = (HttpWebRequest)WebRequest.Create(url + "api/health");
            request.Timeout = 2000;
            request.Proxy = null;
            using (var response = request.GetResponse())
            using (var reader = new StreamReader(response.GetResponseStream())) {
                return reader.ReadToEnd().Contains("\"database\":\"UP\"");
            }
        } catch { return false; }
    }

    [STAThread]
    private static void Main(string[] args)
    {
        var root = AppDomain.CurrentDomain.BaseDirectory;
        var url = "http://127.0.0.1:8082/";
        LogPath = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "TaskFlowDemo", "launcher.log");
        Directory.CreateDirectory(Path.GetDirectoryName(LogPath));
        try {
            Log("Launcher started.");
            Application.EnableVisualStyles();
            using (var mutex = new Mutex(false, "Local\\TaskFlowDemoLauncher")) {
                if (!mutex.WaitOne(0)) throw new Exception("TaskFlow is already starting. Please wait.");
                try {
                    bool check = Array.IndexOf(args, "--check") >= 0;
                    bool stop = Array.IndexOf(args, "--stop") >= 0;
                    if (stop) {
                        using (var p = Process.Start(new ProcessStartInfo("powershell.exe", "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File \"" + Path.Combine(root, "deployment", "Stop-Local.ps1") + "\"") { UseShellExecute = false, CreateNoWindow = true })) {
                            p.WaitForExit(); Environment.ExitCode = p.ExitCode; return;
                        }
                    }
                    using (var form = new Form { Text = "TaskFlow", Width = 480, Height = 210, StartPosition = FormStartPosition.CenterScreen, FormBorderStyle = FormBorderStyle.FixedDialog, MaximizeBox = false }) {
                    var label = new Label { Text = "Starting local services...", Left = 24, Top = 22, Width = 420, Height = 44 };
                    var link = new LinkLabel { Text = url, Left = 24, Top = 70, Width = 410 };
                    var open = new Button { Text = "Open TaskFlow", Left = 24, Top = 110, Width = 180, Enabled = false };
                    link.LinkClicked += (s, e) => { try { OpenPage(url); } catch(Exception ex) { MessageBox.Show(ex.Message); } };
                    open.Click += (s, e) => { try { OpenPage(url); } catch(Exception ex) { MessageBox.Show(ex.Message); } };
                    form.Controls.Add(label); form.Controls.Add(link); form.Controls.Add(open);
                    if (!check) { form.Show(); Application.DoEvents(); }
                    if (!Ready(url)) {
                        var script = Path.Combine(root, "deployment", "Start-Local.ps1");
                        if (!File.Exists(script)) throw new Exception("Keep this EXE in the TaskFlow project folder.");
                        var start = new ProcessStartInfo("powershell.exe", "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File \"" + script + "\"");
                        start.UseShellExecute = false;
                        start.CreateNoWindow = true;
                        start.WorkingDirectory = root;
                        using (var process = Process.Start(start)) {
                            var deadline = DateTime.UtcNow.AddMinutes(2);
                            while (!process.WaitForExit(100)) {
                                if (!check) Application.DoEvents();
                                if (DateTime.UtcNow > deadline) throw new Exception("Startup is taking longer than expected. Check local service logs.");
                            }
                            if (process.ExitCode != 0) throw new Exception("Startup failed. Check %LOCALAPPDATA%\\TaskFlowDemo logs and run deployment\\Start-Local.ps1 for details.");
                        }
                    }
                    if (!Ready(url)) throw new Exception("The backend database is not ready.");
                    Log("Service ready.");
                    label.Text = "TaskFlow is ready. Closing this window keeps services running.";
                    open.Enabled = true;
                    // Check-only mode verifies startup without opening a browser.
                    if (!check) {
                        try { OpenPage(url); } catch(Exception ex) { Log(ex.ToString()); label.Text = "Ready. Open the address below in your browser."; }
                        Application.Run(form);
                    }
                    }
                } finally { mutex.ReleaseMutex(); }
            }
        } catch (Exception error) {
            Log(error.ToString());
            if (Array.IndexOf(args, "--check") < 0)
                MessageBox.Show(error.Message, "TaskFlow", MessageBoxButtons.OK, MessageBoxIcon.Error);
            Environment.ExitCode = 1;
        }
    }
}
