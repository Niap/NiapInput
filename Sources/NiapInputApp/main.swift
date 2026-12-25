import Cocoa
import InputMethodKit
import NiapCore

// Must match InputMethodConnectionName in Info.plist
private let kConnectionName = "NiapInput_Connection"

let app = NSApplication.shared
let delegate = NiapAppDelegate()
app.delegate = delegate

guard let bundleIdentifier = Bundle.main.bundleIdentifier else {
    NiapLogger.shared.log("Missing CFBundleIdentifier in Info.plist!", level: "ERROR")
    exit(1)
}

guard let server = IMKServer(name: kConnectionName, bundleIdentifier: bundleIdentifier) else {
    NiapLogger.shared.log("Failed to create IMKServer for \(kConnectionName) / \(bundleIdentifier)", level: "ERROR")
    exit(1)
}

// Keep strong reference to IMKServer for process lifetime
delegate.imkServer = server
NiapLogger.shared.log("NiapInput IMKServer started: connection=\(kConnectionName) bundle=\(bundleIdentifier)")

app.run()
