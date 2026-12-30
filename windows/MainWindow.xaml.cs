using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Net.Http;
using System.Runtime.InteropServices;
using System.Text.Json;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Media.Animation;
using Microsoft.Web.WebView2.Core;

namespace LocalAI;

/// <summary>
/// A real window around the web app. It starts server.py if it isn't running and leaves it
/// running on close, because the phone and the Mac use the same server.
/// </summary>
public partial class MainWindow : Window
{
    private const string Address = "http://127.0.0.1:8787";
    private static readonly string DataFolder =
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "LocalAI");
    private static readonly string PlacementFile = Path.Combine(DataFolder, "window.json");
    private static readonly HttpClient Http = new() { Timeout = TimeSpan.FromSeconds(3) };

    private bool _browserReady;
    private bool _busy;

    private record Placement(double Left, double Top, double Width, double Height, bool Maximized);

    public MainWindow()
    {
        InitializeComponent();
        RestorePlacement();
        SourceInitialized += (_, _) => DarkTitleBar();
        Loaded += async (_, _) => await Open();
    }

    public void BringForward()
    {
        if (WindowState == WindowState.Minimized) WindowState = WindowState.Normal;
        Activate();
    }

    private async void OnRetry(object sender, RoutedEventArgs e) => await Open();

    private async Task Open()
    {
        if (_busy) return;
        _busy = true;
        ShowCover("Starting…", "", retry: false);
        try
        {
            if (!await IsServerUp() && !await StartServer()) return;
            if (!_browserReady && !await StartBrowser()) return;
            Web.CoreWebView2.Navigate(Address);
        }
        finally
        {
            _busy = false;
        }
    }

    // ---- Server ----

    private async Task<bool> IsServerUp()
    {
        try
        {
            using var health = JsonDocument.Parse(await Http.GetStringAsync(Address + "/api/health"));
            if (health.RootElement.TryGetProperty("app", out var name)) Title = name.GetString() ?? Title;
            return health.RootElement.TryGetProperty("ok", out _);
        }
        catch (Exception e) when (e is HttpRequestException or TaskCanceledException or JsonException)
        {
            return false;
        }
    }

    private async Task<bool> StartServer()
    {
        var script = FindServer();
        var python = FindPython();
        if (script is null)
        {
            ShowCover("The server file is missing", $"Put server.py back in {HomeFolder}, then try again.", retry: true);
            return false;
        }
        if (python is null)
        {
            ShowCover("Python isn’t installed", "Install Python 3 from python.org, then try again.", retry: true);
            return false;
        }
        Process? server;
        try
        {
            var start = new ProcessStartInfo(python) { WorkingDirectory = Path.GetDirectoryName(script)!, UseShellExecute = false, CreateNoWindow = true };
            start.ArgumentList.Add(script);
            server = Process.Start(start);
        }
        catch (Win32Exception e)
        {
            ShowCover("The server didn’t start", e.Message, retry: true);
            return false;
        }
        for (var i = 0; i < 40; i++)
        {
            if (await IsServerUp()) return true;
            if (server is { HasExited: true }) break;
            await Task.Delay(250);
        }
        ShowCover("The server didn’t start", "Another program may be using port 8787. Close it, then try again.", retry: true);
        return false;
    }

    private static string HomeFolder => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "local-ai");

    private static string? FindServer()
    {
        // Prefer the copy this app sits in (…\local-ai\windows\dist), then the usual folder.
        for (var folder = new DirectoryInfo(AppContext.BaseDirectory); folder is not null; folder = folder.Parent)
        {
            var script = Path.Combine(folder.FullName, "server.py");
            if (File.Exists(script) && Directory.Exists(Path.Combine(folder.FullName, "web"))) return script;
        }
        var usual = Path.Combine(HomeFolder, "server.py");
        return File.Exists(usual) ? usual : null;
    }

    private static string? FindPython()
    {
        var programs = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Programs", "Python");
        var installed = Directory.Exists(programs)
            ? Directory.GetDirectories(programs, "Python3*").OrderByDescending(d => d.Length).ThenByDescending(d => d).Select(d => Path.Combine(d, "python.exe"))
            : [];
        var onPath = (Environment.GetEnvironmentVariable("PATH") ?? "").Split(';', StringSplitOptions.RemoveEmptyEntries)
            .Where(d => !d.Contains("WindowsApps", StringComparison.OrdinalIgnoreCase)) // that one only opens the Store
            .Select(d => Path.Combine(d.Trim('"'), "python.exe"));
        return installed.Concat(onPath).FirstOrDefault(File.Exists);
    }

    // ---- Browser ----

    private async Task<bool> StartBrowser()
    {
        try
        {
            var environment = await CoreWebView2Environment.CreateAsync(null, Path.Combine(DataFolder, "browser"));
            await Web.EnsureCoreWebView2Async(environment);
        }
        catch (WebView2RuntimeNotFoundException)
        {
            ShowCover("WebView2 is missing", "Install the Microsoft Edge WebView2 Runtime, then try again.", retry: true);
            return false;
        }
        var core = Web.CoreWebView2;
        core.Settings.IsStatusBarEnabled = false;
        core.Settings.AreDevToolsEnabled = false;
        core.Settings.IsGeneralAutofillEnabled = false;
        core.Settings.IsPasswordAutosaveEnabled = false;
        core.Profile.PreferredColorScheme = CoreWebView2PreferredColorScheme.Dark;
        core.DocumentTitleChanged += (_, _) => Title = core.DocumentTitle;
        // Links in answers open in the normal browser, never inside the chat window.
        core.NewWindowRequested += (_, e) => { e.Handled = true; OpenOutside(e.Uri); };
        core.NavigationStarting += (_, e) =>
        {
            if (e.Uri.StartsWith(Address + "/", StringComparison.OrdinalIgnoreCase)) return;
            e.Cancel = true;
            OpenOutside(e.Uri);
        };
        // Our own page gets the microphone and notifications, and nothing else does. The sound only goes to the server on this PC.
        core.PermissionRequested += (_, e) =>
        {
            var isOurs = e.Uri.StartsWith(Address + "/", StringComparison.OrdinalIgnoreCase);
            var isNeeded = e.PermissionKind is CoreWebView2PermissionKind.Microphone or CoreWebView2PermissionKind.Notifications;
            e.State = isOurs && isNeeded ? CoreWebView2PermissionState.Allow : CoreWebView2PermissionState.Deny;
            e.Handled = true;
        };
        // The page asks for a folder to code in; Windows shows its own picker and the page gets the path back.
        core.WebMessageReceived += (_, e) =>
        {
            if (!e.Source.StartsWith(Address + "/", StringComparison.OrdinalIgnoreCase)) return;
            var asked = e.TryGetWebMessageAsString();
            if (asked == "show") Dispatcher.BeginInvoke(BringForward); // a notification was clicked
            if (asked != "pick-folder") return;
            Dispatcher.BeginInvoke(() =>
            {
                var picker = new Microsoft.Win32.OpenFolderDialog { Title = "Pick the folder to work in" };
                if (picker.ShowDialog(this) == true) core.PostWebMessageAsJson(JsonSerializer.Serialize(picker.FolderName));
            });
        };
        core.NavigationCompleted += (_, e) =>
        {
            if (e.IsSuccess) HideCover();
            else if (e.WebErrorStatus != CoreWebView2WebErrorStatus.OperationCanceled)
                ShowCover("Can’t open the chat", "The server stopped answering. Try again to restart it.", retry: true);
        };
        core.ProcessFailed += (_, e) =>
        {
            if (e.ProcessFailedKind == CoreWebView2ProcessFailedKind.RenderProcessExited) core.Reload();
        };
        _browserReady = true;
        return true;
    }

    private static void OpenOutside(string uri)
    {
        if (!Uri.TryCreate(uri, UriKind.Absolute, out var link) || link.Scheme is not ("https" or "http" or "mailto")) return;
        try { Process.Start(new ProcessStartInfo(link.AbsoluteUri) { UseShellExecute = true }); }
        catch (Win32Exception) { /* no app is set up to open this link */ }
    }

    // ---- Cover ----

    private void ShowCover(string title, string text, bool retry)
    {
        CoverTitle.Text = title;
        CoverText.Text = text;
        Retry.Visibility = retry ? Visibility.Visible : Visibility.Collapsed;
        Web.Visibility = Visibility.Hidden;
        Cover.Visibility = Visibility.Visible;
        var look = retry || !SystemParameters.ClientAreaAnimation ? null
            : new DoubleAnimation(-4, 4, TimeSpan.FromSeconds(0.9)) { AutoReverse = true, RepeatBehavior = RepeatBehavior.Forever, EasingFunction = new CubicEase { EasingMode = EasingMode.EaseInOut } };
        Look.BeginAnimation(System.Windows.Media.TranslateTransform.XProperty, look);
        if (retry) Retry.Focus();
    }

    private void HideCover()
    {
        Look.BeginAnimation(System.Windows.Media.TranslateTransform.XProperty, null);
        Cover.Visibility = Visibility.Collapsed;
        Web.Visibility = Visibility.Visible;
        Web.Focus();
    }

    // ---- Window ----

    [DllImport("dwmapi.dll")]
    private static extern int DwmSetWindowAttribute(IntPtr window, int attribute, ref int value, int size);

    private void DarkTitleBar()
    {
        var handle = new WindowInteropHelper(this).Handle;
        int dark = 1, caption = 0x001F1C1C; // 0x00BBGGRR, matches the sidebar
        DwmSetWindowAttribute(handle, 20, ref dark, sizeof(int));
        DwmSetWindowAttribute(handle, 35, ref caption, sizeof(int));
    }

    private void RestorePlacement()
    {
        try
        {
            if (!File.Exists(PlacementFile) || JsonSerializer.Deserialize<Placement>(File.ReadAllText(PlacementFile)) is not { } p) return;
            var screen = new Rect(SystemParameters.VirtualScreenLeft, SystemParameters.VirtualScreenTop, SystemParameters.VirtualScreenWidth, SystemParameters.VirtualScreenHeight);
            if (!screen.Contains(new Point(p.Left + p.Width / 2, p.Top + 16))) return; // that monitor is gone
            WindowStartupLocation = WindowStartupLocation.Manual;
            (Left, Top, Width, Height) = (p.Left, p.Top, p.Width, p.Height);
            if (p.Maximized) WindowState = WindowState.Maximized;
        }
        catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException or ArgumentException) { /* use the default size */ }
    }

    protected override void OnClosing(CancelEventArgs e)
    {
        try
        {
            Directory.CreateDirectory(DataFolder);
            var r = RestoreBounds;
            if (!r.IsEmpty) File.WriteAllText(PlacementFile, JsonSerializer.Serialize(new Placement(r.Left, r.Top, r.Width, r.Height, WindowState == WindowState.Maximized)));
        }
        catch (Exception x) when (x is IOException or UnauthorizedAccessException) { /* only the position is lost */ }
        base.OnClosing(e);
    }
}
