using Headroom.Core;
using Headroom.ViewModels;

namespace Headroom;

/// <summary>Actions every view can trigger. Wired up once in App.</summary>
public static class Ui
{
    public static AppState State { get; set; } = null!;
    public static MainViewModel Vm { get; set; } = null!;
    public static Action<Route?> ShowWindow { get; set; } = _ => { };
    public static Action ShowSettings { get; set; } = () => { };
    public static Action HideFlyout { get; set; } = () => { };
    public static Action Quit { get; set; } = () => { };

    /// <summary>In the flyout: rebuildable items in one category go straight away; anything else asks inline.</summary>
    public static void RequestFromFlyout(IReadOnlyList<CleanableItem> items, bool forceConfirm = false)
    {
        if (items.Count == 0) return;
        if (forceConfirm || State.ShouldConfirm(items)) Vm.FlyoutPending = new PendingDelete(items);
        else _ = State.DeleteAsync(items);
    }

    /// <summary>In the window: the same rule, and several items always ask.</summary>
    public static void RequestFromWindow(IReadOnlyList<CleanableItem> items)
    {
        if (items.Count == 0) return;
        if (State.ShouldConfirm(items) || items.Count > 1) Vm.WindowPending = new PendingDelete(items);
        else _ = State.DeleteAsync(items);
    }

    public static void RequestFromFlyoutOrWindow(IReadOnlyList<CleanableItem> items, bool window)
    {
        if (window) RequestFromWindow(items); else RequestFromFlyout(items);
    }

    public static void Confirm(PendingDelete? pending, bool flyout)
    {
        if (pending == null) return;
        if (flyout) Vm.FlyoutPending = null; else Vm.WindowPending = null;
        _ = State.DeleteAsync(pending.Items);
    }

    public static void Reveal(CleanableItem item)
    {
        try { Services.Explorer.Reveal(item.Path); } catch { }
    }

    public static void CopyPaths(IEnumerable<CleanableItem> items)
    {
        try { System.Windows.Clipboard.SetText(string.Join(Environment.NewLine, items.Select(i => i.Path))); } catch { }
    }
}
