import Foundation
#if os(iOS)
import UIKit
#endif

/// A sentence for an error, for the screens. `LocalizedError`s and Foundation's own
/// errors (URLError, file system errors) say what happened. Other Swift errors would
/// read "The operation couldn't be completed", so they show their case instead.
func describe(_ error: any Error) -> String {
    if error is LocalizedError {
        return error.localizedDescription
    }
    let domain = (error as NSError).domain
    if [NSURLErrorDomain, NSCocoaErrorDomain, NSPOSIXErrorDomain, NSOSStatusErrorDomain].contains(domain) {
        return error.localizedDescription
    }
    return String(describing: error)
}

enum AppError: LocalizedError {
    /// A folder the app bundles is missing.
    case missingResource(String)

    var errorDescription: String? {
        switch self {
        case .missingResource(let name):
            "The app was built without its \(name) folder. Run scripts/app.sh generate, then build again."
        }
    }
}

/// Keeps the screen on while something long runs: a download, the first model load,
/// a session or Diagnostics. Auto-Lock would send the app to the background, where it
/// can't use the GPU and its downloads stall.
@MainActor
enum ScreenAwake {
    enum Reason: Hashable {
        case download, loading, session, diagnostics
    }

    private static var reasons: Set<Reason> = []

    static func hold(_ reason: Reason) {
        reasons.insert(reason)
        apply()
    }

    static func release(_ reason: Reason) {
        reasons.remove(reason)
        apply()
    }

    private static func apply() {
        #if os(iOS)
        UIApplication.shared.isIdleTimerDisabled = !reasons.isEmpty
        #endif
    }
}

#if os(iOS)
/// Time from iOS to finish something after Translator leaves the screen. iOS gives it
/// up when the time runs out; `end()` gives it up sooner.
@MainActor
final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    init(_ name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
#endif

enum Format {
    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    /// "1.4 s"
    static func seconds(_ value: Double) -> String {
        String(format: "%.1f s", value)
    }

    /// "1:05", for a clock that counts up.
    static func clock(_ seconds: Double) -> String {
        let whole = max(0, Int(seconds))
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }
}

extension Duration {
    var asSeconds: Double {
        Double(components.seconds) + Double(components.attoseconds) * 1e-18
    }
}
