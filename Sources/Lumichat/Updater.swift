import Sparkle

/// Automatické aktualizace přes Sparkle (bez Developer ID/notarizace – pravost
/// aktualizací hlídá EdDSA podpis archivu, veřejný klíč je v Info.plistu).
/// Singleton jako sharedViewModel – žádné @State (makra nejsou ve swiftc buildu).
final class AppUpdater: NSObject {
    static let shared = AppUpdater()

    private let controller: SPUStandardUpdaterController

    override init() {
        controller = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: nil,
            userDriverDelegate: nil
        )
        super.init()
    }

    func checkForUpdates() {
        controller.checkForUpdates(nil)
    }
}
