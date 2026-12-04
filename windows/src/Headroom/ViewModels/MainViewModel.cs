using System.Collections.ObjectModel;
using System.Windows.Media;
using Headroom.Core;
using Headroom.Services;

namespace Headroom.ViewModels;

public sealed record Segment(string Label, long Bytes, Color Color, bool Hatched);

/// <summary>A delete waiting for the user to confirm it.</summary>
public sealed class PendingDelete(IReadOnlyList<CleanableItem> items)
{
    public IReadOnlyList<CleanableItem> Items { get; } = items;
    public long Bytes => Items.Sum(i => i.Bytes);
    public bool TrashOnly => Items.All(i => i.Action == ActionKind.MoveToRecycleBin);

    public string Title
    {
        get
        {
            var what = Items.Count == 1 ? $"“{Items[0].Name}”" : Format.Plural(Items.Count, "item");
            return TrashOnly ? $"Move {what} ({Format.Bytes(Bytes)}) to the Recycle Bin?" : $"Delete {what} ({Format.Bytes(Bytes)})?";
        }
    }

    public string ActionTitle => TrashOnly ? "Move to Recycle Bin" : $"Delete {Format.Bytes(Bytes)}";

    /// <summary>One line per category, saying what the delete costs.</summary>
    public IReadOnlyList<string> Consequences
    {
        get
        {
            var lines = Categories.All.Where(c => Items.Any(i => i.Category == c)).Select(c => $"• {c.Title()}: {c.Consequence()}").ToList();
            if (!TrashOnly) lines.Add("Deleted items do not go to the Recycle Bin.");
            return lines;
        }
    }
}

public sealed class ItemViewModel(AppState state, CleanableItem item) : Observable
{
    public CleanableItem Item { get; private set; } = item;
    public void Update(CleanableItem item) { Item = item; RaiseAll(); }

    public string Name => state.DisplayName(Item);
    public string Location => Format.Abbreviate(Item.Detail ?? Path.GetDirectoryName(Item.Path));
    public long Bytes => Item.Bytes;
    public string SizeText => Format.Bytes(Item.Bytes);
    public DateTime SortDate => Item.LastUsed ?? DateTime.MinValue;
    public string AgeText => Item.Action == ActionKind.RunCommand ? $"via {Path.GetFileNameWithoutExtension(Item.Command)} {Item.Arguments?.FirstOrDefault()}" : Format.Age(Item.LastUsed);
    public string LastUsedText => Item.LastUsed is { } d ? Format.Relative(d) : "–";
    public bool IsInUse => state.IsInUse(Item);
    public bool IsRecycle => Item.Action == ActionKind.MoveToRecycleBin;
    public string TrashTip => IsRecycle ? "Move to Recycle Bin" : "Delete this one";
    public bool IsBusy => state.Busy.Contains(Item.Category);
    public string CategoryTitle => Item.Category.Title();
    public Brush Tile => Palette.CategoryTile(Item.Category);
    public string Glyph => Palette.Glyph(Item.Category);

    public bool IsSelected
    {
        get => state.Selection.Contains(Item.Id);
        set => state.SetSelected([Item], value);
    }

    public void Refresh() => RaiseAll();
}

public sealed class CategoryViewModel : Observable
{
    readonly AppState _state;
    readonly Dictionary<string, ItemViewModel> _items = new(StringComparer.OrdinalIgnoreCase);
    const int PreviewLimit = 6;

    public CategoryViewModel(AppState state, CategoryId id)
    {
        _state = state;
        Id = id;
    }

    public CategoryId Id { get; }
    public string Title => Id.Title();
    public string Summary => Id.Summary();
    public string Consequence => Id.Consequence();
    public bool IsReview => Id.Tier() == Tier.Review;
    public Brush Color => Palette.CategoryBrush(Id);
    public Brush Tile => Palette.CategoryTile(Id);
    public string Glyph => Palette.Glyph(Id);

    public ObservableCollection<ItemViewModel> Items { get; } = new();
    public ObservableCollection<ItemViewModel> Preview { get; } = new();

