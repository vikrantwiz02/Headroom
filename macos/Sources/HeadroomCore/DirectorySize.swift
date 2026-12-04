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
}
