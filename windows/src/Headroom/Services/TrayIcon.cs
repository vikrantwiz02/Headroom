using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Text;
using System.Runtime.InteropServices;
using Headroom.Core;
using Forms = System.Windows.Forms;

namespace Headroom.Services;

/// <summary>The notification-area icon. Shows free GB inside the icon, like the macOS menu bar shows "77 GB".</summary>
public sealed class TrayIcon : IDisposable
{
    readonly Forms.NotifyIcon _icon = new();
    Icon? _current;
    string _lastKey = "";

    public TrayIcon(Action toggleFlyout, Action openWindow, Action quickClean, Action openSettings, Action quit)
    {
        var menu = new Forms.ContextMenuStrip();
        menu.Items.Add("Open Headroom", null, (_, _) => openWindow());
        menu.Items.Add("Quick clean…", null, (_, _) => quickClean());
        menu.Items.Add("Settings", null, (_, _) => openSettings());
        menu.Items.Add(new Forms.ToolStripSeparator());
        menu.Items.Add("Quit Headroom", null, (_, _) => quit());
        _icon.ContextMenuStrip = menu;
        _icon.MouseClick += (_, e) => { if (e.Button == Forms.MouseButtons.Left) toggleFlyout(); };
        _icon.Text = "Headroom";
        _icon.Visible = true;
    }

    public void Update(DiskStatus? disk, SpaceLevel level, bool showNumber, string volume)
    {
        var gb = disk is { } d ? (int)Math.Round(d.Available / 1e9) : -1;
        var key = $"{gb}|{level}|{showNumber}";
        _icon.Text = disk is { } dd ? Truncate($"Headroom: {Format.Bytes(dd.Available)} free on {volume}") : "Headroom";
        if (key == _lastKey) return;
        _lastKey = key;
        var icon = Draw(showNumber && gb >= 0 ? gb : null, level);
        _icon.Icon = icon;
        _current?.Dispose();
        _current = icon;
    }

    public void Notify(string title, string text) => _icon.ShowBalloonTip(6000, title, text, Forms.ToolTipIcon.None);

    static string Truncate(string s) => s.Length > 63 ? s[..63] : s;

    [DllImport("user32.dll")] static extern bool DestroyIcon(IntPtr handle);

    /// <summary>A rounded tile in the hero colour with the free GB number, or a small cylinder when no number is shown.</summary>
    static Icon Draw(int? gb, SpaceLevel level)
    {
        var size = Forms.SystemInformation.SmallIconSize.Width * 2;
        using var bitmap = new Bitmap(size, size);
        using (var g = Graphics.FromImage(bitmap))
        {
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.TextRenderingHint = TextRenderingHint.AntiAliasGridFit;
            var fill = level switch
            {
                SpaceLevel.Low => Color.FromArgb(0xC2, 0x84, 0x1E),
                SpaceLevel.Critical => Color.FromArgb(0xC2, 0x3B, 0x32),
                _ => Color.FromArgb(0x18, 0x4A, 0x55),
            };
            using var path = RoundedRect(new RectangleF(0, 0, size - 1, size - 1), size * 0.24f);
            using (var brush = new SolidBrush(fill)) g.FillPath(brush, path);
            if (gb is { } n)
            {
                var text = n > 999 ? "1k+" : n.ToString();
                var fontSize = size * (text.Length <= 2 ? 0.58f : 0.44f);
                using var font = new Font("Segoe UI", fontSize, FontStyle.Bold, GraphicsUnit.Pixel);
                var format = new StringFormat { Alignment = StringAlignment.Center, LineAlignment = StringAlignment.Center };
                g.DrawString(text, font, Brushes.White, new RectangleF(0, size * 0.04f, size, size), format);
            }
            else
            {
                // Strata: three layers and headroom above.
                float pad = size * 0.22f, w = size - pad * 2, h = size * 0.12f;
                Color[] layers = [Color.FromArgb(0x7F, 0x8A, 0x97), Color.FromArgb(0xE0, 0xAE, 0x4F), Color.FromArgb(0x5B, 0xBF, 0xB1)];
                for (var i = 0; i < layers.Length; i++)
                    using (var b = new SolidBrush(layers[i])) g.FillRectangle(b, pad, size - pad - (i + 1) * (h + 1), w, h);
            }
        }
        var handle = bitmap.GetHicon();
        var icon = (Icon)Icon.FromHandle(handle).Clone();
        DestroyIcon(handle);
        return icon;
    }

    static GraphicsPath RoundedRect(RectangleF r, float radius)
    {
        var path = new GraphicsPath();
        var d = radius * 2;
        path.AddArc(r.X, r.Y, d, d, 180, 90);
        path.AddArc(r.Right - d, r.Y, d, d, 270, 90);
        path.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
        path.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
        path.CloseFigure();
        return path;
    }

    public void Dispose()
    {
        _icon.Visible = false;
        _icon.Dispose();
        _current?.Dispose();
    }
}
