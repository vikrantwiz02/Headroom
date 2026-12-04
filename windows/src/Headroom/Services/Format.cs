namespace Headroom.Services;

public static class Format
{
    public static string Bytes(long value)
    {
        if (value <= 0) return "0 B";
        if (value >= 1_000_000_000) return $"{value / 1e9:0.00} GB";
        if (value >= 1_000_000) return $"{value / 1e6:0.0} MB";
        return $"{value / 1e3:0} KB";
    }

    /// <summary>Whole units for tight spaces: "111 GB", "766 MB".</summary>
    public static string Short(long value) =>
        value >= 1_000_000_000 ? $"{Math.Round(value / 1e9):0} GB" : value >= 1_000_000 ? $"{Math.Round(value / 1e6):0} MB" : Bytes(value);

    public static string Relative(DateTime date, DateTime? now = null)
    {
        var span = (now ?? DateTime.Now) - date;
        if (span.TotalSeconds < 60) return "just now";
        if (span.TotalMinutes < 60) return Plural((int)span.TotalMinutes, "minute") + " ago";
        if (span.TotalHours < 24) return Plural((int)span.TotalHours, "hour") + " ago";
        if (span.TotalDays < 14) return Plural((int)span.TotalDays, "day") + " ago";
        if (span.TotalDays < 60) return Plural((int)(span.TotalDays / 7), "week") + " ago";
        if (span.TotalDays < 730) return Plural((int)(span.TotalDays / 30), "month") + " ago";
        return Plural((int)(span.TotalDays / 365), "year") + " ago";
    }

    /// <summary>Short age for dense lists: "3d ago", "5w ago".</summary>
    public static string Age(DateTime? date, DateTime? now = null)
    {
        if (date is not { } d) return "–";
        var days = (int)((now ?? DateTime.Now) - d).TotalDays;
        return days switch
        {
            < 1 => "today",
            < 14 => $"{days}d ago",
            < 60 => $"{days / 7}w ago",
            < 730 => $"{days / 30}mo ago",
            _ => $"{days / 365}y ago",
        };
    }

    public static string Abbreviate(string? path)
    {
        if (string.IsNullOrEmpty(path)) return "";
        var home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        return path.StartsWith(home, StringComparison.OrdinalIgnoreCase) ? "~" + path[home.Length..] : path;
    }

    public static string Plural(int n, string singular, string? plural = null) => $"{n} {(n == 1 ? singular : plural ?? singular + "s")}";
}
