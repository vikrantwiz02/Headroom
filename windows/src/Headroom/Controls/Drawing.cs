using System.Globalization;
using System.Windows;
using System.Windows.Media;
using Headroom.Core;
using Headroom.Services;
using Headroom.ViewModels;

namespace Headroom.Controls;

/// <summary>
/// The disk as a glass cylinder lying on its side. Used space fills from the left in layers (cleanable
/// layers are hatched), the glass on the right is free space, and the dashed mark shows the warning level.
/// Same design as StrataCylinder in the macOS app.
/// </summary>
public sealed class StrataCylinder : FrameworkElement
{
    public static readonly DependencyProperty SegmentsProperty = DependencyProperty.Register(nameof(Segments), typeof(IReadOnlyList<Segment>),
        typeof(StrataCylinder), new FrameworkPropertyMetadata(null, FrameworkPropertyMetadataOptions.AffectsRender));
    public static readonly DependencyProperty TotalProperty = DependencyProperty.Register(nameof(Total), typeof(long),
        typeof(StrataCylinder), new FrameworkPropertyMetadata(0L, FrameworkPropertyMetadataOptions.AffectsRender));
    public static readonly DependencyProperty WarnAtProperty = DependencyProperty.Register(nameof(WarnAt), typeof(long),
        typeof(StrataCylinder), new FrameworkPropertyMetadata(0L, FrameworkPropertyMetadataOptions.AffectsRender));

    public IReadOnlyList<Segment>? Segments { get => (IReadOnlyList<Segment>?)GetValue(SegmentsProperty); set => SetValue(SegmentsProperty, value); }
    public long Total { get => (long)GetValue(TotalProperty); set => SetValue(TotalProperty, value); }
    public long WarnAt { get => (long)GetValue(WarnAtProperty); set => SetValue(WarnAtProperty, value); }

    static readonly Brush Hatch = Palette.Hatch(0.5);

    public StrataCylinder()
    {
        ToolTip = "";
        MouseMove += (_, e) => ToolTip = Describe(e.GetPosition(this).X);
    }

    IEnumerable<(Segment Segment, double X, double Width)> Layout(double width)
    {
        double x = 0;
        foreach (var s in Segments ?? [])
        {
            if (s.Bytes <= 0 || Total <= 0) continue;
            var w = Math.Max(2, width * s.Bytes / Total);
            yield return (s, x, w);
            x += w;
        }
    }

    string Describe(double x)
    {
        foreach (var (s, sx, w) in Layout(ActualWidth))
            if (x >= sx && x < sx + w) return $"{s.Label}: {Format.Bytes(s.Bytes)}";
        var used = (Segments ?? []).Sum(s => s.Bytes);
        return $"Free: {Format.Bytes(Math.Max(0, Total - used))}";
    }

    protected override void OnRender(DrawingContext dc)
    {
        double w = ActualWidth, h = ActualHeight;
        if (w <= 0 || h <= 0) return;
        double cap = h * 0.36;
        var tube = new RectangleGeometry(new Rect(0, 0, w, h), cap / 2, h / 2);

        // Soft shadow cast on the panel.
        var shadow = new RadialGradientBrush(Color.FromArgb(110, 0, 0, 0), Color.FromArgb(0, 0, 0, 0));
        dc.DrawEllipse(shadow, null, new Point(w / 2 + w * 0.01, h * 1.02), w * 0.5, h * 0.22);

        // Glass tube: the free space.
        dc.DrawGeometry(new LinearGradientBrush(new GradientStopCollection
        {
            new(Color.FromArgb(41, 255, 255, 255), 0), new(Color.FromArgb(10, 255, 255, 255), 0.5), new(Color.FromArgb(26, 255, 255, 255), 1),
        }, 90), null, tube);

        // Layers of used space.
        dc.PushClip(tube);
        double fill = 0;
        Segment? last = null;
        var layout = Layout(w).ToList();
        for (var i = 0; i < layout.Count; i++)
        {
            var (s, x, sw) = layout[i];
            var rect = new Rect(x, 0, sw + 0.5, h);
            dc.DrawRectangle(new SolidColorBrush(s.Color), null, rect);
            if (s.Hatched) dc.DrawRectangle(Hatch, null, rect);
            if (i < layout.Count - 1) dc.DrawRectangle(new SolidColorBrush(Color.FromArgb(46, 0, 0, 0)), null, new Rect(x + sw - 1, 0, 1, h));
            fill = x + sw;
            last = s;
        }

        // Cylindrical shading and a specular highlight.
        dc.DrawRectangle(new LinearGradientBrush(new GradientStopCollection
        {
            new(Color.FromArgb(107, 255, 255, 255), 0), new(Color.FromArgb(20, 255, 255, 255), 0.28),
            new(Color.FromArgb(0, 0, 0, 0), 0.5), new(Color.FromArgb(77, 0, 0, 0), 1),
        }, 90), null, new Rect(0, 0, w, h));
        dc.Pop();

        // The surface where used space ends.
        if (last != null && fill > cap)
        {
            var cx = Math.Min(fill, w - cap);
            var face = new LinearGradientBrush(last.Color, Color.FromArgb(150, last.Color.R, last.Color.G, last.Color.B), 0);
            dc.DrawEllipse(face, new Pen(new SolidColorBrush(Color.FromArgb(90, 255, 255, 255)), 0.8), new Point(cx, h / 2), cap / 2, h / 2);
        }
        dc.DrawRectangle(new SolidColorBrush(Color.FromArgb(140, 255, 255, 255)), null, new Rect(cap * 1.1, h * 0.2 - 0.7, Math.Max(0, w - cap * 2.2), 1.4));

        // Glass end cap and outline.
        dc.DrawEllipse(new SolidColorBrush(Color.FromArgb(13, 255, 255, 255)), new Pen(new SolidColorBrush(Color.FromArgb(72, 255, 255, 255)), 1),
                       new Point(w - cap / 2, h / 2), cap / 2 - 0.5, h / 2 - 0.5);
        dc.DrawGeometry(null, new Pen(new SolidColorBrush(Color.FromArgb(56, 255, 255, 255)), 1), tube);

        // Warning level.
        if (Total > 0 && WarnAt > 0)
        {
            var wx = w * (1 - Math.Min(1, (double)WarnAt / Total));
            var pen = new Pen(new SolidColorBrush(Color.FromArgb(190, 255, 255, 255)), 1.2) { DashStyle = new DashStyle([2.2, 1.8], 0) };
            dc.DrawLine(pen, new Point(wx, -3), new Point(wx, h + 3));
        }
    }
}

