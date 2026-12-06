using System.Diagnostics;
using System.Windows.Threading;
using Headroom.Core;
using Headroom.Services;
using Microsoft.Win32;

namespace Headroom;

/// <summary>Pages of the main window.</summary>
public abstract record Route
{
    public sealed record Overview : Route;
    public sealed record Activity : Route;
    public sealed record Category(CategoryId Id) : Route;
}

public sealed record Banner(bool Success, string Text)
{
    public Guid Id { get; } = Guid.NewGuid();
}

/// <summary>
/// Everything the app knows and does. Same behaviour as AppModel in the macOS app; see spec/README.md.
/// All members are used from the UI thread; scanning and cleaning run on background threads.
/// </summary>
public sealed class AppState
{
    readonly Dispatcher _ui;
    readonly HistoryStore _history = new(HistoryStore.DefaultPath);
    readonly SampleStore _samples = new(SampleStore.DefaultPath);
    readonly IRecycleBin _bin;
    readonly DispatcherTimer _maintenance;
    readonly Dictionary<CategoryId, CategoryScan> _scans = new();
    readonly bool _snapshot;

    public AppState(IRecycleBin bin, bool snapshot = false)
    {
        _ui = Dispatcher.CurrentDispatcher;
        _bin = bin;
        _snapshot = snapshot;
        Settings = Settings.Load();
        Entries = _history.Load();
        Samples = _samples.Load();
        RefreshDisk();

        _maintenance = new DispatcherTimer { Interval = TimeSpan.FromMinutes(30) };
        _maintenance.Tick += async (_, _) => await RunMaintenanceAsync();
        if (snapshot) return;

        if (!Settings.HasLaunchedBefore)
        {
            Settings.HasLaunchedBefore = true;
            try { StartAtLogin.Set(true); } catch { }
            Settings.Save();
        }
        SystemEvents.PowerModeChanged += async (_, e) =>
        {
            if (e.Mode == PowerModes.Resume) await _ui.InvokeAsync(async () => await RunMaintenanceAsync());
        };
    }

    public async Task StartAsync()
    {
        await ScanAllAsync();
        await RunMaintenanceAsync();
        _maintenance.Start();
    }

    /// <summary>Raised on the UI thread whenever anything visible changes.</summary>
    public event Action? Changed;
    void Notify() => Changed?.Invoke();

    /// <summary>Raised when the app wants to show a notification (tray balloon / toast).</summary>
    public event Action<string, string>? NotificationRequested;

    public Settings Settings { get; }
    public DiskStatus? Disk { get; private set; }
    public string VolumeName { get; private set; } = "Local Disk (C:)";
    public HashSet<CategoryId> Scanning { get; } = new();
    public HashSet<CategoryId> Busy { get; } = new();
    public DateTime? LastScan { get; private set; }
    public List<HistoryEntry> Entries { get; private set; }
    public List<DiskSample> Samples { get; private set; }
    public HashSet<string> Selection { get; } = new(StringComparer.OrdinalIgnoreCase);
    public HashSet<string> RunningProcesses { get; private set; } = new(StringComparer.OrdinalIgnoreCase);

    Banner? _banner;
    public Banner? Banner
    {
        get => _banner;
        set { _banner = value; Notify(); }
    }

    Route _route = new Route.Overview();
    public Route Route
    {
        get => _route;
        set { _route = value; Notify(); }
    }

    // Derived state

    public SpaceLevel Level => Disk is { } d ? Space.Level(d.Available, Settings.LowSpaceBytes) : SpaceLevel.Healthy;
    public bool IsScanning => Scanning.Count > 0;
    public IReadOnlyList<CleanableItem> Items(CategoryId id) => _scans.TryGetValue(id, out var s) ? s.Items : [];
    public long Total(CategoryId id) => _scans.TryGetValue(id, out var s) ? s.TotalBytes : 0;
    public bool HasScanned(CategoryId id) => _scans.ContainsKey(id);
    public long ReclaimableBytes => _scans.Values.Sum(s => s.TotalBytes);
    public long FreedThisMonth => HistoryStore.FreedThisMonth(Entries);
    public IEnumerable<CleanableItem> AllItems => _scans.Values.SelectMany(s => s.Items);
    public List<CleanableItem> SelectedItems => AllItems.Where(i => Selection.Contains(i.Id)).ToList();
    public long SelectedBytes => SelectedItems.Sum(i => i.Bytes);
    public List<CleanableItem> QuickCleanItems => Categories.All.Where(c => c.Tier() != Tier.Review).SelectMany(Items).ToList();
    public long QuickCleanBytes => QuickCleanItems.Sum(i => i.Bytes);
    public List<CleanableItem> LargestItems => AllItems.OrderByDescending(i => i.Bytes).Take(12).ToList();
    public IEnumerable<CategoryId> CategoriesIn(Tier tier) => Categories.All.Where(c => c.Tier() == tier);

