using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using Headroom.Core;
using Headroom.Services;
using Headroom.ViewModels;
using Headroom.Views;
using Microsoft.Win32;

namespace Headroom;

public partial class App : Application
{
    const string InstanceName = "Local\\Headroom.SingleInstance";
    const string ShowEventName = "Local\\Headroom.Show";

    Mutex? _instance;
    EventWaitHandle? _showEvent;
    TrayIcon? _tray;
    FlyoutWindow? _flyout;
    MainWindow? _window;
    SettingsWindow? _settings;
    AppState _state = null!;

    protected override async void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);
        var args = e.Args;
        var snapshotIndex = Array.IndexOf(args, "--snapshot");
        var snapshotDir = snapshotIndex >= 0 && snapshotIndex + 1 < args.Length ? args[snapshotIndex + 1] : null;

        DispatcherUnhandledException += (_, ex) =>
        {
            Log(ex.Exception, snapshotDir);
            if (snapshotDir != null) { Shutdown(1); ex.Handled = true; return; }
            MessageBox.Show($"Headroom hit a problem and will keep running.\n\n{ex.Exception.Message}\n\nDetails were saved to {CrashLog}.", "Headroom");
            ex.Handled = true;
        };
        TaskScheduler.UnobservedTaskException += (_, ex) => { Log(ex.Exception, snapshotDir); ex.SetObserved(); };

        if (snapshotDir == null)
        {
            _instance = new Mutex(true, InstanceName, out var first);
            if (!first)
            {
                // Already running: ask that copy to show itself.
                try { EventWaitHandle.OpenExisting(ShowEventName).Set(); } catch { }
                Shutdown();
                return;
            }
            _showEvent = new EventWaitHandle(false, EventResetMode.AutoReset, ShowEventName);
            var waiter = new Thread(() =>
            {
                while (_showEvent.WaitOne()) Dispatcher.Invoke(() => ShowWindow(null));
            }) { IsBackground = true };
            waiter.Start();
        }

        ApplyTheme();
        _state = new AppState(new WindowsRecycleBin(), snapshot: snapshotDir != null);
        var rootsIndex = Array.IndexOf(args, "--roots");
        if (rootsIndex >= 0 && rootsIndex + 1 < args.Length) _state.Settings.ProjectRoots = args[rootsIndex + 1].Split(';').ToList();
        Ui.State = _state;
        Ui.Vm = new MainViewModel(_state);
        Ui.ShowWindow = ShowWindow;
        Ui.ShowSettings = ShowSettings;
        Ui.HideFlyout = () => _flyout?.Hide();
        Ui.Quit = Quit;

        if (snapshotDir != null)
        {
            try { await Snapshot.RunAsync(snapshotDir); Shutdown(); }
            catch (Exception ex) { Log(ex, snapshotDir); Shutdown(1); }
            return;
        }

        var firstLaunch = !_state.Settings.HasLaunchedBefore;
        _tray = new TrayIcon(ToggleFlyout, () => ShowWindow(null), () => { ShowFlyout(); Ui.RequestFromFlyout(_state.QuickCleanItems, true); },
                             ShowSettings, Quit);
        _state.Changed += UpdateTray;
        _state.NotificationRequested += (title, text) => _tray?.Notify(title, text);
        UpdateTray();
        SystemEvents.UserPreferenceChanged += (_, pe) =>
        {
            if (pe.Category == UserPreferenceCategory.General) Dispatcher.Invoke(() => { ApplyTheme(); Ui.Vm.Refresh(); });
        };

        // Started by the user (not at sign-in): open the window, since new tray icons are hidden by default.
        if (!args.Contains("--background")) ShowWindow(null);
        if (firstLaunch)
            _tray.Notify("Headroom is running", "It lives in the system tray. Drag its icon from the ^ menu onto the taskbar to keep it in view.");
        await _state.StartAsync();
    }

    static string CrashLog => Path.Combine(Core.AppData.Folder, "crash.log");

    static void Log(Exception exception, string? snapshotDir)
    {
        try
        {
            var path = snapshotDir != null ? Path.Combine(snapshotDir, "error.txt") : CrashLog;
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            File.AppendAllText(path, $"{DateTime.Now:u}\n{exception}\n\n");
        }
        catch { }
    }

    void UpdateTray() => _tray?.Update(_state.Disk, _state.Level, _state.Settings.ShowFreeInTray, _state.VolumeName);

    /// <summary>Follows the Windows light or dark app mode.</summary>
    public static void ApplyTheme(bool? dark = null)
    {
        var isDark = dark ?? SystemTheme.IsDark;
        Palette.Dark = isDark;
        var dictionaries = Current.Resources.MergedDictionaries;
        var colors = new ResourceDictionary { Source = new Uri($"Themes/{(isDark ? "Dark" : "Light")}.xaml", UriKind.Relative) };
        dictionaries[0] = colors;
    }

    void ToggleFlyout()
    {
        if (_flyout is { IsVisible: true }) _flyout.Hide();
        else ShowFlyout();
    }

    void ShowFlyout()
    {
        _flyout ??= new FlyoutWindow { DataContext = Ui.Vm };
        _flyout.ShowNearTray();
    }

    void ShowWindow(Route? route)
    {
        _flyout?.Hide();
        if (route != null) _state.Route = route;
        if (_window == null)
        {
            _window = new MainWindow();
            _window.Closed += (_, _) => _window = null;
        }
        _window.Show();
        if (_window.WindowState == WindowState.Minimized) _window.WindowState = WindowState.Normal;
        _window.Activate();
        _state.RefreshIfStale();
    }

    void ShowSettings()
    {
        _flyout?.Hide();
        if (_settings == null)
        {
            _settings = new SettingsWindow();
            _settings.Closed += (_, _) => _settings = null;
        }
        _settings.Show();
        _settings.Activate();
    }

    void Quit()
    {
        _tray?.Dispose();
        _instance?.ReleaseMutex();
        Shutdown();
    }

    protected override void OnExit(ExitEventArgs e)
    {
        _tray?.Dispose();
        base.OnExit(e);
    }
}