/// <summary>How large one category is next to the biggest one.</summary>
public sealed class ProportionBar : FrameworkElement
{
    public static readonly DependencyProperty FractionProperty = DependencyProperty.Register(nameof(Fraction), typeof(double),
        typeof(ProportionBar), new FrameworkPropertyMetadata(0.0, FrameworkPropertyMetadataOptions.AffectsRender));
    public static readonly DependencyProperty FillProperty = DependencyProperty.Register(nameof(Fill), typeof(Brush),
        typeof(ProportionBar), new FrameworkPropertyMetadata(Brushes.Gray, FrameworkPropertyMetadataOptions.AffectsRender));
    public static readonly DependencyProperty TrackProperty = DependencyProperty.Register(nameof(Track), typeof(Brush),
        typeof(ProportionBar), new FrameworkPropertyMetadata(new SolidColorBrush(Color.FromArgb(20, 128, 128, 128)), FrameworkPropertyMetadataOptions.AffectsRender));

    public double Fraction { get => (double)GetValue(FractionProperty); set => SetValue(FractionProperty, value); }
    public Brush Fill { get => (Brush)GetValue(FillProperty); set => SetValue(FillProperty, value); }
    public Brush Track { get => (Brush)GetValue(TrackProperty); set => SetValue(TrackProperty, value); }

    protected override Size MeasureOverride(Size availableSize) => new(0, 3);

    protected override void OnRender(DrawingContext dc)
    {
        double w = ActualWidth, h = Math.Max(3, ActualHeight);
        dc.DrawRoundedRectangle(Track, null, new Rect(0, 0, w, h), h / 2, h / 2);
        var fw = Math.Max(3, w * Math.Clamp(Fraction, 0, 1));
        dc.DrawRoundedRectangle(Fill, null, new Rect(0, 0, fw, h), h / 2, h / 2);
    }
}

/// <summary>Free space over the last 30 days, with the warning level as a dashed line.</summary>
public sealed class TrendChart : FrameworkElement
{
    public static readonly DependencyProperty SamplesProperty = DependencyProperty.Register(nameof(Samples), typeof(IReadOnlyList<DiskSample>),
        typeof(TrendChart), new FrameworkPropertyMetadata(null, FrameworkPropertyMetadataOptions.AffectsRender));
    public static readonly DependencyProperty WarnGBProperty = DependencyProperty.Register(nameof(WarnGB), typeof(double),
        typeof(TrendChart), new FrameworkPropertyMetadata(20.0, FrameworkPropertyMetadataOptions.AffectsRender));
    public static readonly DependencyProperty LabelBrushProperty = DependencyProperty.Register(nameof(LabelBrush), typeof(Brush),
        typeof(TrendChart), new FrameworkPropertyMetadata(Brushes.Gray, FrameworkPropertyMetadataOptions.AffectsRender));

    public IReadOnlyList<DiskSample>? Samples { get => (IReadOnlyList<DiskSample>?)GetValue(SamplesProperty); set => SetValue(SamplesProperty, value); }
    public double WarnGB { get => (double)GetValue(WarnGBProperty); set => SetValue(WarnGBProperty, value); }
    public Brush LabelBrush { get => (Brush)GetValue(LabelBrushProperty); set => SetValue(LabelBrushProperty, value); }

