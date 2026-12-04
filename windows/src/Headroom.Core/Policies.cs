using System.Text.Json;
using System.Text.Json.Serialization;

namespace Headroom.Core;

public sealed record DiskStatus(long Total, long Available)
{
    public long Used => Math.Max(0, Total - Available);

    /// <summary>Space on the drive that holds the user profile.</summary>
    public static DiskStatus? Current(string? path = null)
    {
        try
        {
            var root = System.IO.Path.GetPathRoot(path ?? Environment.GetFolderPath(Environment.SpecialFolder.UserProfile));
            if (string.IsNullOrEmpty(root)) return null;
            var drive = new DriveInfo(root);
            return new DiskStatus(drive.TotalSize, drive.AvailableFreeSpace);
        }
        catch { return null; }
    }

    public static string VolumeName(string? path = null)
    {
        try
        {
            var root = System.IO.Path.GetPathRoot(path ?? Environment.GetFolderPath(Environment.SpecialFolder.UserProfile)) ?? "C:\\";
            var drive = new DriveInfo(root);
            var label = string.IsNullOrWhiteSpace(drive.VolumeLabel) ? "Local Disk" : drive.VolumeLabel;
            return $"{label} ({root.TrimEnd('\\', '/')})";
        }
        catch { return "your disk"; }
    }
}

public enum SpaceLevel { Healthy, Low, Critical }

public static class Space
{
    public static SpaceLevel Level(long available, long lowThreshold) =>
        available < lowThreshold / 2 ? SpaceLevel.Critical : available < lowThreshold ? SpaceLevel.Low : SpaceLevel.Healthy;
}

public static class Schedule
{
    /// <summary>The automatic clean runs at most once per interval (20 hours by default).</summary>
    public static bool AutoCleanDue(DateTime? lastRun, DateTime now, TimeSpan? interval = null) =>
        lastRun is not { } last || now - last >= (interval ?? TimeSpan.FromHours(20));

    /// <summary>Warn about low space at most once per interval (12 hours), and only while it is low.</summary>
    public static bool ShouldWarn(SpaceLevel level, DateTime? lastWarned, DateTime now, TimeSpan? interval = null) =>
        level != SpaceLevel.Healthy && (lastWarned is not { } last || now - last >= (interval ?? TimeSpan.FromHours(12)));
}

public sealed record HistoryEntry(DateTime Date, string Category, long FreedBytes, bool Automatic, int? ItemCount = null)
{
    public Guid Id { get; init; } = Guid.NewGuid();
    [JsonIgnore] public CategoryId? CategoryId => Categories.FromSpecId(Category);
}

static class Json
{
    public static readonly JsonSerializerOptions Options = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        WriteIndented = false,
    };

    public static T? Load<T>(string path)
    {
        try { return File.Exists(path) ? JsonSerializer.Deserialize<T>(File.ReadAllText(path), Options) : default; }
        catch { return default; }
    }

    public static void Save<T>(string path, T value)
    {
        Directory.CreateDirectory(System.IO.Path.GetDirectoryName(path)!);
        var temp = path + ".tmp";
        File.WriteAllText(temp, JsonSerializer.Serialize(value, Options));
        File.Move(temp, path, overwrite: true);
    }
}

public static class AppData
{
    public static string Folder => System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Headroom");
}

/// <summary>Cleaning history, kept as a small JSON file.</summary>
public sealed class HistoryStore(string path, int limit = 300)
{
    public static string DefaultPath => System.IO.Path.Combine(AppData.Folder, "history.json");

    public List<HistoryEntry> Load() => Json.Load<List<HistoryEntry>>(path) ?? [];

    public List<HistoryEntry> Append(HistoryEntry entry)
    {
        var all = Load();
        all.Insert(0, entry);
        if (all.Count > limit) all.RemoveRange(limit, all.Count - limit);
        Json.Save(path, all);
        return all;
    }

    public static long FreedThisMonth(IEnumerable<HistoryEntry> entries, DateTime? now = null)
    {
        var at = now ?? DateTime.Now;
        return entries.Where(e => e.Date.Year == at.Year && e.Date.Month == at.Month).Sum(e => e.FreedBytes);
    }
}

public sealed record DiskSample(DateTime Date, long Available);

/// <summary>Keeps roughly one free-space sample per half hour for the last 30 days.</summary>
public sealed class SampleStore(string path, TimeSpan? maxAge = null, TimeSpan? minimumSpacing = null)
{
    readonly TimeSpan _maxAge = maxAge ?? TimeSpan.FromDays(30);
    readonly TimeSpan _spacing = minimumSpacing ?? TimeSpan.FromMinutes(25);

    public static string DefaultPath => System.IO.Path.Combine(AppData.Folder, "samples.json");

    public List<DiskSample> Load() => Json.Load<List<DiskSample>>(path) ?? [];

    public List<DiskSample> Record(long available, DateTime? now = null)
    {
        var at = now ?? DateTime.Now;
        var all = Load().Where(s => at - s.Date <= _maxAge).ToList();
        if (all.Count > 0 && at - all[^1].Date < _spacing) return all;
        all.Add(new DiskSample(at, available));
        Json.Save(path, all);
        return all;
    }
}
