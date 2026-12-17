// MCS kiosk browser: WebView2 (Edge engine) window that only opens allowed hosts.
// Settings: kiosk.ini beside this exe (Browser* keys). Build: csc /target:winexe /r:Microsoft.Web.WebView2.Core.dll /r:Microsoft.Web.WebView2.WinForms.dll
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text.RegularExpressions;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.WinForms;

static class MCSBrowserApp
{
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int cmd);

    static string LogPath;

    internal static void Log(string m)
    {
        string line = DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + "  " + m + Environment.NewLine;
        try { File.AppendAllText(LogPath, line); }
        catch { try { LogPath = Path.Combine(Path.GetTempPath(), "MCSBrowser.log"); File.AppendAllText(LogPath, line); } catch { } }
    }

    internal static void Fail(string what, Exception ex)
    {
        Log("FAILED " + what + ": " + ex);
        MessageBox.Show(what + ":\n\n" + ex.Message + "\n\nLog: " + LogPath, "MCS kiosk browser", MessageBoxButtons.OK, MessageBoxIcon.Error);
    }

    [STAThread]
    static void Main()
    {
        string dir = AppDomain.CurrentDomain.BaseDirectory;
        // Log beside the exe if writable (portable copy), else in the user's own folder (kiosk: C:\MCS-Kiosk is read-only)
        LogPath = Path.Combine(dir, "MCSBrowser.log");
        try { File.AppendAllText(LogPath, ""); }
        catch
        {
            string ud = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "MCSBrowser");
            try { Directory.CreateDirectory(ud); } catch { }
            LogPath = Path.Combine(ud, "MCSBrowser.log");
        }
        // Handlers first, before anything touches the WebView2 DLLs
        Application.SetUnhandledExceptionMode(UnhandledExceptionMode.CatchException);
        Application.ThreadException += (s, e) => Fail("Browser error", e.Exception);
        AppDomain.CurrentDomain.UnhandledException += (s, e) => Fail("Browser crashed", e.ExceptionObject as Exception ?? new Exception("unknown"));
        Log("start " + Environment.OSVersion + ", .NET " + Environment.Version + ", folder " + dir);

        var missing = new[] { "Microsoft.Web.WebView2.Core.dll", "Microsoft.Web.WebView2.WinForms.dll", "WebView2Loader.dll" }
            .Where(f => !File.Exists(Path.Combine(dir, f))).ToArray();
        if (missing.Length > 0)
        {
            Fail("Files missing beside MCSBrowser.exe (unzip the whole folder first, don't run it from inside the zip)",
                 new FileNotFoundException(string.Join(", ", missing)));
            return;
        }

        bool fresh;
        var mutex = new Mutex(true, "Local\\MCSKioskBrowser", out fresh);
        if (!fresh)
        {
            // Already open: bring it to the front
            var me = Process.GetCurrentProcess();
            foreach (var p in Process.GetProcessesByName(me.ProcessName))
            {
                if (p.Id == me.Id || p.SessionId != me.SessionId || p.MainWindowHandle == IntPtr.Zero) continue;
                ShowWindow(p.MainWindowHandle, 9); SetForegroundWindow(p.MainWindowHandle);
            }
            Log("already running: brought to front");
            return;
        }
        try { Run(); }
        catch (Exception ex) { Fail("Browser didn't start", ex); }
        GC.KeepAlive(mutex);
    }

    [System.Runtime.CompilerServices.MethodImpl(System.Runtime.CompilerServices.MethodImplOptions.NoInlining)]
    static void Run()
    {
        Application.EnableVisualStyles();
        Application.Run(new BrowserForm());
    }
}

class BrowserForm : Form
{
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool DeleteFile(string path);

    static string SafeVersion(string eng)
    {
        try { return CoreWebView2Environment.GetAvailableBrowserVersionString(eng); } catch (Exception ex) { return "? (" + ex.Message + ")"; }
    }