    public long Total => _state.Total(Id);
    public string SizeText => Format.Bytes(Total);
    public bool IsEmpty => Items.Count == 0;
    public bool HasItems => Items.Count > 0;
    public bool IsScanning => _state.Scanning.Contains(Id) && Items.Count == 0;
    public bool IsBusy => _state.Busy.Contains(Id);
    public bool ShowCheck => IsEmpty && !IsScanning && _state.HasScanned(Id);
    public bool ShowSize => !IsEmpty;
    public double Fraction { get; private set; }
    public double ShareOfCleanable { get; private set; }
    public int SelectedCount => Items.Count(i => i.IsSelected);
    public bool HasSelected => SelectedCount > 0;
    public string SelectedText => $"{SelectedCount} selected";
    public bool HasMore => Items.Count > PreviewLimit;
    public string ShowAllText => $"Show all {Items.Count} in the Headroom window";
    public string CleanAllText => IsBusy ? "Cleaning…" : $"Clean all {SizeText}";
    public string CountText => Format.Plural(Items.Count, "item");

    public bool? AllSelected
    {
        get => Items.Count > 0 && Items.All(i => i.IsSelected) ? true : SelectedCount > 0 ? null : false;
        // Clicking selects everything unless everything is already selected.
        set => _state.SetSelected(Items.Select(i => i.Item), SelectedCount < Items.Count);
    }

    public string Subtitle
    {
        get
        {
            if (Items.Count == 0)
            {
                if (IsScanning) return "Checking…";
                if (Id == CategoryId.GoTemp && _state.Settings.LastAutoClean is { } last) return $"All clean. Last checked {Format.Relative(last)}.";
                return "Nothing to clean";
            }
            return Items.Count == 1 ? Summary : $"{CountText} · {Summary}";
        }
    }

    public bool IsCurrent => _state.Route is Route.Category c && c.Id == Id;

    bool _expanded;
    public bool IsExpanded
    {
        get => _expanded && HasItems;
        set { _expanded = value; Raise(); }
    }

    public void Refresh(long biggest, long cleanable)
    {
        var items = _state.Items(Id);
        var desired = items.Select(i =>
        {
            if (_items.TryGetValue(i.Id, out var vm)) { vm.Update(i); return vm; }
            vm = new ItemViewModel(_state, i);
            _items[i.Id] = vm;
            return vm;
        }).ToList();
        foreach (var gone in _items.Keys.Except(items.Select(i => i.Id), StringComparer.OrdinalIgnoreCase).ToList()) _items.Remove(gone);
        Items.Sync(desired);
        Preview.Sync(desired.Take(PreviewLimit).ToList());
        foreach (var vm in desired) vm.Refresh();
        Fraction = biggest > 0 ? (double)Total / biggest : 0;
        ShareOfCleanable = cleanable > 0 ? (double)Total / cleanable : 0;
        RaiseAll();
    }
}

public sealed class TierViewModel(Tier tier) : Observable
{
    public string Title => tier switch { Tier.Automatic => "Cleans itself", Tier.OneClick => "Rebuilt automatically", _ => "Review first" };
    public string Note => tier switch
    {
        Tier.Automatic => "Removed every day without asking",
        Tier.OneClick => "Your tools recreate these when needed",
        _ => "You choose what goes",
    };
    public ObservableCollection<CategoryViewModel> Categories { get; } = new();
    public ObservableCollection<CategoryViewModel> Visible { get; } = new();
    public bool IsVisible => Visible.Count > 0;
    public void Changed() => RaiseAll();
}

public sealed record HistoryRow(string Title, string Detail, string When, string Size, Brush Tile, string Glyph);
public sealed record DayBar(DateTime Day, IReadOnlyList<(Color Color, long Bytes)> Parts);

/// <summary>Everything the flyout and the window show. One instance, refreshed whenever the state changes.</summary>
public sealed class MainViewModel : Observable
{
    public MainViewModel(AppState state)
    {
        State = state;
        All = Categories.All.Select(id => new CategoryViewModel(state, id)).ToList();
        Tiers = Enum.GetValues<Tier>().Select(t =>
        {
            var vm = new TierViewModel(t);
            foreach (var c in All.Where(c => c.Id.Tier() == t)) vm.Categories.Add(c);
            return vm;
        }).ToList();
        state.Changed += Refresh;
        Refresh();
    }

