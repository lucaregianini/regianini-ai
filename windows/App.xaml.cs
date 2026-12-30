using System.Windows;

namespace LocalAI;

public partial class App : Application
{
    private const string Id = "com.lucar.localai.windows";
    private Mutex? _mutex;
    private EventWaitHandle? _show;

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);
        _mutex = new Mutex(true, Id, out var first);
        _show = new EventWaitHandle(false, EventResetMode.AutoReset, Id + ".show");
        if (!first)
        {
            // Already open: bring that window forward instead of opening another.
            _show.Set();
            Shutdown();
            return;
        }
        var window = new MainWindow();
        window.Show();
        ThreadPool.RegisterWaitForSingleObject(_show, (_, _) => Dispatcher.BeginInvoke(window.BringForward), null, -1, false);
    }
}
