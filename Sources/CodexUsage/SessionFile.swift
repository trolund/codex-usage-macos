import Darwin
import Foundation

struct FileIdentity: Equatable {
    let device: dev_t
    let inode: ino_t
}

/// The same descriptor is used for validation, metadata, reading and write notifications.
struct SessionFile {
    let descriptor: Int32
    let identity: FileIdentity
    let size: UInt64
    let modified: Date

    /// macOS provides these system-owned aliases even in otherwise symlink-free paths.
    /// Do not resolve caller-controlled symlinks.
    static func canonicalPath(_ url: URL) -> String {
        let path = url.path
        for alias in ["/var", "/tmp", "/etc"] where path == alias || path.hasPrefix(alias + "/") {
            return "/private" + path
        }
        return path
    }

    static func openDirectory(_ root: URL) throws -> Int32 {
        let fd = Darwin.open(canonicalPath(root), O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return fd
    }

    static func open(_ url: URL, within roots: [URL]) throws -> SessionFile {
        let path = canonicalPath(url)
        guard UsageIndex.isRollout(url), let root = roots.first(where: { path.hasPrefix(canonicalPath($0) + "/") })
        else {
            throw CocoaError(.fileReadNoPermission)
        }
        let relative = String(path.dropFirst(canonicalPath(root).count + 1))
        guard
            relative.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({
                !$0.isEmpty && $0 != "." && $0 != ".."
            })
        else { throw CocoaError(.fileReadNoPermission) }
        // NOFOLLOW_ANY also rejects symlinks in intermediate components, not just the leaf.
        let directory = try openDirectory(root)
        defer { close(directory) }
        let fd = openat(directory, relative, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var attributes = stat()
        guard fstat(fd, &attributes) == 0, attributes.st_mode & S_IFMT == S_IFREG, attributes.st_size >= 0 else {
            close(fd)
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        return SessionFile(
            descriptor: fd, identity: FileIdentity(device: attributes.st_dev, inode: attributes.st_ino),
            size: UInt64(attributes.st_size),
            modified: Date(
                timeIntervalSince1970: Double(attributes.st_mtimespec.tv_sec)
                    + Double(attributes.st_mtimespec.tv_nsec) / 1e9))
    }
}