    public AppState State { get; }
    public IReadOnlyList<CategoryViewModel> All { get; }
    public IReadOnlyList<TierViewModel> Tiers { get; }
    public CategoryViewModel Category(CategoryId id) => All.First(c => c.Id == id);

    // Hero

    public string FreeText => State.Disk is { } d ? Format.Bytes(d.Available) : "–";
    public string StatusLine
    {
        get
        {
            if (State.Disk is not { } d) return "Reading your disk…";
            var basis = $"of {Format.Bytes(d.Total)} on {State.VolumeName}";
            return State.Level switch { SpaceLevel.Low => "Running low · " + basis, SpaceLevel.Critical => "Almost full · " + basis, _ => basis };
        }
    }
    public Brush HeroGradient => Palette.HeroGradient(State.Level);
    public Brush HeroAccent => new SolidColorBrush(Palette.HeroAccent(State.Level));
    public IReadOnlyList<Segment> Segments { get; private set; } = [];
    public long DiskTotal => State.Disk?.Total ?? 0;
    public long WarnAt => State.Settings.LowSpaceBytes;
    public string WarnText => $"Warns below {State.Settings.LowSpaceGB} GB";
    public string LegendOther => State.Disk is { } d ? Format.Short(Math.Max(0, d.Used - State.ReclaimableBytes)) : "–";
    public string LegendCleanable => Format.Short(State.ReclaimableBytes);
    public string LegendFree => State.Disk is { } d ? Format.Short(d.Available) : "–";
    public bool IsScanning => State.IsScanning;
    public string RescanTip => State.IsScanning ? "Checking your disk…" : State.LastScan is { } l ? $"Checked {Format.Relative(l)}. Check again" : "Check again";
    public bool QuickCleanBusy => State.QuickCleanItems.Any(i => State.Busy.Contains(i.Category));
    public bool CanQuickClean => State.QuickCleanBytes > 0 && !QuickCleanBusy;
    public string QuickCleanText => QuickCleanBusy ? "Cleaning…" : State.QuickCleanBytes > 0 ? $"Quick clean {Format.Bytes(State.QuickCleanBytes)}" : "Nothing to quick clean";

    // Lists

    public string EmptyNote
    {
        get
        {
            var empty = All.Where(c => c.Id.Tier() != Tier.Automatic && c.IsEmpty && !c.IsScanning).Select(c => c.Title).ToList();
            return empty.Count == 0 || State.LastScan == null ? "" : $"Nothing to clean in {JoinNatural(empty)}.";
        }
    }
    public bool HasEmptyNote => EmptyNote.Length > 0;
    public IReadOnlyList<CategoryViewModel> Chips => All.Where(c => c.Total > 0).OrderByDescending(c => c.Total).ToList();
    public IReadOnlyList<ItemViewModel> Largest { get; private set; } = [];

    // Selection and confirmation

    public bool HasSelection => State.Selection.Count > 0;
    public string SelectionCountText => $"{Format.Plural(State.SelectedItems.Count, "item")} selected";
    public string SelectionBytesText => Format.Bytes(State.SelectedBytes);

    PendingDelete? _flyoutPending;
    public PendingDelete? FlyoutPending { get => _flyoutPending; set { _flyoutPending = value; RaiseAll(); } }
    public bool HasFlyoutPending => _flyoutPending != null;
    public bool ShowSelectionBar => _flyoutPending == null && HasSelection;
    public bool ShowFooter => _flyoutPending == null && !HasSelection;

    PendingDelete? _windowPending;
    public PendingDelete? WindowPending { get => _windowPending; set { _windowPending = value; RaiseAll(); } }
    public bool HasWindowPending => _windowPending != null;

    public bool HasBanner => State.Banner != null;
    public string BannerText => State.Banner?.Text ?? "";
    public bool BannerSuccess => State.Banner?.Success ?? true;
    public string BannerGlyph => BannerSuccess ? "" : "";
    public Brush BannerBrush => BannerSuccess ? Palette.Success : Palette.Warning;

