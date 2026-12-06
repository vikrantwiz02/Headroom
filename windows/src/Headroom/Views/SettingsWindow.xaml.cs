using System.Windows;
using Headroom.Services;

namespace Headroom.Views;

/// <summary>One folder in the "Folders to watch" list.</summary>
public sealed record WatchedRow(string Path, string Shown, string Note);

public partial class SettingsWindow : Window
{
    Settings S => Ui.State.Settings;

    public SettingsWindow()
    {
        InitializeComponent();
        SourceInitialized += (_, _) => SystemTheme.StyleWindow(this, ViewModels.Palette.Dark);
        Load();
    }

    void Load()
    {
        StartAtLogin.IsChecked = Services.StartAtLogin.IsEnabled;
        ShowFree.IsChecked = S.ShowFreeInTray;
        AutoGo.IsChecked = S.AutoCleanGoTemp;
        AutoLow.IsChecked = S.AutoCleanWhenLow;
        Notify.IsChecked = S.NotifyAfterAutoClean;
        WarnLabel.Text = $"Warn me when free space drops below {S.LowSpaceGB} GB";
        LastAuto.Text = S.LastAutoClean is { } d ? Format.Relative(d) : "Not yet";
        Roots.ItemsSource = S.ProjectRoots.Select(Format.Abbreviate).ToList();
        Watched.ItemsSource = S.WatchedFolders
            .Select(p => new WatchedRow(p, Format.Abbreviate(p), Ui.State.IsAllowedWatchedFolder(p) ? "" : "Ignored"))
            .ToList();
        Freed.Text = $"Freed this month: {Format.Bytes(Ui.State.FreedThisMonth)}";
        Version.Text = $"Headroom {typeof(App).Assembly.GetName().Version?.ToString(3)} · MIT License";
    }

    void Save()
    {
        S.ShowFreeInTray = ShowFree.IsChecked == true;
        S.AutoCleanGoTemp = AutoGo.IsChecked == true;
        S.AutoCleanWhenLow = AutoLow.IsChecked == true;
        S.NotifyAfterAutoClean = Notify.IsChecked == true;
        Ui.State.SaveSettings();
        Load();
    }

    void Changed_Click(object sender, RoutedEventArgs e) => Save();

    void StartAtLogin_Click(object sender, RoutedEventArgs e)
    {
        try { Services.StartAtLogin.Set(StartAtLogin.IsChecked == true); }
        catch (Exception ex) { MessageBox.Show(this, $"Windows refused the change: {ex.Message}", "Headroom"); }
        StartAtLogin.IsChecked = Services.StartAtLogin.IsEnabled;
    }

    void WarnDown_Click(object sender, RoutedEventArgs e) { S.LowSpaceGB = Math.Max(5, S.LowSpaceGB - 5); Save(); }
    void WarnUp_Click(object sender, RoutedEventArgs e) { S.LowSpaceGB = Math.Min(200, S.LowSpaceGB + 5); Save(); }

    void RemoveRoot_Click(object sender, RoutedEventArgs e)
    {
        var shown = (string)((FrameworkElement)sender).DataContext;
        S.ProjectRoots.RemoveAll(r => Format.Abbreviate(r) == shown);
        Save();
        _ = Ui.State.ScanAllAsync();
    }

    void AddRoot_Click(object sender, RoutedEventArgs e)
    {
        var dialog = new Microsoft.Win32.OpenFolderDialog { Multiselect = true, Title = "Choose folders that contain your code projects" };
        if (dialog.ShowDialog(this) != true) return;
        foreach (var folder in dialog.FolderNames)
            if (!S.ProjectRoots.Contains(folder, StringComparer.OrdinalIgnoreCase)) S.ProjectRoots.Add(folder);
        Save();
        _ = Ui.State.ScanAllAsync();
    }

    void RemoveWatched_Click(object sender, RoutedEventArgs e)
    {
        var row = (WatchedRow)((FrameworkElement)sender).DataContext;
        S.WatchedFolders.RemoveAll(r => r == row.Path);
        WatchMessage.Visibility = Visibility.Collapsed;
        Save();
        _ = Ui.State.ScanAllAsync();
    }

    void AddWatched_Click(object sender, RoutedEventArgs e)
    {
        var dialog = new Microsoft.Win32.OpenFolderDialog { Multiselect = true, ShowHiddenItems = true, Title = "Choose folders whose contents can be recreated" };
        if (dialog.ShowDialog(this) != true) return;
        var refused = new List<string>();
        var added = false;
        foreach (var folder in dialog.FolderNames)
        {
            if (!Ui.State.IsAllowedWatchedFolder(folder)) { refused.Add(Format.Abbreviate(folder)); continue; }
            if (S.WatchedFolders.Contains(folder, StringComparer.OrdinalIgnoreCase)) continue;
            S.WatchedFolders.Add(folder);
            added = true;
        }
        WatchMessage.Text = refused.Count == 0 ? ""
            : $"Not added: {string.Join(", ", refused)}. Headroom never watches system or personal folders, project, temp or cache folders, or a folder that contains one.";
        WatchMessage.Visibility = refused.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
        Save();
        if (added) _ = Ui.State.ScanAllAsync();
    }

    void Activity_Click(object sender, RoutedEventArgs e) => Ui.ShowWindow(new Route.Activity());
}