/// <summary>
/// Developer aid: <c>Headroom.exe --snapshot DIR [--roots A;B]</c> scans, renders the flyout and window pages in light
/// and dark mode to PNGs, and quits. Nothing is cleaned. CI uses it to check the design on a real Windows machine.
/// </summary>
static class Snapshot
{
    public static async Task RunAsync(string dir)
    {
        Directory.CreateDirectory(dir);
        await Ui.State.ScanAllAsync();
        foreach (var dark in new[] { false, true })
        {
            App.ApplyTheme(dark);
            Ui.Vm.Refresh();
            var mode = dark ? "dark" : "light";

            var flyout = new FlyoutWindow { DataContext = Ui.Vm, KeepOpen = true, Left = -20000, Top = 0, ShowActivated = false };
            flyout.Show();
            await Settle();
            Save(flyout.Root, Path.Combine(dir, $"flyout-{mode}.png"));
            var biggest = Ui.Vm.All.Where(c => c.Id.Tier() == Tier.Review && c.HasItems).OrderByDescending(c => c.Total).FirstOrDefault();
            if (biggest != null)
            {
                biggest.IsExpanded = true;
                foreach (var item in biggest.Preview.Take(2)) item.IsSelected = true;
                flyout.List.MaxHeight = 4000;
                await Settle();
                Save(flyout.Root, Path.Combine(dir, $"flyout-expanded-{mode}.png"));
                biggest.IsExpanded = false;
                Ui.State.ClearSelection();
            }
            flyout.Close();

            var window = new MainWindow { Left = -20000, Top = 0, ShowActivated = false, Width = 1100, Height = 760 };
            window.Show();
            var pages = new List<(string Name, Route Route)> { ("overview", new Route.Overview()), ("activity", new Route.Activity()) };
            if (biggest != null) pages.Add(("category", new Route.Category(biggest.Id)));
            foreach (var (name, route) in pages)
            {
                Ui.State.Route = route;
                await Settle();
                Save((FrameworkElement)window.Content, Path.Combine(dir, $"window-{name}-{mode}.png"));
            }
            window.Close();

            var settings = new SettingsWindow { Left = -20000, Top = 0, ShowActivated = false };
            settings.Show();
            await Settle();
            Save((FrameworkElement)settings.Content, Path.Combine(dir, $"settings-{mode}.png"));
            settings.Close();
        }
    }

    static async Task Settle()
    {
        for (var i = 0; i < 6; i++)
        {
            await Task.Delay(150);
            await Application.Current.Dispatcher.InvokeAsync(() => { }, System.Windows.Threading.DispatcherPriority.ApplicationIdle);
        }
    }

    static void Save(FrameworkElement element, string path)
    {
        element.UpdateLayout();
        var scale = 2.0;
        var width = (int)Math.Ceiling(element.ActualWidth * scale);
        var height = (int)Math.Ceiling(element.ActualHeight * scale);
        if (width == 0 || height == 0) return;
        var bitmap = new RenderTargetBitmap(width, height, 96 * scale, 96 * scale, PixelFormats.Pbgra32);
        var visual = new DrawingVisual();
        using (var dc = visual.RenderOpen())
        {
            var background = element.TryFindResource("WindowBackground") as Brush ?? Brushes.White;
            dc.DrawRectangle(background, null, new Rect(0, 0, element.ActualWidth, element.ActualHeight));
            dc.DrawRectangle(new VisualBrush(element), null, new Rect(0, 0, element.ActualWidth, element.ActualHeight));
        }
        bitmap.Render(visual);
        var encoder = new PngBitmapEncoder();
        encoder.Frames.Add(BitmapFrame.Create(bitmap));
        using var file = File.Create(path);
        encoder.Save(file);
    }
}