    // Fixed Version runtime: its sandboxed processes run as app containers, so the folder must grant
    // ALL APPLICATION PACKAGES (S-1-15-2-1) and ALL RESTRICTED APPLICATION PACKAGES (S-1-15-2-2) read/run.
    // Without that, start-up fails with 0x80080005. Also strip "downloaded from the internet" marks.
    static string PrepareRuntime(string dir)
    {
        int unblocked = 0;
        try
        {
            foreach (var f in Directory.GetFiles(dir, "*", SearchOption.AllDirectories))
                if (DeleteFile(f + ":Zone.Identifier")) unblocked++;
            if (unblocked > 0) MCSBrowserApp.Log("runtime: unblocked " + unblocked + " files");
        }
        catch (Exception ex) { MCSBrowserApp.Log("runtime: unblock failed: " + ex.Message); }

        try
        {
            var di = new DirectoryInfo(dir);
            var sec = di.GetAccessControl(System.Security.AccessControl.AccessControlSections.Access);
            var rules = sec.GetAccessRules(true, true, typeof(System.Security.Principal.SecurityIdentifier));
            bool changed = false;
            foreach (var s in new[] { "S-1-15-2-1", "S-1-15-2-2" })
            {
                var sid = new System.Security.Principal.SecurityIdentifier(s);
                bool has = false;
                foreach (System.Security.AccessControl.FileSystemAccessRule r in rules)
                    if (r.IdentityReference.Equals(sid) && r.AccessControlType == System.Security.AccessControl.AccessControlType.Allow
                        && (r.FileSystemRights & System.Security.AccessControl.FileSystemRights.ReadAndExecute) == System.Security.AccessControl.FileSystemRights.ReadAndExecute
                        && (r.InheritanceFlags & System.Security.AccessControl.InheritanceFlags.ObjectInherit) != 0)
                        has = true;
                if (!has)
                {
                    sec.AddAccessRule(new System.Security.AccessControl.FileSystemAccessRule(sid,
                        System.Security.AccessControl.FileSystemRights.ReadAndExecute,
                        System.Security.AccessControl.InheritanceFlags.ContainerInherit | System.Security.AccessControl.InheritanceFlags.ObjectInherit,
                        System.Security.AccessControl.PropagationFlags.None, System.Security.AccessControl.AccessControlType.Allow));
                    changed = true;
                }
            }
            if (changed) { di.SetAccessControl(sec); MCSBrowserApp.Log("runtime: granted app-container read/run on " + dir); }
            else MCSBrowserApp.Log("runtime: app-container permissions already present");
            return "";
        }
        catch (Exception ex)
        {
            MCSBrowserApp.Log("runtime: permission fix failed: " + ex.Message);
            return "\n\nFix (admin Command Prompt):\nicacls \"" + dir + "\" /grant *S-1-15-2-1:(OI)(CI)RX *S-1-15-2-2:(OI)(CI)RX /T";
        }
    }

    readonly WebView2 web = new WebView2();
    readonly Label title = new Label();
    readonly Dictionary<string, string> cfg;
    readonly string home;
    readonly List<Regex> allow = new List<Regex>();
    readonly string dataDir;

    static Dictionary<string, string> ReadIni(string path)
    {
        var d = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        try
        {
            foreach (var raw in File.ReadAllLines(path))
            {
                var l = raw.Trim();
                if (l == "" || l.StartsWith(";") || l.StartsWith("#") || l.StartsWith("[")) continue;
                int i = l.IndexOf('=');
                if (i > 0) d[l.Substring(0, i).Trim()] = l.Substring(i + 1).Trim();
            }
        }
        catch { }
        return d;
    }
    string S(string k, string def) { string v; return cfg.TryGetValue(k, out v) && v != "" ? v : def; }
    bool B(string k, bool def) { var v = S(k, def ? "true" : "false").ToLowerInvariant(); return v == "true" || v == "yes" || v == "1" || v == "on"; }

    public BrowserForm()
    {
        cfg = ReadIni(Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "kiosk.ini"));
        home = S("BrowserHome", "https://mcs.home.arpa");
        // BrowserAllow: comma-separated host patterns, * = any characters (e.g. *.mcs.home.arpa, mcs.home.arpa)
        foreach (var pat in S("BrowserAllow", "mcs.home.arpa,*.mcs.home.arpa").Split(new[] { ',' }).Select(x => x.Trim()).Where(x => x != ""))
            allow.Add(new Regex("^" + Regex.Escape(pat).Replace("\\*", "[^/]*") + "$", RegexOptions.IgnoreCase));

