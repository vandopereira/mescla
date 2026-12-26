import AppKit
import UniformTypeIdentifiers
import MesclaCore
import SwiftUI

private func bytes(_ value: Int64) -> String { ByteCountFormatter.string(fromByteCount: value, countStyle: .file) }
private func count(_ value: Int, _ one: String, _ many: String) -> String { "\(value.formatted()) \(value == 1 ? one : many)" }

struct ContentView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    FolderWell(title: "Copiar de", url: model.source, enabled: !model.busy) {
                        model.pick(\.source, title: "Escolhe a pasta que queres copiar")
                    } onDrop: { model.drop($0, on: \.source) }
                    Image(systemName: "arrow.right").font(.title2).foregroundStyle(.secondary).accessibilityHidden(true)
                    FolderWell(title: "Para", url: model.chosen, enabled: !model.busy) {
                        model.pick(\.chosen, title: "Escolhe o disco ou a pasta de destino")
                    } onDrop: { model.drop($0, on: \.chosen) }
                }
                targetLine
                options.disabled(model.busy)
            }
            .padding(20)
            Divider()
            results.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer.padding(.horizontal, 20).padding(.vertical, 14)
        }
        .alert("Não deu certo", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK") {}
        } message: { Text(model.error ?? "") }
    }

    @ViewBuilder private var targetLine: some View {
        if let target = model.target {
            VStack(alignment: .leading, spacing: 6) {
                Label {
                    Text(model.targetExists ? "Vai mesclar com a pasta que já existe: " : "Vai criar a pasta: ")
                        + Text(target.path).fontWeight(.semibold)
                } icon: {
                    Image(systemName: model.targetExists ? "arrow.triangle.merge" : "folder.badge.plus").foregroundStyle(.tint)
                }
                .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                if model.offersContentsOnly, let name = model.chosen?.lastPathComponent {
                    Toggle("Pôr o conteúdo diretamente em “\(name)”, sem a pasta “\(model.source?.lastPathComponent ?? "")”",
                           isOn: $model.contentsOnly).disabled(model.busy)
                }
            }
        }
    }

    private var options: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 10) {
            GridRow {
                Text("Se o arquivo já existe e é diferente").gridColumnAlignment(.trailing)
                Picker("", selection: $model.policy) {
                    Text("Manter o do destino").tag(ConflictPolicy.keepExisting)
                    Text("Ficar com o mais recente").tag(ConflictPolicy.keepNewest)
                    Text("Substituir pelo da origem").tag(ConflictPolicy.replace)
                    Text("Manter os dois").tag(ConflictPolicy.keepBoth)
                }
                .labelsHidden().fixedSize().accessibilityLabel("Se o arquivo já existe e é diferente")
                Toggle("Mandar a versão antiga para o Lixo", isOn: $model.trashReplaced)
                    .disabled(model.policy == .keepExisting || model.policy == .keepBoth)
            }
            GridRow {
                Text("Comparar por")
                Picker("", selection: $model.comparison) {
                    Text("Tamanho e data (rápido)").tag(Comparison.sizeAndDate)
                    Text("Conteúdo (lento, mais rigoroso)").tag(Comparison.contents)
                }
                .labelsHidden().fixedSize().accessibilityLabel("Comparar por")
                HStack(spacing: 16) {
                    Toggle("Verificar cada cópia", isOn: $model.verify)
                        .help("Lê de novo cada arquivo copiado e compara com o original. Demora mais.")
                    Toggle("Ignorar .DS_Store", isOn: $model.ignoreDSStore)
                }
            }
        }
    }

    @ViewBuilder private var results: some View {
        if let report = model.report {
            ReportView(report: report, reveal: model.revealTarget, again: model.analyse)
        } else if model.stage == .copying {
            CopyingView(progress: model.progress)
        } else if model.plan != nil {
            VStack(spacing: 0) {
                Picker("Mostrar", selection: $model.filter) {
                    ForEach(Filter.allCases) { Text("\($0.rawValue) (\(number($0).formatted()))").tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().padding(.horizontal, 20).padding(.vertical, 12)
                if model.rows.isEmpty {
                    Text("Nenhum arquivo aqui.").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Table(model.rows) {
                        TableColumn("Arquivo") { Text($0.path).truncationMode(.middle).help($0.path) }.width(min: 260, ideal: 420)
                        TableColumn("Tamanho") { Text($0.size.map(bytes) ?? "").monospacedDigit() }.width(80)
                        TableColumn("Situação") { Text($0.detail).help($0.detail) }.width(min: 120, ideal: 170)
                        TableColumn("O que acontece") { Text($0.outcome) }.width(min: 110, ideal: 150)
                    }
                }
            }
        } else if model.stage == .analysing {
            VStack(spacing: 10) {
                ProgressView()
                Text("\(count(model.scanned, "item comparado", "itens comparados"))").monospacedDigit().foregroundStyle(.secondary)
            }
        } else {
            Text(model.target == nil ? "Arrasta as duas pastas para cima, ou clica para escolher."
                                     : "Analisa para ver o que falta. Nada é copiado nesta etapa.")
                .foregroundStyle(.secondary)
        }
    }

    private func number(_ filter: Filter) -> Int {
        switch filter {
        case .new: return model.summary.new
        case .different: return model.summary.different
        case .identical: return model.summary.identical
        case .problems: return model.summary.problems
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if model.stage == .ready {
                VStack(alignment: .leading, spacing: 2) {
                    if model.summary.toCopy == 0 {
                        Text("Não há nada para copiar.").fontWeight(.semibold)
                    } else {
                        Text("\(count(model.summary.toCopy, "item", "itens")), \(bytes(model.summary.bytes))").fontWeight(.semibold)
                    }
                    if let free = model.plan?.freeSpace {
                        Text(model.lacksSpace ? "Não cabe: só há \(bytes(free)) livres no destino." : "\(bytes(free)) livres no destino")
                            .font(.callout).foregroundStyle(model.lacksSpace ? Color.red : Color.secondary)
                    }
                }
            }
            Spacer()
            if model.busy {
                Button("Parar", action: model.cancel).keyboardShortcut(.cancelAction)
            } else if model.stage == .ready {
                Button("Analisar de novo", action: model.analyse)
                Button("Copiar", action: model.copy).keyboardShortcut(.defaultAction)
                    .disabled(model.summary.toCopy == 0 || model.lacksSpace)
            } else if model.stage == .idle {
                Button("Analisar", action: model.analyse).keyboardShortcut(.defaultAction).disabled(model.target == nil)
            }
        }
        .controlSize(.large)
        .frame(minHeight: 36)
    }
}

private struct FolderWell: View {
    let title: String
    let url: URL?
    let enabled: Bool
    let choose: () -> Void
    let onDrop: ([URL]) -> Bool
    @State private var targeted = false

    var body: some View {
        Button(action: choose) {
            HStack(spacing: 12) {
                Image(nsImage: url.map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSWorkspace.shared.icon(for: .folder))
                    .resizable().frame(width: 40, height: 40).opacity(url == nil ? 0.45 : 1).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.callout).foregroundStyle(.secondary)
                    Text(url?.lastPathComponent ?? "Escolher pasta…").font(.headline).lineLimit(1)
                    if let url {
                        Text(url.deletingLastPathComponent().path).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(12).frame(maxWidth: .infinity, minHeight: 72)
            .background(RoundedRectangle(cornerRadius: 10).fill(targeted ? Color.accentColor.opacity(0.15) : Color.primary.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(targeted ? Color.accentColor : Color.primary.opacity(0.15)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!enabled).help(url?.path ?? "")
        .dropDestination(for: URL.self) { urls, _ in onDrop(urls) } isTargeted: { targeted = $0 }
    }
}

private struct CopyingView: View {
    let progress: CopyProgress
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ProgressView(value: Double(min(progress.bytesDone, progress.bytesTotal)), total: Double(max(progress.bytesTotal, 1)))
            HStack {
                Text("\(bytes(progress.bytesDone)) de \(bytes(progress.bytesTotal))")
                Spacer()
                Text("\(progress.filesDone.formatted()) de \(progress.filesTotal.formatted()) arquivos")
            }
            .monospacedDigit()
            Text(progress.current).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        }
        .padding(40)
    }
}

private struct ReportView: View {
    let report: CopyReport
    let reveal: () -> Void
    let again: () -> Void

    private var clean: Bool { report.failures.isEmpty && report.stopped == nil && !report.cancelled }
    private var title: String {
        if let stopped = report.stopped { return stopped }
        if report.cancelled { return "Cópia parada" }
        return report.failures.isEmpty ? "Cópia concluída" : "Terminou, mas com falhas"
    }
    private var details: String {
        var parts = [count(report.copied, "arquivo copiado", "arquivos copiados")]
        if report.replaced > 0 { parts.append(count(report.replaced, "substituído", "substituídos")) }
        if report.duplicated > 0 { parts.append(count(report.duplicated, "duplicado", "duplicados")) }
        if !report.failures.isEmpty { parts.append(count(report.failures.count, "falha", "falhas")) }
        return parts.joined(separator: ", ") + " (\(bytes(report.bytes)))"
    }

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: clean ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 40)).foregroundStyle(clean ? Color.green : Color.orange).accessibilityHidden(true)
            Text(title).font(.title2.weight(.semibold))
            Text(details).foregroundStyle(.secondary)
            if !report.failures.isEmpty {
                Table(report.failures) {
                    TableColumn("Arquivo") { Text($0.path).truncationMode(.middle).help($0.path) }
                    TableColumn("Motivo") { Text($0.message).help($0.message) }
                }
            }
            HStack {
                Button("Mostrar no Finder", action: reveal)
                Button(clean ? "Conferir de novo" : "Analisar o que falta", action: again)
            }
        }
        .padding(20)
    }
}
