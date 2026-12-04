using System.Windows;
using System.Windows.Media;

namespace Headroom.Controls;

/// <summary>Clips an element to a rounded rectangle that follows its size, so hover fills stay inside rounded cards.</summary>
public static class RoundedClip
{
    public static readonly DependencyProperty RadiusProperty = DependencyProperty.RegisterAttached(
        "Radius", typeof(double), typeof(RoundedClip), new PropertyMetadata(0.0, OnRadiusChanged));

    public static double GetRadius(DependencyObject d) => (double)d.GetValue(RadiusProperty);
    public static void SetRadius(DependencyObject d, double value) => d.SetValue(RadiusProperty, value);

    static void OnRadiusChanged(DependencyObject d, DependencyPropertyChangedEventArgs e)
    {
        if (d is not FrameworkElement element) return;
        element.SizeChanged -= Update;
        element.SizeChanged += Update;
        Apply(element);
    }

    static void Update(object sender, SizeChangedEventArgs e) => Apply((FrameworkElement)sender);

    static void Apply(FrameworkElement element)
    {
        var r = GetRadius(element);
        element.Clip = new RectangleGeometry(new Rect(0, 0, element.ActualWidth, element.ActualHeight), r, r);
    }
}