        Text = "MCS Hall";
        BackColor = Color.Black;
        KeyPreview = true;

        var bar = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 44, BackColor = Color.FromArgb(24, 24, 24), Padding = new Padding(4), WrapContents = false };
        bar.Controls.Add(Btn("\u2302 Home", (s, e) => Go(home)));
        bar.Controls.Add(Btn("\u25C0 Back", (s, e) => { if (web.CanGoBack) web.GoBack(); }));
        bar.Controls.Add(Btn("Fwd \u25B6", (s, e) => { if (web.CanGoForward) web.GoForward(); }));
        bar.Controls.Add(Btn("\u21BB Reload", (s, e) => web.Reload()));
        foreach (var bm in S("BrowserButtons", "").Split(new[] { ';' }).Select(x => x.Trim()).Where(x => x.Contains("|")))
        {
            var parts = bm.Split(new[] { '|' }, 2);
            string url = parts[1].Trim();
            bar.Controls.Add(Btn(parts[0].Trim(), (s, e) => Go(url)));
        }
        bar.Controls.Add(Btn("\u2715 Close", (s, e) => Close()));
        title.ForeColor = Color.Silver; title.AutoSize = true; title.Margin = new Padding(12, 12, 4, 4);
        title.Font = new Font("Segoe UI", 10f);
        bar.Controls.Add(title);

        web.Dock = DockStyle.Fill;
        web.DefaultBackgroundColor = Color.Black;
        Controls.Add(web);
        Controls.Add(bar);

        // Where: BrowserScreen = 0 (normal window) or 1..n (full-screen on that screen, counted left to right)
        int screenNo;
        int.TryParse(S("BrowserScreen", "0"), out screenNo);
        var screens = Screen.AllScreens.OrderBy(sc => sc.Bounds.X).ThenBy(sc => sc.Bounds.Y).ToArray();
        if (screenNo >= 1)
        {
            // Screen not there (e.g. testing on a 1-screen PC): use the main screen
            var target = screenNo <= screens.Length ? screens[screenNo - 1] : Screen.PrimaryScreen;
            MCSBrowserApp.Log("screen " + screenNo + " of " + screens.Length + " -> " + target.DeviceName + " " + target.Bounds);
            FormBorderStyle = FormBorderStyle.None;
            StartPosition = FormStartPosition.Manual;
            Bounds = target.Bounds;
        }
        else
        {
            var wa = Screen.PrimaryScreen.WorkingArea;
            StartPosition = FormStartPosition.CenterScreen;
            Size = new Size(Math.Min(1280, wa.Width), Math.Min(800, wa.Height));
        }

        // Data folder: kiosk account's own AppData (C:\MCS-Kiosk is read-only). Private = wiped every launch.
        string baseDir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "MCSBrowser");
        bool priv = B("BrowserPrivate", false);
        dataDir = Path.Combine(baseDir, priv ? "session" : "profile");
        if (priv) { try { if (Directory.Exists(dataDir)) Directory.Delete(dataDir, true); } catch { } }

        Load += async (s, e) =>
        {
            try
            {
                // Engines to try: the installed WebView2 runtime first (normal Windows), then the bundled Fixed Version
                // runtime beside the exe (tiny11 / no Edge). The bundled one needs read/run for the app-container SIDs.
                string rt = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "WebView2Runtime");
                bool haveRt = File.Exists(Path.Combine(rt, "msedgewebview2.exe"));
                if (haveRt && !File.Exists(Path.Combine(rt, "msedge.dll")))
                {
                    MCSBrowserApp.Log("bundled runtime incomplete: no msedge.dll in " + rt);
                    haveRt = false;
                }
                string instVer = null;
                try { instVer = CoreWebView2Environment.GetAvailableBrowserVersionString(null); } catch (Exception vx) { MCSBrowserApp.Log("installed runtime: none (" + vx.Message + ")"); }
                bool admin = new System.Security.Principal.WindowsPrincipal(System.Security.Principal.WindowsIdentity.GetCurrent())
                                 .IsInRole(System.Security.Principal.WindowsBuiltInRole.Administrator);
                MCSBrowserApp.Log("installed runtime " + (instVer ?? "none") + ", bundled " + (haveRt ? rt : "none") + ", elevated " + admin + ", data " + dataDir);

                var engines = new List<string>();
                if (!string.IsNullOrEmpty(instVer)) engines.Add(null);
                if (haveRt) engines.Add(rt);
                if (engines.Count == 0) throw new Exception("No WebView2 engine: no installed runtime and no WebView2Runtime folder beside MCSBrowser.exe.");

                Exception last = null;
                string used = null;
                string aclNote = "";
                bool ok = false;
                foreach (var eng in engines)
                {
                    if (eng != null) aclNote = PrepareRuntime(eng);
                    string ver = eng == null ? instVer : SafeVersion(eng);
                    // Normal data folder, then a fresh one (a locked folder or one made by another version/elevation fails too)
                    string[] folders = { dataDir, dataDir + "-" + DateTime.Now.ToString("yyyyMMddHHmmss") };
                    foreach (var folder in folders)
                    {
                        try
                        {
                            var env = await CoreWebView2Environment.CreateAsync(eng, folder, new CoreWebView2EnvironmentOptions());
                            await web.EnsureCoreWebView2Async(env);
                            MCSBrowserApp.Log("engine started: " + (eng ?? "installed runtime") + " " + ver + ", data " + folder);
                            ok = true;
                            break;
                        }
                        catch (Exception tx) { last = tx; used = (eng ?? "installed runtime") + " " + ver; MCSBrowserApp.Log("engine attempt failed (" + used + ", " + folder + "): " + tx.Message); }
                    }
                    if (ok) break;
                }
                if (!ok) throw new Exception(last.Message + "\nEngine: " + used + "\nElevated: " + admin + aclNote, last);
                var c = web.CoreWebView2;
                c.Settings.AreDevToolsEnabled = false;
                c.Settings.AreDefaultContextMenusEnabled = false;
                c.Settings.AreBrowserAcceleratorKeysEnabled = false;
                c.Settings.IsStatusBarEnabled = false;
                c.Settings.IsGeneralAutofillEnabled = !priv;
                c.Settings.IsPasswordAutosaveEnabled = !priv;
                c.NavigationStarting += (o, a) => { if (!Allowed(a.Uri)) { a.Cancel = true; Blocked(a.Uri); } };
                c.FrameNavigationStarting += (o, a) => { if (!Allowed(a.Uri)) a.Cancel = true; };
                c.NewWindowRequested += (o, a) => { a.Handled = true; if (Allowed(a.Uri)) c.Navigate(a.Uri); else Blocked(a.Uri); };
                c.DownloadStarting += (o, a) => { a.Cancel = true; };
                c.DocumentTitleChanged += (o, a) => title.Text = c.DocumentTitle;
                c.ProcessFailed += (o, a) => { try { web.Reload(); } catch { } };
                Go(home);
            }
            catch (Exception ex)
            {
                MCSBrowserApp.Fail("Browser engine (WebView2) didn't start. Needs the WebView2Runtime folder beside MCSBrowser.exe, or the WebView2 Runtime installed", ex);
                Close();
            }
        };
        KeyDown += (s, e) => { if (e.KeyCode == Keys.Escape && FormBorderStyle == FormBorderStyle.None) WindowState = FormWindowState.Minimized; };
        FormClosed += (s, e) => { if (priv) { try { web.Dispose(); Thread.Sleep(500); Directory.Delete(dataDir, true); } catch { } } };
    }

    Button Btn(string text, EventHandler click)
    {
        var b = new Button { Text = text, AutoSize = true, Height = 34, FlatStyle = FlatStyle.Flat, ForeColor = Color.White, BackColor = Color.FromArgb(48, 48, 48), Font = new Font("Segoe UI", 11f), Margin = new Padding(2), TabStop = false };
        b.FlatAppearance.BorderSize = 0;
        b.Click += click;
        return b;
    }

    void Go(string url) { if (web.CoreWebView2 != null && Allowed(url)) web.CoreWebView2.Navigate(url); }

    bool Allowed(string url)
    {
        Uri u;
        if (url == "about:blank") return true;
        if (!Uri.TryCreate(url, UriKind.Absolute, out u)) return false;
        if (u.Scheme != "https" && u.Scheme != "http") return false;
        return allow.Any(r => r.IsMatch(u.Host));
    }

    void Blocked(string url) { title.Text = "Blocked: " + url; }
}
