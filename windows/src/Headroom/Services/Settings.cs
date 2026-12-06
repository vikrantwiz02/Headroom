using System.Text.Json;
using Headroom.Core;

namespace Headroom.Services;

/// <summary>User settings, saved to %APPDATA%\Headroom\settings.json.</summary>
public sealed class Settings
{
    public List<string> ProjectRoots { get; set; } = DefaultRoots();
    /// <summary>Folders to watch, empty until the user adds one. Use AppState.WatchedRoots, which leaves out refused folders.</summary>
    public List<string> WatchedFolders { get; set; } = [];
    public int LowSpaceGB { get; set; } = 20;
    public bool AutoCleanGoTemp { get; set; } = true;
    public bool AutoCleanWhenLow { get; set; }
    public bool ShowFreeInTray { get; set; } = true;
    public bool NotifyAfterAutoClean { get; set; } = true;
    public DateTime? LastAutoClean { get; set; }
    public DateTime? LastLowSpaceClean { get; set; }
    public DateTime? LastWarned { get; set; }
    public bool HasLaunchedBefore { get; set; }

    public long LowSpaceBytes => LowSpaceGB * 1_000_000_000L;

    static string FilePath => Path.Combine(AppData.Folder, "settings.json");
    static readonly JsonSerializerOptions Options = new() { WriteIndented = true };

    public static List<string> DefaultRoots()
    {
        var home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        string[] names = ["Documents", "source", "Projects", "code", "src", "dev", "GitHub", "workspace", "repos", "Developer"];
        return names.Select(n => Path.Combine(home, n)).Where(Directory.Exists).ToList();
    }

    public static Settings Load()
    {
        try
        {
            if (File.Exists(FilePath)) return JsonSerializer.Deserialize<Settings>(File.ReadAllText(FilePath), Options) ?? new Settings();
        }
        catch { }
        return new Settings();
    }

    public void Save()
    {
        try
        {
            Directory.CreateDirectory(AppData.Folder);
            File.WriteAllText(FilePath, JsonSerializer.Serialize(this, Options));
        }
        catch { }
    }
}