    /// <summary>Folders to watch without the ones Headroom refuses, such as a dangerous folder edited into settings.json by hand.</summary>
    public List<string> WatchedRoots => Settings.WatchedFolders.Where(IsAllowedWatchedFolder).ToList();

    /// <summary>False for a folder Headroom never watches; see <see cref="WatchedFolders.IsAllowed"/>.</summary>
    public bool IsAllowedWatchedFolder(string path) => WatchedFolders.IsAllowed(path, projectRoots: Settings.ProjectRoots);

    /// <summary>Rebuildable items in one category go straight away; Review first, or several categories, asks first.</summary>
    public bool ShouldConfirm(IReadOnlyCollection<CleanableItem> items) =>
        items.Any(i => i.Category.Tier() == Tier.Review) || items.Select(i => i.Category).Distinct().Count() > 1;

    /// <summary>True when an app that probably owns this cache is running.</summary>
    public bool IsInUse(CleanableItem item)
    {
        if (item.Category != CategoryId.AppCaches) return false;
        // Names look like "Google Chrome · Cache": any owner word that matches a running process counts.
        var words = item.Name.Split('·')[0].Split(' ', StringSplitOptions.RemoveEmptyEntries)
            .Select(w => w.ToLowerInvariant()).Where(w => w.Length > 2);
        return words.Any(w => RunningProcesses.Contains(w) || RunningProcesses.Any(p => p.StartsWith(w, StringComparison.Ordinal)));
    }

    public string DisplayName(CleanableItem item) => item.Name;

    // Scanning

    public void RefreshDisk()
    {
        Disk = DiskStatus.Current();
        VolumeName = DiskStatus.VolumeName();
        if (Disk is { } d && !_snapshot) Samples = _samples.Record(d.Available);
    }

    public void RefreshIfStale()
    {
        RefreshDisk();
        Notify();
        if (LastScan is { } last && DateTime.Now - last < TimeSpan.FromMinutes(5)) return;
        _ = ScanAllAsync();
    }

    public async Task ScanAllAsync()
    {
        if (IsScanning) return;
        RefreshDisk();
        RefreshRunningProcesses();
        await ScanAsync(ScanPlan.Groups);
        LastScan = DateTime.Now;
        Notify();
    }

    async Task ScanAsync(IEnumerable<CategoryId[]> groups)
    {
        var plan = new ScanPlan(Settings.ProjectRoots, _bin, watchedRoots: WatchedRoots);
        var list = groups.ToList();
        foreach (var g in list) Scanning.UnionWith(g);
        Notify();
        var tasks = list.Select(group => Task.Run(() => plan.Scan(group)).ContinueWith(t =>
        {
            _ui.Invoke(() =>
            {
                if (t.Status == TaskStatus.RanToCompletion)
                    foreach (var scan in t.Result) _scans[scan.Id] = scan;
                Scanning.ExceptWith(group);
                Notify();
            });
        }, TaskScheduler.Default)).ToList();
        await Task.WhenAll(tasks);
        var known = AllItems.Select(i => i.Id).ToHashSet(StringComparer.OrdinalIgnoreCase);
        Selection.IntersectWith(known);
        Notify();
    }

    void RefreshRunningProcesses()
    {
        try { RunningProcesses = Process.GetProcesses().Select(p => p.ProcessName.ToLowerInvariant()).ToHashSet(); }
        catch { }
    }

    // Cleaning