    public string FooterText => State.FreedThisMonth > 0
        ? $"Freed {Format.Bytes(State.FreedThisMonth)} in {DateTime.Now:MMMM}"
        : State.LastScan is { } l ? $"Checked {Format.Relative(l)}" : "Checking your disk…";

    // Window routing

    public bool IsOverview => State.Route is Route.Overview;
    public bool IsActivity => State.Route is Route.Activity;
    public bool IsCategoryPage => State.Route is Route.Category;
    public CategoryViewModel? Page => State.Route is Route.Category c ? Category(c.Id) : null;

    // Activity

    public string StatThisMonth => Format.Bytes(State.FreedThisMonth);
    public string StatAllTime => Format.Bytes(State.Entries.Sum(e => e.FreedBytes));
    public string StatAutomatic => Format.Bytes(State.Entries.Where(e => e.Automatic).Sum(e => e.FreedBytes));
    public string StatCount => State.Entries.Count.ToString();
    public IReadOnlyList<HistoryRow> History { get; private set; } = [];
    public bool HasHistory => History.Count > 0;
    public IReadOnlyList<DayBar> Bars { get; private set; } = [];
    public bool HasBars => Bars.Count > 0;
    public IReadOnlyList<DiskSample> Samples => State.Samples;
    public bool HasTrend => State.Samples.Count >= 2;
    public double LowSpaceGB => State.Settings.LowSpaceGB;

    public void Refresh()
    {
        var biggest = All.Select(c => State.Total(c.Id)).DefaultIfEmpty(0).Max();
        foreach (var c in All) c.Refresh(biggest, State.ReclaimableBytes);
        foreach (var t in Tiers)
        {
            t.Visible.Sync(t.Categories.Where(c => c.Total > 0 || c.IsScanning || c.Id.Tier() == Tier.Automatic).ToList());
            t.Changed();
        }

        var segments = new List<Segment>();
        if (State.Disk is { } disk)
        {
            var cleanable = All.Where(c => c.Total > 0).Select(c => new Segment(c.Title, c.Total, Palette.CategoryColor(c.Id), true)).ToList();
            segments.Add(new Segment("Apps, system and your files", Math.Max(0, disk.Used - cleanable.Sum(s => s.Bytes)), Palette.OtherLayer, false));
            segments.AddRange(cleanable);
        }
        Segments = segments;

        var largest = State.LargestItems;
        Largest = largest.Select(i => All.First(c => c.Id == i.Category).Items.FirstOrDefault(vm => vm.Item.Id == i.Id) ?? new ItemViewModel(State, i)).ToList();

        History = State.Entries.Take(60).Select(e =>
        {
            var id = e.CategoryId ?? CategoryId.GoTemp;
            var detail = new List<string> { e.Automatic ? "Automatic" : "By you" };
            if (e.ItemCount is { } n) detail.Add(Format.Plural(n, "item"));
            if (id == CategoryId.LargeDownloads) detail.Add("moved to the Recycle Bin");
            return new HistoryRow(id.Title(), string.Join(" · ", detail), e.Date.ToString("d MMM yyyy, HH:mm"), Format.Bytes(e.FreedBytes),
                                  Palette.CategoryTile(id), Palette.Glyph(id));
        }).ToList();

        Bars = State.Entries.Where(e => DateTime.Now - e.Date < TimeSpan.FromDays(30)).GroupBy(e => e.Date.Date).OrderBy(g => g.Key)
            .Select(g => new DayBar(g.Key, g.GroupBy(e => e.CategoryId ?? CategoryId.GoTemp)
                .Select(c => (Palette.CategoryColor(c.Key), c.Sum(e => e.FreedBytes))).ToList())).ToList();

        RaiseAll();
    }

    static string JoinNatural(IReadOnlyList<string> items) => items.Count switch
    {
        1 => items[0],
        2 => $"{items[0]} and {items[1]}",
        _ => string.Join(", ", items.Take(items.Count - 1)) + " and " + items[^1],
    };
}
