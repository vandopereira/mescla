import Foundation

public enum Planner {
    /// Onde a pasta vai parar. Se a pasta escolhida já tem o mesmo nome da origem,
    /// ela própria é o destino; senão, usa-se (ou cria-se) uma pasta com esse nome dentro dela.
    public static func target(source: URL, chosen: URL, contentsOnly: Bool) -> URL {
        let name = source.lastPathComponent
        let same = chosen.lastPathComponent.compare(name, options: [.caseInsensitive]) == .orderedSame
        return contentsOnly || same ? chosen : chosen.appendingPathComponent(name, isDirectory: true)
    }

    static func validate(source: URL, target: URL) throws {
        guard let info = FS.stat(source), FS.kind(info) == .directory else {
            throw MesclaError("A pasta de origem não existe ou não pode ser lida.")
        }
        if let info = FS.stat(target), FS.kind(info) != .directory {
            throw MesclaError("No destino já existe um arquivo com o nome “\(target.lastPathComponent)”.")
        }
        if !FS.exists(target), !FS.exists(target.deletingLastPathComponent()) {
            throw MesclaError("O disco ou a pasta de destino não está disponível.")
        }
        if FS.isInside(target, source) {
            throw MesclaError("O destino é a própria origem ou está dentro dela.")
        }
        if FS.isInside(source, target) {
            throw MesclaError("A origem está dentro da pasta de destino.")
        }
    }

    public static func analyse(source: URL, target: URL, comparison: Comparison = .sizeAndDate, ignoreDSStore: Bool = true,
                               cancel: CancelToken = CancelToken(), progress: (Int) -> Void = { _ in }) throws -> CopyPlan {
        let source = source.resolvingSymlinksInPath(), target = target.resolvingSymlinksInPath()
        try validate(source: source, target: target)
        var items: [PlanItem] = [], issues: [Issue] = []

        func visit(_ folder: URL, _ prefix: String) throws {
            let names: [String]
            do { names = try FileManager.default.contentsOfDirectory(atPath: folder.path) } catch {
                if prefix.isEmpty { throw error }
                issues.append(Issue(path: prefix, message: error.localizedDescription))
                return
            }
            for name in names.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
                try cancel.check()
                if ignoreDSStore && name == ".DS_Store" || name.hasPrefix(partialPrefix) { continue }
                let path = prefix.isEmpty ? name : prefix + "/" + name
                let from = folder.appendingPathComponent(name), to = target.appendingPathComponent(path)
                do {
                    guard var mine = try FS.snapshot(from) else { continue }
                    if mine.kind == .other {
                        issues.append(Issue(path: path, message: "Tipo especial de arquivo, não é copiado."))
                        continue
                    }
                    // Um .app ou .logicx é uma unidade: misturar o interior de duas versões estragaria as duas.
                    let package = mine.kind == .directory && FS.isPackage(from)
                    if package { mine = try FS.snapshot(from, asPackage: true) ?? mine }
                    let theirs = try FS.snapshot(to, asPackage: package)
                    let status = try compare(mine, theirs, from, to, comparison, cancel)
                    items.append(PlanItem(path: path, source: mine, existing: theirs, status: status))
                    if items.count % 200 == 0 { progress(items.count) }
                    if mine.kind == .directory && status != .typeConflict { try visit(from, path) }
                } catch let error as CancellationError {
                    throw error
                } catch {
                    issues.append(Issue(path: path, message: error.localizedDescription))
                }
            }
        }
        try visit(source, "")
        progress(items.count)

        let probe = FS.exists(target) ? target : target.deletingLastPathComponent()
        let free = (try? probe.resourceValues(forKeys: [.volumeAvailableCapacityKey]))?.volumeAvailableCapacity
        return CopyPlan(source: source, target: target, targetExists: FS.exists(target), items: items, issues: issues,
                        freeSpace: free.map(Int64.init))
    }

    static func compare(_ mine: Snapshot, _ theirs: Snapshot?, _ from: URL, _ to: URL,
                        _ comparison: Comparison, _ cancel: CancelToken) throws -> ItemStatus {
        guard let theirs else { return .new }
        guard mine.kind == theirs.kind else { return .typeConflict }
        switch mine.kind {
        case .directory: return .identical
        case .symlink: return try FS.sameContents(from, to, kind: .symlink, cancel: cancel) ? .identical : .different
        default:
            if comparison == .contents {
                guard mine.kind == .package || mine.size == theirs.size else { return .different }
                return try FS.sameContents(from, to, kind: mine.kind, cancel: cancel) ? .identical : .different
            }
            let sameDate = abs(mine.modified.timeIntervalSince(theirs.modified)) <= dateTolerance
            return mine.size == theirs.size && mine.count == theirs.count && sameDate ? .identical : .different
        }
    }
}
