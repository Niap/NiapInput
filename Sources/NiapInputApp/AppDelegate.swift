import Cocoa
import InputMethodKit
import NiapCore

final class NiapAppDelegate: NSObject, NSApplicationDelegate {
    var imkServer: IMKServer?
    private(set) var llamaManager: LocalLlamaServerManager!
    private(set) var translationClient: HyMTTranslationClient!

    static var shared: NiapAppDelegate {
        NSApp.delegate as! NiapAppDelegate
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 1. Initialize Rime with bundled rime-ice shared data and per-user data directory
        let fm = FileManager.default
        let sharedDir: String
        if let resDir = Bundle.main.resourceURL?.appendingPathComponent("rime_data").path,
           fm.fileExists(atPath: resDir) {
            sharedDir = resDir
        } else {
            sharedDir = fm.homeDirectoryForCurrentUser
                .appendingPathComponent("Code/project/NiapInput/vendor/rime-ice").path
        }

        let userDir = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/NiapInput/rime", isDirectory: true).path
        let logDir = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/NiapInput/rime", isDirectory: true).path

        RimeRuntime.shared.ensureInitialized(
            sharedDataDir: sharedDir,
            userDataDir: userDir,
            logDir: logDir
        )

        // 2. Start local Hy-MT3 llama-server daemon asynchronously (never block main thread)
        llamaManager = LocalLlamaServerManager.discoverDefault(bundle: .main)
        translationClient = HyMTTranslationClient(serverManager: llamaManager)

        Task.detached(priority: .userInitiated) { [llamaManager] in
            let ok = await llamaManager!.startIfNeeded()
            NiapLogger.shared.log("Background llama-server startup finished: ok=\(ok)")
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        llamaManager?.stop()
        RimeRuntime.shared.finalize()
        NiapLogger.shared.log("NiapInput shutting down cleanly.")
    }
}
