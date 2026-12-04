using System.Windows;
using System.Windows.Controls;
using Headroom.ViewModels;

namespace Headroom.Views;

public partial class CategoryCard : UserControl
{
    public CategoryCard() => InitializeComponent();

    CategoryViewModel Category => (CategoryViewModel)DataContext;
    static ItemViewModel Item(object sender) => (ItemViewModel)((FrameworkElement)sender).DataContext;

    void Header_Click(object sender, RoutedEventArgs e)
    {
        if (Category.HasItems) Category.IsExpanded = !Category.IsExpanded;
    }

    void CleanAll_Click(object sender, RoutedEventArgs e) => Ui.RequestFromFlyout(Category.Items.Select(i => i.Item).ToList());
    void Delete_Click(object sender, RoutedEventArgs e) => Ui.RequestFromFlyout([Item(sender).Item]);
    void Reveal_Click(object sender, RoutedEventArgs e) => Ui.Reveal(Item(sender).Item);
    void Copy_Click(object sender, RoutedEventArgs e) => Ui.CopyPaths([Item(sender).Item]);
    void ShowAll_Click(object sender, RoutedEventArgs e) => Ui.ShowWindow(new Route.Category(Category.Id));
}
