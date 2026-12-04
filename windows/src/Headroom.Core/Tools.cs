using System.Diagnostics;

namespace Headroom.Core;

public static class DirectorySize
{
    static readonly EnumerationOptions Walk = new()
    {
        RecurseSubdirectories = true,
        IgnoreInaccessible = true,
        AttributesToSkip = FileAttributes.ReparsePoint, // never follow links or junctions
        ReturnSpecialDirectories = false,
    };

    /// <summary>Total size of every file under <paramref name="path"/>, not following links.</summary>
    public static long Of(string path)
    {
        try
        {
            if (File.Exists(path)) return new FileInfo(path).Length;
            if (!Directory.Exists(path)) return 0;
            long total = 0;
            foreach (var file in new DirectoryInfo(path).EnumerateFiles("*", Walk))
            {
                try { total += file.Length; } catch (IOException) { }
            }
            return total;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return 0; }
    }
}

/// <summary>Finds developer tools even when PATH is incomplete, e.g. when started at login.</summary>
public sealed class ToolLocator
{
    public ToolLocator(Locations? locations = null) => Locations = locations ?? new Locations();

    public Locations Locations { get; }

    public IEnumerable<string> SearchDirectories
    {
        get
        {
            var path = Environment.GetEnvironmentVariable("PATH") ?? "";
            foreach (var dir in path.Split(System.IO.Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries)) yield return dir;
            var programFiles = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
            yield return System.IO.Path.Combine(programFiles, "Go", "bin");
            yield return System.IO.Path.Combine(programFiles, "dotnet");
            yield return System.IO.Path.Combine(programFiles, "nodejs");
            yield return System.IO.Path.Combine(Locations.Home, "go", "bin");
            yield return System.IO.Path.Combine(Locations.Home, "scoop", "shims");
            yield return System.IO.Path.Combine(Locations.LocalAppData, "pnpm");
            yield return System.IO.Path.Combine(Locations.RoamingAppData, "npm");
            yield return "/opt/homebrew/bin";
            yield return "/usr/local/bin";
        }
    }

    public string? Find(string name)
    {
        string[] extensions = OperatingSystem.IsWindows() ? [".exe", ".cmd", ".bat"] : [""];
        foreach (var dir in SearchDirectories)
        {
            foreach (var ext in extensions)
            {
                var candidate = System.IO.Path.Combine(dir, name + ext);
                if (File.Exists(candidate)) return candidate;
            }
        }
        return null;
    }
}

public static class Shell
{
    public sealed record Output(int ExitCode, string Text);

    public static Output Run(string executable, IEnumerable<string> arguments, TimeSpan? timeout = null)
    {
        var info = new ProcessStartInfo(executable)
        {
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            UseShellExecute = false,
            CreateNoWindow = true,
        };
        foreach (var a in arguments) info.ArgumentList.Add(a);
        using var process = Process.Start(info) ?? throw new InvalidOperationException($"Could not start {executable}.");
        var stdout = process.StandardOutput.ReadToEndAsync();
        _ = process.StandardError.ReadToEndAsync();
        if (!process.WaitForExit(timeout ?? TimeSpan.FromMinutes(10)))
        {
            try { process.Kill(entireProcessTree: true); } catch { }
            return new Output(-1, "");
        }
        return new Output(process.ExitCode, stdout.Result);
    }

    public static bool IsProcessRunning(string name) => Process.GetProcessesByName(name).Length > 0;
}
