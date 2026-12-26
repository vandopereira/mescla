import Darwin
import Foundation

let partialPrefix = ".mescla-"

struct POSIXFailure: LocalizedError {
    let code: Int32
    var errorDescription: String? { String(cString: strerror(code)) }
}

enum FS {
    static func stat(_ url: URL) -> Darwin.stat? {
        var info = Darwin.stat()
        return lstat(url.path, &info) == 0 ? info : nil
    }

    static func exists(_ url: URL) -> Bool { stat(url) != nil }

    static func kind(_ info: Darwin.stat) -> ItemKind {
        switch info.st_mode & S_IFMT {
        case S_IFREG: return .file
        case S_IFLNK: return .symlink
        case S_IFDIR: return .directory
        default: return .other
        }
    }

    static func date(_ info: Darwin.stat) -> Date {
        Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9)
    }

    static func isPackage(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage ?? false
    }

    static func snapshot(_ url: URL, asPackage: Bool = false) throws -> Snapshot? {
        guard let info = stat(url) else { return nil }
        let kind = kind(info)
        if kind == .directory && asPackage { return try packageSnapshot(url, root: info) }
        return Snapshot(kind: kind, size: kind == .directory ? 0 : Int64(info.st_size), modified: date(info), count: 1)
    }

    private static func packageSnapshot(_ url: URL, root: Darwin.stat) throws -> Snapshot {
        var result = Snapshot(kind: .package, size: 0, modified: .distantPast, count: 0)
        var pending = [url]
        while let folder = pending.popLast() {
            for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) where name != ".DS_Store" {
                let child = folder.appendingPathComponent(name)
                guard let info = stat(child) else { continue }
                result.count += 1
                if kind(info) == .directory {
                    pending.append(child)
                } else {
                    result.size += Int64(info.st_size)
                    result.modified = max(result.modified, date(info))
                }
            }
        }
        if result.modified == .distantPast { result.modified = date(root) }
        return result
    }

    /// `url` é `folder` ou está dentro dela? Compara pela identidade no disco, não pelo texto do caminho.
    static func isInside(_ url: URL, _ folder: URL) -> Bool {
        guard let wanted = stat(folder) else { return false }
        var current = url
        while true {
            if let info = stat(current), info.st_ino == wanted.st_ino, info.st_dev == wanted.st_dev { return true }
            if current.path == "/" || current.path.isEmpty { return false }
            current = current.deletingLastPathComponent()
        }
    }

    static func sameContents(_ a: URL, _ b: URL, kind: ItemKind, cancel: CancelToken) throws -> Bool {
        guard kind == .file else {
            try cancel.check()
            return FileManager.default.contentsEqual(atPath: a.path, andPath: b.path)
        }
        let first = try FileHandle(forReadingFrom: a), second = try FileHandle(forReadingFrom: b)
        defer { try? first.close(); try? second.close() }
        // Lê do disco, não da memória: é isso que faz a verificação valer alguma coisa.
        _ = fcntl(first.fileDescriptor, F_NOCACHE, 1)
        _ = fcntl(second.fileDescriptor, F_NOCACHE, 1)
        let chunk = 4 << 20
        while true {
            try cancel.check()
            let done: Bool? = try autoreleasepool {
                let x = try first.read(upToCount: chunk) ?? Data()
                let y = try second.read(upToCount: chunk) ?? Data()
                if x != y { return false }
                return x.isEmpty ? true : nil
            }
            if let done { return done }
        }
    }

    /// Renomeia sem nunca passar por cima de algo que já exista.
    static func moveExclusive(_ from: URL, to: URL) throws {
        if renamex_np(from.path, to.path, UInt32(RENAME_EXCL)) == 0 { return }
        let code = errno
        guard code == ENOTSUP || code == EINVAL else { throw POSIXFailure(code: code) }
        if exists(to) { throw POSIXFailure(code: EEXIST) }
        if rename(from.path, to.path) != 0 { throw POSIXFailure(code: errno) }
    }

    static func discardPartial(_ url: URL) {
        guard url.lastPathComponent.hasPrefix(partialPrefix), exists(url) else { return }
        _ = lchflags(url.path, 0)
        try? FileManager.default.removeItem(at: url)
    }
}

// MARK: - copyfile(3)

private final class CopyContext {
    let cancel: CancelToken
    let advance: (Int64) -> Void
    var last: Int64 = 0
    init(cancel: CancelToken, advance: @escaping (Int64) -> Void) {
        self.cancel = cancel
        self.advance = advance
    }
}

private let copyCallback: copyfile_callback_t = { what, stage, state, _, _, raw in
    guard let raw else { return Int32(COPYFILE_CONTINUE) }
    let context = Unmanaged<CopyContext>.fromOpaque(raw).takeUnretainedValue()
    if context.cancel.isCancelled { return Int32(COPYFILE_QUIT) }
    if stage == Int32(COPYFILE_ERR) {
        // Um atributo extra que o disco de destino não aceita não invalida o conteúdo.
        return what == Int32(COPYFILE_COPY_XATTR) ? Int32(COPYFILE_CONTINUE) : Int32(COPYFILE_QUIT)
    }
    if what == Int32(COPYFILE_COPY_DATA), stage == Int32(COPYFILE_PROGRESS) {
        var copied: off_t = 0
        copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied)
        if copied < context.last { context.last = 0 }
        context.advance(Int64(copied) - context.last)
        context.last = Int64(copied)
    }
    return Int32(COPYFILE_CONTINUE)
}

extension FS {
    /// Copia dados, datas, permissões, etiquetas e atributos. Links simbólicos são copiados como links.
    static func copy(_ from: URL, to: URL, recursive: Bool, cancel: CancelToken, advance: @escaping (Int64) -> Void) throws {
        let state = copyfile_state_alloc()
        defer { copyfile_state_free(state) }
        let context = CopyContext(cancel: cancel, advance: advance)
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(copyCallback, to: UnsafeRawPointer.self))
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(context).toOpaque())
        var flags = UInt32(COPYFILE_ACL) | UInt32(COPYFILE_STAT) | UInt32(COPYFILE_XATTR) | UInt32(COPYFILE_DATA)
            | UInt32(COPYFILE_NOFOLLOW_SRC) | UInt32(COPYFILE_EXCL)
        if recursive { flags |= UInt32(COPYFILE_RECURSIVE) }
        let result = copyfile(from.path, to.path, state, copyfile_flags_t(flags))
        let code = errno
        withExtendedLifetime(context) {}
        try cancel.check()
        if result != 0 { throw POSIXFailure(code: code) }
    }

    static func copyFolderMetadata(_ from: URL, to: URL) {
        let flags = UInt32(COPYFILE_ACL) | UInt32(COPYFILE_STAT) | UInt32(COPYFILE_XATTR)
        _ = copyfile(from.path, to.path, nil, copyfile_flags_t(flags))
    }
}
