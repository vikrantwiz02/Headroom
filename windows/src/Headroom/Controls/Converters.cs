using System.Globalization;
using System.Windows;
using System.Windows.Data;

namespace Headroom.Controls;

public static class Converters
{
    public static readonly IValueConverter Not = new Lambda(v => v is bool b ? !b : v);
    public static readonly IValueConverter VisibleIfFalse = new Lambda(v => v is true ? Visibility.Collapsed : Visibility.Visible);
    public static readonly IValueConverter VisibleIfNotEmpty = new Lambda(v => v is string s && s.Length > 0 ? Visibility.Visible : Visibility.Collapsed);
    public static readonly IValueConverter ChevronAngle = new Lambda(v => v is true ? 90.0 : 0.0);

    sealed class Lambda(Func<object?, object?> convert) : IValueConverter
    {
        public object? Convert(object? value, Type targetType, object? parameter, CultureInfo culture) => convert(value);
        public object? ConvertBack(object? value, Type targetType, object? parameter, CultureInfo culture) => convert(value);
    }
}
