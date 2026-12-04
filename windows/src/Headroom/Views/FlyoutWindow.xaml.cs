using System.Windows;
using Headroom.Services;

namespace Headroom.Views;

/// <summary>The tray flyout: the Windows counterpart of the macOS menu bar dashboard.</summary>
public partial class FlyoutWindow : Window
{
    public FlyoutWindow()
    {
        InitializeComponent();
        Deactivated += (_, _) => { if (!KeepOpen) Hide(); };
        SizeChanged += (_, _) => PlaceNearTray();
    }

    /// <summary>Set while rendering snapshots, so losing focus doesn't hide the window.</summary>
    public bool KeepOpen { get; set; }

    public void ShowNearTray()
    {
        Ui.State.RefreshIfStale();
        List.MaxHeight = Math.Max(260, Math.Min(560, SystemParameters.WorkArea.Height - 360));
        Show();
        PlaceNearTray();
        Activate();
        SystemTheme.StyleWindow(this, ViewModels.Palette.Dark, rounded: false);
    }

    /// <summary>Bottom-right above the taskbar, or top-right if the taskbar is at the top.</summary>
    void PlaceNearTray()
    {
        var area = SystemParameters.WorkArea;
        Left = area.Right - ActualWidth - 4;
        Top = area.Top > 0 ? area.Top + 4 : area.Bottom - ActualHeight - 4;
    }

    void DismissBanner_Click(object sender, RoutedEventArgs e) => Ui.State.Banner = null;
    void CancelPending_Click(object sender, RoutedEventArgs e) => Ui.Vm.FlyoutPending = null;
    void ConfirmPending_Click(object sender, RoutedEventArgs e) => Ui.Confirm(Ui.Vm.FlyoutPending, flyout: true);
    void ClearSelection_Click(object sender, RoutedEventArgs e) => Ui.State.ClearSelection();
    void DeleteSelection_Click(object sender, RoutedEventArgs e) => Ui.RequestFromFlyout(Ui.State.SelectedItems, forceConfirm: true);
    void OpenWindow_Click(object sender, RoutedEventArgs e) => Ui.ShowWindow(null);
    void Settings_Click(object sender, RoutedEventArgs e) => Ui.ShowSettings();
    void Quit_Click(object sender, RoutedEventArgs e) => Ui.Quit();
}
