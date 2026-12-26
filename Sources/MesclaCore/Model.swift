import Foundation

public enum ItemKind: String, Sendable { case file, symlink, directory, package, other }

/// O que fazer quando o mesmo arquivo existe nos dois lados com versões diferentes.
public enum ConflictPolicy: String, CaseIterable, Identifiable, Sendable {
    case keepExisting, keepNewest, replace, keepBoth
    public var id: String { rawValue }
}

public enum Comparison: String, CaseIterable, Identifiable, Sendable {
    case sizeAndDate, contents
    public var id: String { rawValue }
}

public struct Snapshot: Equatable, Sendable {
    public var kind: ItemKind
    public var size: Int64
    public var modified: Date
    /// Número de itens internos (só para pacotes, como .app ou .logicx).
    public var count: Int
}

public enum ItemStatus: String, Sendable { case new, identical, different, typeConflict }

public enum ItemAction: String, Sendable { case copy, replace, duplicate, keep, nothing, blocked }

public struct PlanItem: Identifiable, Sendable {
    public var id: String { path }
    public let path: String
    public let source: Snapshot
    public let existing: Snapshot?
    public let status: ItemStatus

    public func action(_ policy: ConflictPolicy) -> ItemAction {
        switch status {
        case .new: return .copy
        case .identical: return .nothing
        case .typeConflict: return .blocked
        case .different:
            switch policy {
            case .keepExisting: return .keep
            case .replace: return .replace
            case .keepBoth: return .duplicate
            case .keepNewest:
                guard let existing else { return .keep }
                return source.modified.timeIntervalSince(existing.modified) > dateTolerance ? .replace : .keep
            }
        }
    }
}

/// FAT e exFAT guardam datas com precisão de até 2 segundos.
public let dateTolerance: TimeInterval = 2

public struct Issue: Identifiable, Sendable {
    public let id = UUID()
    public let path: String
    public let message: String
}

public struct CopyPlan: Sendable {
    public let source: URL
    public let target: URL
    public let targetExists: Bool
    public let items: [PlanItem]
    public let issues: [Issue]
    public let freeSpace: Int64?

    /// Espaço necessário, contando que a versão antiga só sai depois de a nova estar completa.
    public func bytesToCopy(_ policy: ConflictPolicy) -> Int64 {
        items.reduce(0) {
            switch $1.action(policy) {
            case .copy, .replace, .duplicate: return $0 + $1.source.size
            default: return $0
            }
        }
    }
}

public struct CopyOptions: Sendable {
    public var policy: ConflictPolicy
    public var trashReplaced: Bool
    public var verify: Bool
    public init(policy: ConflictPolicy = .keepExisting, trashReplaced: Bool = true, verify: Bool = false) {
        self.policy = policy
        self.trashReplaced = trashReplaced
        self.verify = verify
    }
}

public struct CopyProgress: Sendable {
    public var bytesDone: Int64 = 0
    public var bytesTotal: Int64 = 0
    public var filesDone = 0
    public var filesTotal = 0
    public var current = ""
    public init() {}
}

public struct CopyReport: Sendable {
    public var copied = 0
    public var replaced = 0
    public var duplicated = 0
    public var bytes: Int64 = 0
    public var failures: [Issue] = []
    public var cancelled = false
    /// Preenchido quando a cópia parou por completo (disco cheio ou desligado).
    public var stopped: String?
}

public struct MesclaError: LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public final class CancelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    public init() {}
    public func cancel() { lock.lock(); flag = true; lock.unlock() }
    public var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return flag }
    func check() throws { if isCancelled { throw CancellationError() } }
}
