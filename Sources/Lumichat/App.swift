import SwiftUI
import AppKit
#if canImport(LumichatCore)
import LumichatCore
#endif

// Jediná sdílená instance view modelu pro celou aplikaci.
// (Bez @State – ten vyžaduje SwiftUI makra z Xcode; singleton je tady ekvivalentní a jednodušší.)
// Globální inicializace probíhá při prvním přístupu z hlavního vlákna (start aplikace / UI akce).
private let sharedViewModel: ChatViewModel = MainActor.assumeIsolated { ChatViewModel() }

@main
struct LumichatApp: App {
    // Drží updater při životě po celou dobu běhu aplikace.
    private let updater = AppUpdater.shared

    var body: some Scene {
        WindowGroup(id: "main") {
            ContentView()
                .environment(sharedViewModel)
                .environment(sharedViewModel.settings)
                .frame(minWidth: 760, minHeight: 480)
        }
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Zkontrolovat aktualizace…") {
                    updater.checkForUpdates()
                }
            }
            CommandGroup(replacing: .newItem) {
                Button("Nová konverzace") {
                    sharedViewModel.createConversation()
                }
                .keyboardShortcut("n", modifiers: .command)
            }
        }


        Settings {
            SettingsView()
                .environment(sharedViewModel)
                .environment(sharedViewModel.settings)
        }
    }
}
