import Darwin
import Foundation

/// Regras que este motor nunca quebra:
/// 1. Cada arquivo é escrito com um nome temporário e só ganha o nome final quando está completo.
/// 2. O que já existe no destino só é trocado quando o plano diz "substituir".
/// 3. Nada é apagado da origem.
public enum Copier {
    public static func run(_ plan: CopyPlan, options: CopyOptions, cancel: CancelToken = CancelToken(),
                           progress: @escaping (CopyProgress) -> Void = { _ in }) -> CopyReport {
        var report = CopyReport()
        do { try Planner.validate(source: plan.source, target: plan.target) } catch {
            report.stopped = error.localizedDescription
            return report
        }
        let work = plan.items.filter { [.copy, .replace, .duplicate].contains($0.action(options.policy)) }
        var state = CopyProgress()
        state.bytesTotal = plan.bytesToCopy(options.policy)
        state.filesTotal = work.filter { $0.source.kind != .directory }.count
        var lastReport = Date.distantPast
        func tell(force: Bool = false) {
            let now = Date()
            if force || now.timeIntervalSince(lastReport) > 0.1 { lastReport = now; progress(state) }
        }

        var created: [(URL, URL)] = []
        // Sem criar pastas intermédias: se o disco foi desligado, falha em vez de escrever no disco interno.
        if !FS.exists(plan.target) {
            if mkdir(plan.target.path, 0o755) != 0 {
                report.stopped = "Não foi possível criar a pasta de destino: \(POSIXFailure(code: errno).localizedDescription)"
                return report
            }
            created.append((plan.source, plan.target))
        }

        for item in work {
            if cancel.isCancelled { report.cancelled = true; break }
            let from = plan.source.appendingPathComponent(item.path), to = plan.target.appendingPathComponent(item.path)
            if item.source.kind == .directory {
                if mkdir(to.path, 0o755) == 0 {
                    created.append((from, to))
                } else if errno != EEXIST {
                    report.failures.append(Issue(path: item.path, message: POSIXFailure(code: errno).localizedDescription))
                }
                continue
            }
            state.current = item.path
            let before = state.bytesDone
            tell()
            do {
                let action = item.action(options.policy)
                let wrote = try transfer(item, from: from, to: to, action: action, options: options, cancel: cancel) {
                    state.bytesDone += $0
                    tell()
                }
                switch action {
                case .replace: report.replaced += 1
                case .duplicate: if wrote { report.duplicated += 1 }
                default: report.copied += 1
                }
                if wrote { report.bytes += item.source.size }
            } catch is CancellationError {
                report.cancelled = true
                break
            } catch {
                report.failures.append(Issue(path: item.path, message: error.localizedDescription))
                if (error as? POSIXFailure)?.code == ENOSPC {
                    report.stopped = "O disco de destino ficou cheio."
                } else if !FS.exists(plan.source) || !FS.exists(plan.target) {
                    report.stopped = "Um dos discos foi desligado."
                }
                if report.stopped != nil { break }
            }
            state.bytesDone = before + item.source.size
            state.filesDone += 1
            tell()
        }
        // Só no fim, de dentro para fora: copiar para dentro de uma pasta muda a data dela.
        for (from, to) in created.reversed() { FS.copyFolderMetadata(from, to: to) }
        tell(force: true)
        return report
    }

    /// Devolve `false` se não foi preciso escrever nada (a cópia extra já existia).
    private static func transfer(_ item: PlanItem, from: URL, to: URL, action: ItemAction, options: CopyOptions,
                                 cancel: CancelToken, advance: @escaping (Int64) -> Void) throws -> Bool {
        let package = item.source.kind == .package
        var destination = to
        if action == .duplicate {
            guard let free = try freeName(for: to, source: from, item: item, cancel: cancel) else { return false }
            destination = free
        }
        let partial = to.deletingLastPathComponent().appendingPathComponent("\(partialPrefix)\(UUID().uuidString).partial")
        defer { FS.discardPartial(partial) }
        try FS.copy(from, to: partial, recursive: package, cancel: cancel, advance: advance)

        guard let written = try FS.snapshot(partial, asPackage: package), written.size == item.source.size,
              written.count == item.source.count else {
            throw MesclaError("O arquivo mudou durante a cópia. Analisa de novo.")
        }
        if options.verify, try !FS.sameContents(from, partial, kind: item.source.kind, cancel: cancel) {
            throw MesclaError("A verificação falhou: a cópia não é igual ao original.")
        }

        // Um arquivo bloqueado no Finder não pode ser renomeado; tira o bloqueio e repõe no fim.
        let flags = FS.stat(partial)?.st_flags ?? 0
        let locked = flags & UInt32(UF_IMMUTABLE) != 0
        if locked { _ = lchflags(partial.path, flags & ~UInt32(UF_IMMUTABLE)) }

        if action == .replace {
            guard try FS.snapshot(to, asPackage: package) == item.existing else {
                throw MesclaError("O arquivo no destino mudou desde a análise. Analisa de novo.")
            }
            try swap(partial, into: to, trash: options.trashReplaced)
        } else {
            do { try FS.moveExclusive(partial, to: destination) } catch let error as POSIXFailure where error.code == EEXIST {
                throw MesclaError("Já apareceu um item com este nome no destino. Não foi alterado.")
            }
        }
        if locked { _ = lchflags(destination.path, flags) }
        return true
    }

    private static func swap(_ partial: URL, into to: URL, trash: Bool) throws {
        let aside: URL
        if trash {
            var trashed: NSURL?
            do { try FileManager.default.trashItem(at: to, resultingItemURL: &trashed) } catch {
                throw MesclaError("Não deu para mandar a versão antiga para o Lixo, por isso não foi substituída. (\(error.localizedDescription))")
            }
            guard let place = trashed as URL? else {
                try FS.moveExclusive(partial, to: to)
                return
            }
            aside = place
        } else {
            aside = to.deletingLastPathComponent().appendingPathComponent("\(partialPrefix)\(UUID().uuidString).antigo")
            try FS.moveExclusive(to, to: aside)
        }
        do { try FS.moveExclusive(partial, to: to) } catch {
            try? FS.moveExclusive(aside, to: to)
            throw error
        }
        if !trash { FS.discardPartial(aside) }
    }

    /// "foto.jpg" → "foto (2).jpg". Se uma dessas cópias já for igual à origem, não cria outra.
    private static func freeName(for url: URL, source: URL, item: PlanItem, cancel: CancelToken) throws -> URL? {
        let folder = url.deletingLastPathComponent(), ext = url.pathExtension
        let stem = ext.isEmpty ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
        for number in 2... {
            let candidate = folder.appendingPathComponent("\(stem) (\(number))" + (ext.isEmpty ? "" : ".\(ext)"))
            guard let there = try FS.snapshot(candidate, asPackage: item.source.kind == .package) else { return candidate }
            if there.kind == item.source.kind, there.size == item.source.size,
               try FS.sameContents(source, candidate, kind: there.kind, cancel: cancel) { return nil }
        }
        return nil
    }
}
