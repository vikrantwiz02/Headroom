using System.Windows;
using System.Windows.Controls;

namespace Headroom.Views;

public partial class HeroPanel : UserControl
{
    public HeroPanel() => InitializeComponent();

    /// <summary>The window shows a bigger hero than the tray flyout.</summary>
    public bool Large
    {
        get => _large;
        set
        {
            _large = value;
            Panel.Padding = new Thickness(value ? 22 : 14);
            Panel.CornerRadius = new CornerRadius(value ? 18 : 14);
            Free.FontSize = value ? 42 : 30;
            FreeLabel.FontSize = value ? 17 : 14;
            FreeLabel.Margin = new Thickness(7, 0, 0, value ? 8 : 6);
            Status.FontSize = value ? 13 : 11.5;
            Cylinder.Height = value ? 44 : 30;
            Warn.FontSize = value ? 12 : 10.5;
            foreach (var t in Legend.Children.OfType<TextBlock>()) t.FontSize = value ? 12 : 10.5;
        }
    }
    bool _large;

    void Rescan_Click(object sender, RoutedEventArgs e) => _ = Ui.State.ScanAllAsync();

    void QuickClean_Click(object sender, RoutedEventArgs e) => Ui.RequestFromFlyoutOrWindow(Ui.State.QuickCleanItems, Large);
}
