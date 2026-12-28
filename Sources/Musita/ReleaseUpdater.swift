import Foundation
import Sparkle

/// Updates an app that was downloaded, with Sparkle. It reads the list of versions published with
/// each release, downloads the new one in the background and hands it over ready to install;
/// `Updater` chooses the moment. Both the list and the app have to be signed with the key whose
/// public half is in Info.plist, put there by scripts/build-app.sh.
///
/// Asked by the user, Sparkle shows its own windows: what is new, and how the download goes.
final class ReleaseUpdater: NSObject, SPUUpdaterDelegate {
    enum Event {
        /// Downloaded and checked: `install` closes the app, replaces it and opens it again. If
        /// it isn't called, it is installed when the app quits.
        case ready(build: String, version: String, install: () -> Void)
        /// A look ended with nothing new.
        case upToDate
        case checkFailed(Error)
        case installFailed(Error)
    }

    /// Whether this app was built to be downloaded: only those say where their updates are.
    static let isAvailable = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil

    private let report: (Event) -> Void
    private var updater: SPUUpdater!
    private var isInstalling = false

    /// - Parameter report: called on the main queue.
    init(report: @escaping (Event) -> Void) {
        self.report = report
        super.init()
        updater = SPUUpdater(hostBundle: .main, applicationBundle: .main,
                             userDriver: SPUStandardUserDriver(hostBundle: .main, delegate: nil), delegate: self)
    }

    func start(automatic: Bool) {
        setAutomatic(automatic)
        do {
            try updater.start()
        } catch {
            report(.checkFailed(error))
        }
    }

    func setAutomatic(_ on: Bool) {
        updater.automaticallyChecksForUpdates = on
        updater.automaticallyDownloadsUpdates = on
    }

    func checkNow() { updater.checkForUpdates() }

    // MARK: What Sparkle says

    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock install: @escaping () -> Void) -> Bool {
        report(.ready(build: item.versionString, version: item.displayVersionString) { [weak self] in
            self?.isInstalling = true
            install()
        })
        return true
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        switch (error as NSError).code {
        case Int(SUError.noUpdateError.rawValue), Int(SUError.installationCanceledError.rawValue): return
        default: report(isInstalling ? .installFailed(error) : .checkFailed(error))
        }
        isInstalling = false
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: Error) { report(.upToDate) }
}
