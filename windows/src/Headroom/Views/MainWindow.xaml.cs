using System.ComponentModel;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Data;
using System.Windows.Input;
using Headroom.Services;
using Headroom.ViewModels;

namespace Headroom.Views;

public partial class MainWindow : Window
{
    public MainWindow()
    {
        InitializeComponent();
        DataContext = Ui.Vm;
        Ui.State.Changed += UpdateChrome;
        Closed += (_, _) => Ui.State.Changed -= UpdateChrome;
        SourceInitialized += (_, _) => SystemTheme.StyleWindow(this, Palette.Dark);
        InputBindings.Add(new KeyBinding(new Command(ToggleSidebar), Key.B, ModifierKeys.Control));
        UpdateChrome();
    }

    Route _lastRoute = new Route.Overview();

    void UpdateChrome()
    {
        var route = Ui.State.Route;
        PageTitle.Text = route switch { Route.Activity => "Activity", Route.Category c => Ui.Vm.Category(c.Id).Title, _ => "Overview" };
        OverviewSel.Background = route is Route.Overview ? (System.Windows.Media.Brush)FindResource("SelectedBackground") : null;
        ActivitySel.Background = route is Route.Activity ? (System.Windows.Media.Brush)FindResource("SelectedBackground") : null;
        if (route != _lastRoute)
        {
            _lastRoute = route;
            Search.Text = "";
            Table.SelectedItems.Clear();
            ApplyFilter();
        }
        UpdateSelectionButtons();
    }

    List<ItemViewModel> Selected => Table.SelectedItems.OfType<ItemViewModel>().ToList();

    void UpdateSelectionButtons()
    {
        var selected = Selected;
        DeleteSelected.IsEnabled = selected.Count > 0;
        RevealSelected.IsEnabled = selected.Count > 0;
        DeleteSelected.Content = selected.Count == 0 ? "Delete selected" : $"Delete {selected.Count} selected ({Format.Bytes(selected.Sum(i => i.Bytes))})";
    }

    void ApplyFilter()
    {
        if (Ui.Vm.Page is not { } page) return;
        var view = CollectionViewSource.GetDefaultView(page.Items);
        var text = Search.Text.Trim();
        view.Filter = text.Length == 0 ? null : o => o is ItemViewModel i &&
            (i.Name.Contains(text, StringComparison.OrdinalIgnoreCase) || i.Location.Contains(text, StringComparison.OrdinalIgnoreCase));
        if (view.SortDescriptions.Count == 0) view.SortDescriptions.Add(new SortDescription(nameof(ItemViewModel.Bytes), ListSortDirection.Descending));
    }

    void ToggleSidebar() => SidebarColumn.Width = SidebarColumn.Width.Value > 0 ? new GridLength(0) : new GridLength(256);

    void ToggleSidebar_Click(object sender, RoutedEventArgs e) => ToggleSidebar();
    void Overview_Click(object sender, RoutedEventArgs e) => Ui.State.Route = new Route.Overview();
    void Activity_Click(object sender, RoutedEventArgs e) => Ui.State.Route = new Route.Activity();
    void SidebarCategory_Click(object sender, RoutedEventArgs e) =>
        Ui.State.Route = new Route.Category(((CategoryViewModel)((FrameworkElement)sender).DataContext).Id);
    void Settings_Click(object sender, RoutedEventArgs e) => Ui.ShowSettings();
    void Rescan_Click(object sender, RoutedEventArgs e) => _ = Ui.State.ScanAllAsync();
    void DismissBanner_Click(object sender, RoutedEventArgs e) => Ui.State.Banner = null;
    void CancelPending_Click(object sender, RoutedEventArgs e) => Ui.Vm.WindowPending = null;
    void ConfirmPending_Click(object sender, RoutedEventArgs e) => Ui.Confirm(Ui.Vm.WindowPending, flyout: false);

    void RevealItem_Click(object sender, RoutedEventArgs e) => Ui.Reveal(((ItemViewModel)((FrameworkElement)sender).DataContext).Item);
    void DeleteItem_Click(object sender, RoutedEventArgs e) => Ui.RequestFromWindow([((ItemViewModel)((FrameworkElement)sender).DataContext).Item]);

    void CleanAllPage_Click(object sender, RoutedEventArgs e)
    {
        if (Ui.Vm.Page is { } page) Ui.RequestFromWindow(page.Items.Select(i => i.Item).ToList());
    }

    void DeleteSelected_Click(object sender, RoutedEventArgs e) => Ui.RequestFromWindow(Selected.Select(i => i.Item).ToList());
    void RevealSelected_Click(object sender, RoutedEventArgs e) { foreach (var i in Selected.Take(10)) Ui.Reveal(i.Item); }
    void CopySelected_Click(object sender, RoutedEventArgs e) => Ui.CopyPaths(Selected.Select(i => i.Item));
    void Search_TextChanged(object sender, TextChangedEventArgs e) => ApplyFilter();
    void Table_SelectionChanged(object sender, SelectionChangedEventArgs e) => UpdateSelectionButtons();

    void Table_DoubleClick(object sender, MouseButtonEventArgs e)
    {
        if (Table.SelectedItem is ItemViewModel item) Ui.Reveal(item.Item);
    }

    void Table_KeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key != Key.Delete || Selected.Count == 0) return;
        Ui.RequestFromWindow(Selected.Select(i => i.Item).ToList());
        e.Handled = true;
    }
}
