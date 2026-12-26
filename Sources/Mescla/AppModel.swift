import AppKit
import MesclaCore
import SwiftUI

enum Filter: String, CaseIterable, Identifiable {
    case new = "Faltam", different = "Diferentes", identical = "Iguais", problems = "Atenção"
    var id: String { rawValue }
}

struct Row: Identifiable {
    let id: String
    let path: String
    let size: Int64?
    let detail: String
    let outcome: String
}

struct Summary {
    var new = 0, different = 0, identical = 0, problems = 0
    var toCopy = 0, bytes: Int64 = 0
}

@MainActor
final class AppModel: ObservableObject {
    enum Stage { case idle, analysing, ready, copying, done }

    @Published var source: URL? { didSet { invalidate() } }
    @Published var chosen: URL? { didSet { invalidate() } }
    @Published var contentsOnly = false { didSet { invalidate() } }
    @Published var comparison = Comparison.sizeAndDate { didSet { invalidate() } }
    @Published var ignoreDSStore = true { didSet { invalidate() } }
    @Published var policy = ConflictPolicy.keepExisting { didSet { refresh() } }
    @Published var trashReplaced = true
    @Published var verify = false
    @Published var filter = Filter.new { didSet { refreshRows() } }

    @Published private(set) var stage = Stage.idle
    @Published private(set) var scanned = 0
    @Published private(set) var plan: CopyPlan?
    @Published private(set) var summary = Summary()
    @Published private(set) var rows: [Row] = []
    @Published private(set) var progress = CopyProgress()
    @Published private(set) var report: CopyReport?
    @Published var error: String?

    private var token = CancelToken()
    var busy: Bool { stage == .analysing || stage == .copying }

    var target: URL? {
        guard let source, let chosen else { return nil }
        return Planner.target(source: source, chosen: chosen, contentsOnly: contentsOnly)
    }
    /// A opção só faz sentido quando a pasta escolhida tem outro nome.
    var offersContentsOnly: Bool {
        guard let source, let chosen else { return false }
        return Planner.target(source: source, chosen: chosen, contentsOnly: false) != chosen
    }
    var targetExists: Bool { target.map { FileManager.default.fileExists(atPath: $0.path) } ?? false }
    var lacksSpace: Bool { plan?.freeSpace.map { $0 < summary.bytes } ?? false }

    init() {
        let arguments = CommandLine.arguments
        func value(_ name: String) -> URL? {
            guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
            return URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
        }
        source = value("--origem")
        chosen = value("--destino")
        if arguments.contains("--analisar") { analyse() }
    }

    func pick(_ path: ReferenceWritableKeyPath<AppModel, URL?>, title: String) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Escolher"
        panel.message = title
        if panel.runModal() == .OK { self[keyPath: path] = panel.url }
    }

    func drop(_ urls: [URL], on path: ReferenceWritableKeyPath<AppModel, URL?>) -> Bool {
        guard !busy, let url = urls.first else { return false }
        guard (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else {
            error = "Larga aqui uma pasta, não um arquivo."
            return false
        }
        self[keyPath: path] = url
        return true
    }

    private func invalidate() {
        guard !busy else { return }
        plan = nil
        report = nil
        stage = .idle
        refresh()
    }

    func analyse() {
        guard let source, let target, !busy else { return }
        stage = .analysing
        scanned = 0
        report = nil
        plan = nil
        let token = CancelToken(), comparison = comparison, ignore = ignoreDSStore
        self.token = token
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result {
                    try Planner.analyse(source: source, target: target, comparison: comparison, ignoreDSStore: ignore, cancel: token) { count in
                        Task { @MainActor [weak self] in self?.scanned = count }
                    }
                }
            }.value
            switch result {
            case .success(let plan):
                self.plan = plan
                stage = .ready
                refresh()
                filter = summary.new > 0 ? .new : summary.different > 0 ? .different : summary.problems > 0 ? .problems : .identical
            case .failure(let failure):
                stage = .idle
                refresh()
                if !(failure is CancellationError) { error = failure.localizedDescription }
            }
        }
    }

    func copy() {
        guard let plan, stage == .ready else { return }
        stage = .copying
        progress = CopyProgress()
        let token = CancelToken()
        self.token = token
        let options = CopyOptions(policy: policy, trashReplaced: trashReplaced, verify: verify)
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "A copiar arquivos")
        Task {
            let report = await Task.detached(priority: .userInitiated) {
                Copier.run(plan, options: options, cancel: token) { value in
                    Task { @MainActor [weak self] in self?.progress = value }
                }
            }.value
            ProcessInfo.processInfo.endActivity(activity)
            self.report = report
            stage = .done
        }
    }

    func cancel() { token.cancel() }

    func revealTarget() {
        if let target = plan?.target { NSWorkspace.shared.activateFileViewerSelecting([target]) }
    }

    // MARK: Lista

    private func group(_ item: PlanItem) -> Filter? {
        switch item.status {
        case .typeConflict: return .problems
        case _ where item.source.kind == .directory: return nil
        case .new: return .new
        case .different: return .different
        case .identical: return .identical
        }
    }

    private func refresh() {
        var value = Summary()
        for item in plan?.items ?? [] {
            switch group(item) {
            case .new: value.new += 1
            case .different: value.different += 1
            case .identical: value.identical += 1
            case .problems: value.problems += 1
            case nil:
                if item.status == .new { value.toCopy += 1 }
                continue
            }
            if [.copy, .replace, .duplicate].contains(item.action(policy)) { value.toCopy += 1 }
        }
        value.problems += plan?.issues.count ?? 0
        value.bytes = plan?.bytesToCopy(policy) ?? 0
        summary = value
        refreshRows()
    }

    private func refreshRows() {
        guard let plan else { rows = []; return }
        var result = plan.items.filter { group($0) == filter }.map {
            Row(id: $0.path, path: $0.path, size: $0.source.size, detail: detail($0), outcome: outcome($0))
        }
        if filter == .problems {
            result += plan.issues.map { Row(id: $0.id.uuidString, path: $0.path, size: nil, detail: $0.message, outcome: "Não copia") }
        }
        rows = result
    }

    private func detail(_ item: PlanItem) -> String {
        guard let existing = item.existing else { return "Só na origem" }
        if item.status == .typeConflict { return "Arquivo de um lado, pasta do outro" }
        if item.status == .identical { return "Igual nos dois" }
        let gap = item.source.modified.timeIntervalSince(existing.modified)
        if gap > dateTolerance { return "Origem mais recente" }
        if gap < -dateTolerance { return "Destino mais recente" }
        return item.source.size == existing.size ? "Conteúdo diferente" : "Mesma data, tamanho diferente"
    }

    private func outcome(_ item: PlanItem) -> String {
        switch item.action(policy) {
        case .copy: return "Copia"
        case .replace: return "Substitui"
        case .duplicate: return "Copia ao lado, com (2)"
        case .keep: return "Mantém o do destino"
        case .nothing: return "Nada a fazer"
        case .blocked: return "Não copia"
        }
    }
}
