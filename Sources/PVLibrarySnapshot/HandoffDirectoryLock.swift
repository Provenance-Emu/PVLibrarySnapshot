// Copyright © 2026 Provenance Emu. All rights reserved.

import Foundation
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

/// An advisory lease on the directory inode, so renaming it does not release the lock.
/// No lock file is added to the published tree. All cooperating senders and collectors
/// must use this lease; pathname identity is checked again before a destructive operation.
final class HandoffDirectoryLock {
    private var descriptor: Int32

    init(
        _ directory: URL, newlyCreated: Bool = false,
        openDirectory: (URL) -> Int32 = HandoffDirectoryLock.openDirectory) throws {
        descriptor = openDirectory(directory)
        guard descriptor >= 0 else {
            let error = Self.posixError()
            if newlyCreated {
                // Before ownership exists, remove only our empty newly created directory.
                // Never recurse: a replaced or already populated path must remain untouched.
                directory.withUnsafeFileSystemRepresentation { path in
                    if let path {
                        _ = rmdir(path)
                    }
                }
            }
            throw error
        }
    }

    func acquire(nonBlocking: Bool) throws {
        let operation = LOCK_EX | (nonBlocking ? LOCK_NB : 0)
        while flock(descriptor, operation) != 0 {
            guard errno == EINTR else { throw Self.posixError() }
        }
    }

    /// lstat refuses a substituted symlink; device/inode comparison refuses a replacement
    /// directory or a stale name after publication, even if its metadata is identical.
    func matches(_ directory: URL) -> Bool {
        var opened = stat()
        var named = stat()
        guard fstat(descriptor, &opened) == 0,
              directory.withUnsafeFileSystemRepresentation({ path in
                  guard let path else { return false }
                  return lstat(path, &named) == 0
              }) else { return false }
        return opened.st_dev == named.st_dev && opened.st_ino == named.st_ino
            && named.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
    }

    func close() {
        guard descriptor >= 0 else { return }
        // Closing the sole descriptor releases the lock, including after process death.
        #if canImport(Darwin)
            Darwin.close(descriptor)
        #elseif canImport(Glibc)
            Glibc.close(descriptor)
        #endif
        descriptor = -1
    }

    deinit { close() }

    private static func openDirectory(_ directory: URL) -> Int32 {
        directory.withUnsafeFileSystemRepresentation { path in
            guard let path else { errno = EINVAL; return -1 }
            return open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
    }

    private static func posixError() -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
}
