import AppKit

// MARK: disk: open and save safety

/// Size and mtime of a file, to notice that it changed under us.
struct DiskStamp: Equatable {
    var sec: Int, nsec: Int, size: Int, mode: mode_t
    init(_ st: stat) { sec = Int(st.st_mtimespec.tv_sec); nsec = Int(st.st_mtimespec.tv_nsec); size = Int(st.st_size); mode = st.st_mode }
    func changed(from o: DiskStamp) -> Bool { sec != o.sec || nsec != o.nsec || size != o.size }
}

enum DiskWrite {
    enum OpenError: Error {
        case cannotOpen(String), notRegular, tooBig(Int)
        func message(_ name: String) -> String {
            switch self {
            case .cannotOpen(let why): "Can't open \(name): \(why)."
            case .notRegular: "\(name) is not a regular file (a folder, pipe or device), so lide does not open it."
            case .tooBig(let n): "\(name) is \(n >> 20) MB. lide opens files up to \(Doc.maxFile >> 20) MB."
            }
        }
    }

    static func stamp(_ path: String) -> DiskStamp? {
        var st = stat()
        return stat(path, &st) == 0 ? DiskStamp(st) : nil
    }

    /// Resolve symlinks, open without blocking (a FIFO must not hang us), and require a regular file by asking the open handle.
    static func openRegular(_ url: URL) -> Result<(FileHandle, DiskStamp), OpenError> {
        let fd = Darwin.open(url.resolvingSymlinksInPath().path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return .failure(.cannotOpen(String(cString: strerror(errno)))) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { Darwin.close(fd); return .failure(.notRegular) }
        guard Int(st.st_size) <= Doc.maxFile else { Darwin.close(fd); return .failure(.tooBig(Int(st.st_size))) }
        return .success((FileHandle(fileDescriptor: fd, closeOnDealloc: true), DiskStamp(st)))
    }

    /// Tests set this to answer "overwrite?"; with only alertSink set the message is reported and the answer is no.
    static var confirmHook: ((String) -> Bool)?

    static func confirm(_ message: String) -> Bool {
        if let h = confirmHook { return h(message) }
        if alertSink != nil { alert(message); return false }
        let a = NSAlert()
        a.messageText = message
        a.addButton(withTitle: "Cancel")
        a.addButton(withTitle: "Overwrite")
        return a.runModal() == .alertSecondButtonReturn
    }

    /// Temp file next to the target (private until complete), same permission bits as the file it replaces, then rename.
    /// ponytail: owner, ACLs and extended attributes of the old file are not carried over.
    static func writeAtomically(_ data: Data, to target: URL, mode: mode_t?) throws {
        let tmp = target.deletingLastPathComponent().path + "/." + target.lastPathComponent + ".lide-\(getpid())"
        let fd = Darwin.open(tmp, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(errno))]) }
        func fail() -> NSError {
            let e = errno
            Darwin.close(fd)
            unlink(tmp)
            return NSError(domain: NSPOSIXErrorDomain, code: Int(e), userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(e))])
        }
        var off = 0
        while off < data.count {
            let n = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress! + off, data.count - off) }
            if n < 0 { if errno == EINTR { continue }; throw fail() }
            off += n
        }
        guard fsync(fd) == 0, fchmod(fd, (mode ?? 0o644) & 0o7777) == 0 else { throw fail() }
        Darwin.close(fd)
        guard rename(tmp, target.path) == 0 else {
            let e = errno
            unlink(tmp)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(e), userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(e))])
        }
    }
}
