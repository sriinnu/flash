import Dispatch
import FlashCore
import Foundation

/// Older signing helpers still send SIGUSR1 and SIGUSR2. Their shared
/// result file assumes the same temporary directory and one signer at
/// a time. The bundled wrapper reports each request through EventInbox.
final class SignTrigger {

    static let shared = SignTrigger()

    private var touchSource: DispatchSourceSignal?
    private var resolveSource: DispatchSourceSignal?

    private static let resultURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("flash-signing-result")

    /// A legacy wrapper can signal us even when watching is paused.
    /// Dispatch sources can still observe these signals while running.
    static func ignoreSignals() {
        signal(SIGUSR1, SIG_IGN)
        signal(SIGUSR2, SIG_IGN)
    }

    /// Consume the legacy result once. Only a zero exit status confirms a touch.
    static func consumeSuccess(at url: URL) -> Bool {
        guard let raw = try? String(contentsOf: url, encoding: .utf8),
              unlink(url.path) == 0 else { return false }
        return raw.trimmingCharacters(in: .whitespacesAndNewlines) == "0"
    }

    func start() {
        guard touchSource == nil else { return }
        Self.ignoreSignals()

        let touch = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        touch.setEventHandler {
            Log.write("[sign] SIGUSR1 — SSH signing wants a touch ⚡ (legacy signal wrapper)")
            Task { @MainActor in FlashController.shared.trigger("ssh-sign") }
        }
        touch.resume()
        touchSource = touch

        let resolve = DispatchSource.makeSignalSource(signal: SIGUSR2, queue: .main)
        resolve.setEventHandler {
            let success = Self.consumeSuccess(at: Self.resultURL)
            Log.write("[sign] SIGUSR2 — resolved, success=\(success)")
            Task { @MainActor in FlashController.shared.resolve("ssh-sign", success: success) }
        }
        resolve.resume()
        resolveSource = resolve

        Log.write("[sign] listening for SIGUSR1/SIGUSR2")
    }

    func stop() {
        touchSource?.cancel()
        touchSource = nil
        resolveSource?.cancel()
        resolveSource = nil
        Log.write("[sign] stopped")
    }
}
