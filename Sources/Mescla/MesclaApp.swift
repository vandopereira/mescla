import AppKit
import SwiftUI

@main
struct MesclaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        Window("Mescla", id: "main") {
            ContentView(model: model)
                .frame(minWidth: 780, minHeight: 640)
                .onAppear { delegate.model = model }
        }
        .defaultSize(width: 900, height: 740)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { model?.stage != .copying }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model?.stage == .copying else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "A cópia ainda não terminou"
        alert.informativeText = "O que já foi copiado fica no destino. Para continuar depois, basta analisar de novo."
        alert.addButton(withTitle: "Continuar a copiar")
        alert.addButton(withTitle: "Parar e sair")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateCancel : .terminateNow
    }
}
