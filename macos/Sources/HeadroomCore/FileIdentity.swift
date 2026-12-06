import Darwin
import Foundation

/// A file or folder's identity on disk: its device and inode. It is the same however the path is spelled,
/// through symbolic links in parent folders, firmlinks such as `/System/Volumes/Data`, `..` or letter case,
/// so safety decisions compare identities, never path text.
public struct FileIdentity: Hashable, Sendable {
    public let device: Int64
    public let inode: UInt64

    init(_ status: stat) {
        device = Int64(status.st_dev)
        inode = UInt64(status.st_ino)
    }

    /// The item at `path` itself: a link in the last component is not followed.
    public static func of(_ path: String) -> FileIdentity? {
        var status = stat()
        return lstat(path, &status) == 0 ? FileIdentity(status) : nil
    }

    /// What `path` leads to, following links in every component.
    public static func resolved(_ path: String) -> FileIdentity? {
        var status = stat()
        return stat(path, &status) == 0 ? FileIdentity(status) : nil
    }
}

enum PathInfo {
    /// The absolute path with every link and `..` resolved by the system, or nil when it does not exist.
    static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    static func isSymbolicLink(_ path: String) -> Bool {
        var status = stat()
        return lstat(path, &status) == 0 && (status.st_mode & S_IFMT) == S_IFLNK
    }

    /// True when `path` leads to a folder, following links.
    static func isDirectory(_ path: String) -> Bool {
        var status = stat()
        return stat(path, &status) == 0 && (status.st_mode & S_IFMT) == S_IFDIR
    }

    /// The status of `path` and of every folder above it up to `/`, found by asking the system for `..`
    /// of the real path, so a firmlink or a link in the path cannot hide an ancestor. Empty when it does not exist.
    static func selfAndAncestorStatuses(_ path: String, limit: Int = 256) -> [stat] {
        var statuses: [stat] = []
        var seen = Set<FileIdentity>()
        var current = realPath(path)
        while let path = current, statuses.count < limit {
            var status = stat()
            guard stat(path, &status) == 0, seen.insert(FileIdentity(status)).inserted else { break }
            statuses.append(status)
            current = realPath(path + "/..")
        }
        return statuses
    }

    /// The identities of `path` and of every folder above it up to `/`; see `selfAndAncestorStatuses`.
    static func selfAndAncestors(_ path: String) -> [FileIdentity] {
        selfAndAncestorStatuses(path).map(FileIdentity.init)
    }
}