    protected override void OnRender(DrawingContext dc)
    {
        var samples = Samples;
        if (samples == null || samples.Count < 2) return;
        double left = 40, bottom = 20, w = ActualWidth - left, h = ActualHeight - bottom;
        var max = Math.Max(samples.Max(s => s.Available / 1e9), WarnGB) * 1.15;
        var t0 = samples[0].Date; var span = Math.Max(1, (samples[^1].Date - t0).TotalSeconds);
        Point P(DiskSample s) => new(left + w * (s.Date - t0).TotalSeconds / span, h - h * (s.Available / 1e9) / max);

        var dpi = VisualTreeHelper.GetDpi(this).PixelsPerDip;
        void Label(string text, Point at)
        {
            var ft = new FormattedText(text, CultureInfo.CurrentCulture, FlowDirection.LeftToRight, new Typeface("Segoe UI"), 10.5, LabelBrush, dpi);
            dc.DrawText(ft, at);
        }

        var grid = new Pen(new SolidColorBrush(Color.FromArgb(28, 128, 128, 128)), 1);
        for (var i = 0; i <= 3; i++)
        {
            var y = h - h * i / 3;
            dc.DrawLine(grid, new Point(left, y), new Point(left + w, y));
            Label($"{max * i / 3:0}", new Point(4, y - 8));
        }
        Label(t0.ToString("d MMM"), new Point(left, h + 3));
        Label(samples[^1].Date.ToString("d MMM"), new Point(left + w - 40, h + 3));

        var color = Palette.CategoryColor(CategoryId.NextBuild);
        var area = new StreamGeometry();
        using (var g = area.Open())
        {
            g.BeginFigure(new Point(left, h), true, true);
            foreach (var s in samples) g.LineTo(P(s), true, true);
            g.LineTo(new Point(left + w, h), true, true);
        }
        dc.DrawGeometry(new LinearGradientBrush(Color.FromArgb(90, color.R, color.G, color.B), Color.FromArgb(0, color.R, color.G, color.B), 90), null, area);
        var line = new StreamGeometry();
        using (var g = line.Open())
        {
            g.BeginFigure(P(samples[0]), false, false);
            foreach (var s in samples.Skip(1)) g.LineTo(P(s), true, true);
        }
        dc.DrawGeometry(null, new Pen(new SolidColorBrush(color), 2) { LineJoin = PenLineJoin.Round }, line);

        var wy = h - h * WarnGB / max;
        dc.DrawLine(new Pen(Palette.Warning, 1) { DashStyle = new DashStyle([4, 3], 0) }, new Point(left, wy), new Point(left + w, wy));
    }
}

/// <summary>Space freed per day, stacked by category.</summary>
public sealed class DayBarsChart : FrameworkElement
{
    public static readonly DependencyProperty BarsProperty = DependencyProperty.Register(nameof(Bars), typeof(IReadOnlyList<DayBar>),
        typeof(DayBarsChart), new FrameworkPropertyMetadata(null, FrameworkPropertyMetadataOptions.AffectsRender));
    public static readonly DependencyProperty LabelBrushProperty = DependencyProperty.Register(nameof(LabelBrush), typeof(Brush),
        typeof(DayBarsChart), new FrameworkPropertyMetadata(Brushes.Gray, FrameworkPropertyMetadataOptions.AffectsRender));

    public IReadOnlyList<DayBar>? Bars { get => (IReadOnlyList<DayBar>?)GetValue(BarsProperty); set => SetValue(BarsProperty, value); }
    public Brush LabelBrush { get => (Brush)GetValue(LabelBrushProperty); set => SetValue(LabelBrushProperty, value); }

    protected override void OnRender(DrawingContext dc)
    {
        var bars = Bars;
        if (bars == null || bars.Count == 0) return;
        double left = 40, bottom = 20, w = ActualWidth - left, h = ActualHeight - bottom;
        var max = Math.Max(1e-9, bars.Max(b => b.Parts.Sum(p => p.Bytes) / 1e9)) * 1.15;
        var start = DateTime.Now.Date.AddDays(-29);
        var slot = w / 30;
        var dpi = VisualTreeHelper.GetDpi(this).PixelsPerDip;
        void Label(string text, Point at) => dc.DrawText(new FormattedText(text, CultureInfo.CurrentCulture, FlowDirection.LeftToRight,
            new Typeface("Segoe UI"), 10.5, LabelBrush, dpi), at);

        var grid = new Pen(new SolidColorBrush(Color.FromArgb(28, 128, 128, 128)), 1);
        for (var i = 0; i <= 3; i++)
        {
            var y = h - h * i / 3;
            dc.DrawLine(grid, new Point(left, y), new Point(left + w, y));
            Label($"{max * i / 3:0.#}", new Point(4, y - 8));
        }
        Label(start.ToString("d MMM"), new Point(left, h + 3));
        Label("Today", new Point(left + w - 34, h + 3));

        foreach (var bar in bars)
        {
            var index = (bar.Day.Date - start).TotalDays;
            if (index < 0 || index > 29) continue;
            double y = h;
            foreach (var (color, bytes) in bar.Parts)
            {
                var bh = h * (bytes / 1e9) / max;
                dc.DrawRoundedRectangle(new SolidColorBrush(color), null, new Rect(left + index * slot + slot * 0.18, y - bh, slot * 0.64, bh), 2, 2);
                y -= bh;
            }
        }
    }
}
