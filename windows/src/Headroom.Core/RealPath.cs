using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace Headroom.Core;

/// <summary>
/// What a path is on disk, as one canonical string. On Windows this is the final path from GetFinalPathNameByHandle:
/// 8.3 short names, junctions and symbolic links in every component are resolved and the <c>\\?\</c> prefix is removed.
/// Safety decisions compare these, never the text a path was written with.
/// </summary>
public static class RealPath
{
    const uint FileReadAttributes = 0x80;
    const uint FileShareAll = 0x1 | 0x2 | 0x4;
    const uint OpenExisting = 3;
    const uint FileFlagBackupSemantics = 0x02000000; // needed to open a folder
    const uint FileFlagOpenReparsePoint = 0x00200000; // open a link or junction itself, not its target

#pragma warning disable CS0649 // Filled in by GetFileInformationByHandle.
    [StructLayout(LayoutKind.Sequential)]
    struct ByHandleFileInformation
    {
        public uint FileAttributes;
        public uint CreationTimeLow, CreationTimeHigh, LastAccessTimeLow, LastAccessTimeHigh, LastWriteTimeLow, LastWriteTimeHigh;
        public uint VolumeSerialNumber;
        public uint FileSizeHigh, FileSizeLow;
        public uint NumberOfLinks;
        public uint FileIndexHigh, FileIndexLow;
    }
#pragma warning restore CS0649

#pragma warning disable SYSLIB1054 // The app uses DllImport throughout; these signatures need no custom marshalling.
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern SafeFileHandle CreateFileW(string lpFileName, uint dwDesiredAccess, uint dwShareMode, IntPtr lpSecurityAttributes,
                                             uint dwCreationDisposition, uint dwFlagsAndAttributes, IntPtr hTemplateFile);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern uint GetFinalPathNameByHandleW(SafeFileHandle hFile, char[] lpszFilePath, uint cchFilePath, uint dwFlags);

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool GetFileInformationByHandle(SafeFileHandle hFile, out ByHandleFileInformation lpFileInformation);
#pragma warning restore SYSLIB1054

    /// <summary>
    /// The final path of a file or folder, or null when nothing is there or it cannot be opened.
    /// Off Windows (where only the tests run) it is the full path of an existing item.
    /// </summary>
    public static string? Of(string? path)
    {
        try
        {
            if (string.IsNullOrWhiteSpace(path)) return null;
            var full = System.IO.Path.GetFullPath(path);
            if (!OperatingSystem.IsWindows())
                return File.Exists(full) || Directory.Exists(full) ? SafetyGuard.Normalize(full) : null;

            using var handle = CreateFileW(full, FileReadAttributes, FileShareAll, IntPtr.Zero, OpenExisting, FileFlagBackupSemantics, IntPtr.Zero);
            if (handle.IsInvalid) return null;
            var buffer = new char[1024];
            var length = GetFinalPathNameByHandleW(handle, buffer, (uint)buffer.Length, 0);
            if (length >= buffer.Length)
            {
                buffer = new char[length + 1];
                length = GetFinalPathNameByHandleW(handle, buffer, (uint)buffer.Length, 0);
            }
            if (length == 0 || length >= buffer.Length) return null;
            var final = StripPrefix(new string(buffer, 0, (int)length));
            // A volume without a drive letter comes back as Volume{guid}\...: not something to compare, so unknown.
            return System.IO.Path.IsPathFullyQualified(final) ? SafetyGuard.Normalize(final) : null;
        }
        catch { return null; }
    }

    /// <summary>
    /// The item's identity: on Windows its volume serial number and file ID, the same however the path is written.
    /// With <paramref name="followLinks"/> false, a link or junction itself is identified, not what it points to.
    /// Off Windows (where only the tests run) the path stands in. Null when nothing is there.
    /// </summary>
    public static string? IdentityOf(string? path, bool followLinks = true)
    {
        try
        {
            if (string.IsNullOrWhiteSpace(path)) return null;
            var full = System.IO.Path.GetFullPath(path);
            if (!OperatingSystem.IsWindows())
            {
                FileSystemInfo entry = Directory.Exists(full) ? new DirectoryInfo(full) : new FileInfo(full);
                if (!entry.Exists && entry.LinkTarget == null) return null;
                return followLinks ? Of(full) : SafetyGuard.Normalize(full);
            }
            var flags = FileFlagBackupSemantics | (followLinks ? 0u : FileFlagOpenReparsePoint);
            using var handle = CreateFileW(full, FileReadAttributes, FileShareAll, IntPtr.Zero, OpenExisting, flags, IntPtr.Zero);
            if (handle.IsInvalid || !GetFileInformationByHandle(handle, out var data)) return null;
            return $"{data.VolumeSerialNumber:X8}:{data.FileIndexHigh:X8}{data.FileIndexLow:X8}";
        }
        catch { return null; }
    }

    /// <summary>Removes the <c>\\?\</c> or <c>\\?\UNC\</c> prefix that GetFinalPathNameByHandle adds.</summary>
    public static string StripPrefix(string path) =>
        path.StartsWith(@"\\?\UNC\", StringComparison.OrdinalIgnoreCase) ? @"\\" + path[8..]
        : path.StartsWith(@"\\?\", StringComparison.Ordinal) ? path[4..]
        : path;

    /// <summary>True when both are given and are the same path (ignoring case on Windows).</summary>
    public static bool Same(string? a, string? b) => a != null && b != null && string.Equals(a, b, SafetyGuard.PathComparison);

    /// <summary>True when <paramref name="inner"/> is <paramref name="outer"/> or inside it.</summary>
    public static bool IsSameOrInside(string inner, string outer, StringComparison comparison)
    {
        if (string.Equals(inner, outer, comparison)) return true;
        var prefix = outer.EndsWith(System.IO.Path.DirectorySeparatorChar) ? outer : outer + System.IO.Path.DirectorySeparatorChar;
        return inner.StartsWith(prefix, comparison);
    }

    /// <summary>True for a symbolic link, junction or mount point.</summary>
    public static bool IsLink(FileSystemInfo info) => info.Attributes.HasFlag(FileAttributes.ReparsePoint) || info.LinkTarget != null;
}
