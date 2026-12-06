import Darwin
import Foundation

public enum DirectorySize {
    /// Allocated bytes on disk under `url`, like `du -sk`.
    /// Does not follow symlinks or cross onto other volumes, and counts a
    /// hard-linked file once, so pnpm-style stores are not double counted.
    public static func allocatedBytes(of url: URL) -> Int64 {
        var total: Int64 = 0
        var seenInodes = Set<UInt64>()

        url.withUnsafeFileSystemRepresentation { rawPath in
            guard let rawPath, let path = strdup(rawPath) else { return }
            defer { free(path) }
            var argv: [UnsafeMutablePointer<CChar>?] = [path, nil]
            guard let fts = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return }
            defer { fts_close(fts) }

            while let entry = fts_read(fts) {
                let info = Int32(entry.pointee.fts_info)
                guard info == FTS_F || info == FTS_SL || info == FTS_SLNONE || info == FTS_DP || info == FTS_DEFAULT,
                      let stat = entry.pointee.fts_statp else { continue }
                if info == FTS_F && stat.pointee.st_nlink > 1 {
                    guard seenInodes.insert(UInt64(stat.pointee.st_ino)).inserted else { continue }
                }
                total += Int64(stat.pointee.st_blocks) * 512
            }
        }
        return total
    }

    /// Newest modification time of `url` and everything under it, without following links.
    /// Nil when part of the tree cannot be read, part of it is another volume, or it holds more than `limit`
    /// entries: the caller then treats the item as in use. With `stopAfter`, the first change after that date is
    /// returned straight away.
    public static func newestModification(under url: URL, limit: Int = 100_000, stopAfter: Date? = nil) -> Date? {
        let stop = stopAfter?.timeIntervalSince1970 ?? .infinity
        var newest: Date?
        url.withUnsafeFileSystemRepresentation { rawPath in
            guard let rawPath, let path = strdup(rawPath) else { return }
            defer { free(path) }
            var argv: [UnsafeMutablePointer<CChar>?] = [path, nil]
            guard let fts = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR, nil) else { return }
            defer { fts_close(fts) }

            var count = 0
            var device: dev_t?
            var latest = -Double.infinity
            errno = 0
            while let entry = fts_read(fts) {
                let info = Int32(entry.pointee.fts_info)
                if info == FTS_DP { continue }
                guard info != FTS_DNR, info != FTS_ERR, info != FTS_NS, let stat = entry.pointee.fts_statp else { return }
                count += 1
                guard count <= limit else { return }
                if let device, stat.pointee.st_dev != device { return }
                device = stat.pointee.st_dev
                let modified = stat.pointee.st_mtimespec
                latest = max(latest, Double(modified.tv_sec) + Double(modified.tv_nsec) / 1e9)
                if latest > stop { newest = Date(timeIntervalSince1970: latest); return }
            }
            // fts_read also returns nil when it fails part way.
            if errno == 0, count > 0 { newest = Date(timeIntervalSince1970: latest) }
        }
        return newest
    }
}
