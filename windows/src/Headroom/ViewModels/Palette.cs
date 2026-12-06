using System.Windows;
using System.Windows.Media;
using Headroom.Core;

namespace Headroom.ViewModels;

/// <summary>Colours shared with the macOS app (see spec/README.md).</summary>
public static class Palette
{
    public static bool Dark { get; set; }

    public static Color Hex(uint hex, byte alpha = 255) => Color.FromArgb(alpha, (byte)(hex >> 16), (byte)(hex >> 8), (byte)hex);

    static SolidColorBrush Frozen(Color c)
    {
        var b = new SolidColorBrush(c);
        b.Freeze();
        return b;
    }

    public static Color CategoryColor(CategoryId id) => id switch
    {
        CategoryId.GoTemp => Hex(Dark ? 0xC48AB3u : 0x8C4F7Au),          // plum
        CategoryId.NextBuild => Hex(Dark ? 0x5BBFB1u : 0x2F8A7Fu),       // sea glass
        CategoryId.GoCache => Hex(Dark ? 0x9C92D6u : 0x6A5FA8u),         // violet
        CategoryId.GoModules => Hex(Dark ? 0x7FB0DEu : 0x4D7FB0u),       // lake
        CategoryId.PackageCaches => Hex(Dark ? 0x86A0C8u : 0x55709Au),   // slate
        CategoryId.TempFiles => Hex(Dark ? 0x6CC0E6u : 0x3F8FB8u),       // glacier
        CategoryId.NodeModules => Hex(Dark ? 0xE0AE4Fu : 0xB7821Fu),     // ochre
        CategoryId.PythonEnvs => Hex(Dark ? 0x7E9BE0u : 0x3A5BA0u),      // cobalt
        CategoryId.AppCaches => Hex(Dark ? 0xE48A6Cu : 0xB3563Au),       // rust
        CategoryId.ToolCaches => Hex(Dark ? 0xB2C26Au : 0x7C8A3Au),      // moss
        CategoryId.RecycleBin => Hex(Dark ? 0xC2A07Fu : 0x8A6A4Eu),      // sandstone
        CategoryId.LargeDownloads => Hex(Dark ? 0xDB86A5u : 0xA34E6Eu),  // rose quartz
        CategoryId.WatchedFolders => Hex(Dark ? 0xBDAA6Au : 0x80713Au),  // bronze
        _ => Colors.Gray,
    };

    public static Brush CategoryBrush(CategoryId id) => Frozen(CategoryColor(id));

    /// <summary>Icon tile: the category colour as a soft vertical gradient.</summary>
    public static Brush CategoryTile(CategoryId id)
    {
        var c = CategoryColor(id);
        var light = Color.FromArgb(255, (byte)Math.Min(255, c.R + 28), (byte)Math.Min(255, c.G + 28), (byte)Math.Min(255, c.B + 28));
        var b = new LinearGradientBrush(light, c, new Point(0, 0), new Point(0, 1));
        b.Freeze();
        return b;
    }

    /// <summary>Segoe Fluent Icons / Segoe MDL2 Assets glyphs.</summary>
    public static string Glyph(CategoryId id) => id switch
    {
        CategoryId.GoTemp => "",          // cloud
        CategoryId.NextBuild => "",       // library (stacked)
        CategoryId.GoCache => "",         // package
        CategoryId.GoModules => "",       // download
        CategoryId.PackageCaches => "",   // folder
        CategoryId.TempFiles => "",       // clock
        CategoryId.NodeModules => "",     // code
        CategoryId.PythonEnvs => "\uE756", // command prompt
        CategoryId.AppCaches => "",       // all apps
        CategoryId.ToolCaches => "",      // repair
        CategoryId.RecycleBin => "",      // delete
        CategoryId.LargeDownloads => "",  // open file
        CategoryId.WatchedFolders => "\uE890", // view
        _ => "",
    };

    public static readonly Color OtherLayer = Hex(0x7F8A97);

    public static Brush HeroGradient(SpaceLevel level)
    {
        var (top, bottom) = level switch
        {
            SpaceLevel.Low => (0x6A4512u, 0x3E2809u),
            SpaceLevel.Critical => (0x6E2019u, 0x3F100Cu),
            _ => (0x184A55u, 0x0E2C33u),
        };
        var b = new LinearGradientBrush(Hex(top), Hex(bottom), new Point(0, 0), new Point(1, 1));
        b.Freeze();
        return b;
    }

    public static Color HeroAccent(SpaceLevel level) => level switch
    {
        SpaceLevel.Low => Hex(0xF5C46B),
        SpaceLevel.Critical => Hex(0xFF9A8C),
        _ => Hex(0x8FE3D2),
    };

    public static Brush Success => Frozen(Hex(Dark ? 0x5BC394u : 0x2E7D5Bu));
    public static Brush Warning => Frozen(Hex(Dark ? 0xE9A23Bu : 0xB86E00u));

    /// <summary>Diagonal stripes that mark cleanable space.</summary>
    public static Brush Hatch(double alpha = 0.5)
    {
        var pen = new Pen(new SolidColorBrush(Color.FromArgb((byte)(alpha * 255), 255, 255, 255)), 1.1);
        var drawing = new GeometryDrawing(null, pen, Geometry.Parse("M0,6 L6,0 M-1,1 L1,-1 M5,7 L7,5"));
        var brush = new DrawingBrush(drawing)
        {
            TileMode = TileMode.Tile,
            Viewport = new Rect(0, 0, 6, 6),
            ViewportUnits = BrushMappingMode.Absolute,
            Viewbox = new Rect(0, 0, 6, 6),
            ViewboxUnits = BrushMappingMode.Absolute,
        };
        brush.Freeze();
        return brush;
    }
}