    /// <summary>The one way anything gets cleaned: single items, a selection, a category or a quick clean.</summary>
    public async Task<CleanResult> DeleteAsync(IReadOnlyList<CleanableItem> requested, bool automatic = false)
    {
        var targets = requested.Where(i => !Busy.Contains(i.Category)).ToList();
        if (targets.Count == 0) return new CleanResult();
        var categories = targets.Select(i => i.Category).ToHashSet();
        Busy.UnionWith(categories);
        if (!automatic) _banner = null;
        Notify();

        var cleaner = new Cleaner(SafetyGuard.Standard(Settings.ProjectRoots, watchedRoots: WatchedRoots), _bin);
        var result = await Task.Run(() => cleaner.Clean(targets));

        foreach (var id in categories)
            if (_scans.TryGetValue(id, out var scan))
                _scans[id] = new CategoryScan(id, scan.Items.Where(i => !result.CleanedIds.Contains(i.Id)));
        Selection.ExceptWith(result.CleanedIds);
        Busy.ExceptWith(categories);

        // Tools that clean themselves may leave some behind, and the bin changes size: measure those again.
        var remeasure = targets.Where(i => i.Action is ActionKind.RunCommand or ActionKind.MoveToRecycleBin or ActionKind.EmptyRecycleBin)
            .Select(i => i.Action == ActionKind.MoveToRecycleBin ? CategoryId.RecycleBin : i.Category)
            .Select(ScanPlan.GroupFor).DistinctBy(g => g[0]).ToList();
        if (remeasure.Count > 0) await ScanAsync(remeasure);

        RefreshDisk();
        Record(result, targets, automatic);
        Notify();
        return result;
    }

    public Task CleanCategoryAsync(CategoryId id) => DeleteAsync(Items(id).ToList());
    public Task QuickCleanAsync() => DeleteAsync(QuickCleanItems);

    public void Toggle(CleanableItem item)
    {
        if (!Selection.Remove(item.Id)) Selection.Add(item.Id);
        Notify();
    }

    public void SetSelected(IEnumerable<CleanableItem> items, bool on)
    {
        foreach (var i in items) { if (on) Selection.Add(i.Id); else Selection.Remove(i.Id); }
        Notify();
    }

    public void ClearSelection()
    {
        Selection.Clear();
        Notify();
    }

    void Record(CleanResult result, List<CleanableItem> targets, bool automatic)
    {
        foreach (var group in targets.Where(i => result.CleanedIds.Contains(i.Id)).GroupBy(i => i.Category))
        {
            var bytes = group.Sum(i => i.Bytes);
            if (bytes > 0) Entries = _history.Append(new HistoryEntry(DateTime.Now, group.Key.SpecId(), bytes, automatic, group.Count()));
        }

        var parts = new List<string>();
        if (result.FreedBytes > 0) parts.Add($"Freed {Format.Bytes(result.FreedBytes)} from {Format.Plural(result.CleanedCount, "item")}.");
        if (result.TrashedBytes > 0) parts.Add($"Moved {Format.Bytes(result.TrashedBytes)} to the Recycle Bin. Empty it to get that space back.");
        if (result.Failures.Count > 0) parts.Add($"Skipped {result.Failures.Count}: {result.Failures[0]}");
        if (parts.Count == 0) parts.Add("Nothing needed cleaning.");

        if (automatic)
        {
            if (result.FreedBytes > 0 && Settings.NotifyAfterAutoClean)
                NotificationRequested?.Invoke($"Headroom freed {Format.Bytes(result.FreedBytes)}",
                    $"Removed {Format.Plural(result.CleanedCount, "item")} your tools no longer need.");
            return;
        }
        var banner = new Banner(result.Failures.Count == 0, string.Join(" ", parts));
        _banner = banner;
        if (banner.Success)
        {
            var timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(6) };
            timer.Tick += (_, _) =>
            {
                timer.Stop();
                if (_banner?.Id == banner.Id) Banner = null;
            };
            timer.Start();
        }
    }

    // Background maintenance

    public async Task RunMaintenanceAsync()
    {
        RefreshDisk();
        var now = DateTime.Now;
        if (Settings.AutoCleanGoTemp && Schedule.AutoCleanDue(Settings.LastAutoClean, now))
        {
            if (!Shell.IsProcessRunning("go"))
            {
                await ScanAsync([[CategoryId.GoTemp]]);
                await DeleteAsync(Items(CategoryId.GoTemp).ToList(), automatic: true);
                Settings.LastAutoClean = now;
                Settings.Save();
            }
        }
        if (Settings.AutoCleanWhenLow && Level != SpaceLevel.Healthy &&
            Schedule.AutoCleanDue(Settings.LastLowSpaceClean, now, TimeSpan.FromHours(6)))
        {
            Settings.LastLowSpaceClean = now;
            Settings.Save();
            await ScanAllAsync();
            await DeleteAsync(QuickCleanItems, automatic: true);
        }
        if (Schedule.ShouldWarn(Level, Settings.LastWarned, now) && Disk is { } disk)
        {
            Settings.LastWarned = now;
            Settings.Save();
            NotificationRequested?.Invoke($"Only {Format.Bytes(disk.Available)} free on {VolumeName}", "Open Headroom to see what you can clean.");
        }
        Notify();
    }

    public void SaveSettings()
    {
        Settings.Save();
        Notify();
    }
}
