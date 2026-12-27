import SwiftUI
import AlasCore

@main
struct AlasApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel.shared

    var body: some Scene {
        Window("Alas", id: "main") {
            MainWindowView()
                .environment(model)
                .task { await model.bootstrap() }
        }
        .defaultSize(width: 1180, height: 760)
        .windowToolbarStyle(.unified)
        .commands { appCommands }

        MenuBarExtra {
            MenuBarView()
                .environment(model)
        } label: {
            Image(systemName: model.menuBarSymbol)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environment(model)
        }
    }

    @CommandsBuilder
    private var appCommands: some Commands {
        CommandGroup(replacing: .newItem) {}
        CommandGroup(replacing: .appTermination) {
            Button("Quit Alas") {
                model.confirmAndQuit()
            }
            .keyboardShortcut("q", modifiers: .command)
        }
        CommandGroup(after: .windowList) {
            Button("Show Main Window") {
                AppDelegateBridge.showMainWindow()
            }
            .keyboardShortcut("0", modifiers: .command)
        }
        CommandMenu("View") {
            Button("Refresh") {
                Task { await model.manualRefresh() }
            }
            .keyboardShortcut("r", modifiers: .command)
            Button("Clear Log View") {
                model.clearCurrentLogView()
            }
            .keyboardShortcut("k", modifiers: .command)
            Divider()
            Button("Emulators") {
                model.selectedSection = .emulators
            }
            Button("Instances") {
                model.selectedSection = .instances
            }
        }
        CommandMenu("Engine") {
            Button("Start Engine") {
                Task { await model.startEngine() }
            }
            .disabled(model.phase.isBusy || model.isBridgeRunning)
            Button("Restart Engine") {
                Task { await model.restartEngine() }
            }
            .disabled(model.phase.isBusy)
            Divider()
            Button("Start Scheduler") {
                Task { await model.startScheduler() }
            }
            .disabled(!model.canStartScheduler)
            Button("Stop Scheduler") {
                Task { await model.stopScheduler() }
            }
            .disabled(!model.canStopScheduler)
        }
        #if ALAS_DEV
        CommandMenu("Developer") {
            Button("Inject 5,000 Stress Log Lines") {
                model.injectSyntheticLogs(count: 5000)
            }
        }
        #endif
    }
}

/// Small helper so menu commands can ask the running app delegate to reveal
/// the window (respecting activation policy + close-to-tray).
@MainActor
enum AppDelegateBridge {
    static func showMainWindow() {
        if let delegate = NSApp.delegate as? AppDelegate {
            delegate.showMainWindow()
        } else {
            AppModel.shared.showMainWindowRequested()
            NSApp.activate()
            NotificationCenter.default.post(name: .alasShowMainWindow, object: nil)
        }
    }
}
