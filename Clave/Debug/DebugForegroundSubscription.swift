#if DEBUG
import Foundation
import Observation
import os.log

/// DEBUG-only: a foreground-app subscription loop that reads `kind:24133`
/// NIP-46 RPCs directly off a relay and processes them inline via
/// `LightSigner.handleRequest()` — bypassing APNs + NSE entirely.
///
/// **Why this exists:** the bulk-decrypt harness at
/// `~/hq/clave/research/nip17-bulk-decrypt/` measures Clave throughput.
/// Today the bunker path is APNs-bound (~1.6 dec/sec, p50 ~2.4s under
/// concurrency=5). To know how fast a future "bulk decrypt session" UX
/// could be, we need to measure the cost of the same `LightSigner` work
/// path *without* the APNs+NSE hop. This dev-mode loop opens a direct
/// WebSocket and dispatches every received event through `LightSigner`,
/// recording per-event latency for the harness to compare.
///
/// **Production safety:** the entire file is wrapped in `#if DEBUG`. The
/// dev-menu UI that toggles it is also DEBUG-gated. Release builds (TestFlight,
/// App Store) never compile this code.
///
/// **Limits:**
/// - The publish path (LightSigner's response) still creates a fresh
///   ephemeral relay connection per RPC. Matches existing foreground-push
///   behavior; doesn't artificially over-optimize the throughput.
/// - The subscription URL is user-set in the dev menu; only `ws://` and
///   `wss://` schemes are accepted.
/// - Auto-stops on app background (the run loop's `Task.isCancelled` guard).

private let logger = Logger(subsystem: "dev.nostr.clave", category: "debug-fg-sub")

@Observable
@MainActor
final class DebugForegroundSubscription {
    static let shared = DebugForegroundSubscription()

    /// User-set relay URL. Defaults to a Tailscale/LAN-friendly placeholder.
    var relayURL: String = "ws://localhost:7779"

    /// True while the subscription loop is running. Set/cleared from start/stop.
    private(set) var isRunning: Bool = false

    /// Human-readable status for the dev-menu UI.
    private(set) var status: String = "Idle"

    /// Counters since the last `start()` call.
    private(set) var eventsReceived: Int = 0
    private(set) var eventsProcessed: Int = 0
    private(set) var eventsFailed: Int = 0

    /// Per-event end-to-end latency (ms), capped at the most recent 1024 entries
    /// to bound memory. Exported via `formattedLatencySummary` for the UI.
    private(set) var latenciesMs: [Double] = []
    private static let latencyRingCap = 1024

    /// Last error string, surfaced in the UI.
    private(set) var lastError: String?

    private var task: Task<Void, Never>?
    private var ws: URLSessionWebSocketTask?

    private init() {}

    // MARK: - Public API

    /// Start the subscription loop. Idempotent — calling while running is a no-op.
    func start() {
        guard !isRunning else { return }
        guard let url = URL(string: relayURL),
              let scheme = url.scheme,
              scheme == "ws" || scheme == "wss" else {
            lastError = "Invalid relay URL (must be ws:// or wss://)"
            status = "Error"
            return
        }

        isRunning = true
        status = "Connecting…"
        eventsReceived = 0
        eventsProcessed = 0
        eventsFailed = 0
        latenciesMs.removeAll(keepingCapacity: true)
        lastError = nil

        let relayURLString = relayURL
        task = Task { [weak self] in
            await self?.runLoop(relayURLString: relayURLString)
        }
    }

    /// Stop the subscription loop. Idempotent.
    func stop() {
        guard isRunning else { return }
        isRunning = false
        ws?.cancel(with: .normalClosure, reason: nil)
        ws = nil
        task?.cancel()
        task = nil
        status = "Stopped"
    }

    /// Reset counters without disconnecting (useful between benchmark runs).
    func resetCounters() {
        eventsReceived = 0
        eventsProcessed = 0
        eventsFailed = 0
        latenciesMs.removeAll(keepingCapacity: true)
        lastError = nil
    }

    /// Returns "p50=Xms p95=Yms n=Z" or "—" if no samples.
    var formattedLatencySummary: String {
        guard !latenciesMs.isEmpty else { return "—" }
        let sorted = latenciesMs.sorted()
        let p50 = sorted[sorted.count / 2]
        let p95Index = min(sorted.count - 1, Int(Double(sorted.count) * 0.95))
        let p95 = sorted[p95Index]
        return String(format: "p50=%.0fms p95=%.0fms n=%d", p50, p95, sorted.count)
    }

    // MARK: - Run loop

    private func runLoop(relayURLString: String) async {
        defer {
            Task { @MainActor [weak self] in
                self?.isRunning = false
                self?.ws = nil
                self?.task = nil
                if self?.status != "Error" {
                    self?.status = "Stopped"
                }
            }
        }

        // 1. Load the user's signer key.
        guard let nsec = SharedKeychain.loadNsec() else {
            await setError("No signer key in Keychain")
            return
        }
        let privateKey: Data
        let signerPubkeyHex: String
        do {
            privateKey = try Bech32.decodeNsec(nsec)
            signerPubkeyHex = try LightEvent.pubkeyHex(from: privateKey)
        } catch {
            await setError("Failed to decode signer key: \(error.localizedDescription)")
            return
        }

        // 2. Open WebSocket directly (don't reuse LightRelay because we need a
        // long-lived receive loop; LightRelay is built around one-shot REQ/EOSE).
        guard let url = URL(string: relayURLString) else {
            await setError("Invalid relay URL")
            return
        }
        let session = URLSession(configuration: .default)
        let task = session.webSocketTask(with: url)
        task.resume()
        await MainActor.run { [weak self] in
            self?.ws = task
            self?.status = "Subscribing…"
        }

        // 3. Send REQ for kind:24133 events p-tagged to our signer pubkey.
        // No `since` — the harness publishes events, we want to see all of them
        // including any that landed before our REQ.
        let subId = "fg-\(UUID().uuidString.prefix(8))".lowercased()
        let filter: [String: Any] = [
            "kinds": [24133],
            "#p": [signerPubkeyHex]
        ]
        let reqArray: [Any] = ["REQ", subId, filter]
        do {
            let reqData = try JSONSerialization.data(withJSONObject: reqArray)
            let reqString = String(data: reqData, encoding: .utf8)!
            try await task.send(.string(reqString))
        } catch {
            await setError("REQ send failed: \(error.localizedDescription)")
            return
        }

        await MainActor.run { [weak self] in
            self?.status = "Listening"
        }

        logger.notice("[DebugForegroundSub] subscribed sub=\(subId, privacy: .public) signer=\(signerPubkeyHex.prefix(8), privacy: .public)…")

        // 4. Receive loop. Each EVENT triggers a LightSigner dispatch.
        while !Task.isCancelled {
            let message: URLSessionWebSocketTask.Message
            do {
                message = try await task.receive()
            } catch {
                if !Task.isCancelled {
                    await setError("Receive error: \(error.localizedDescription)")
                }
                return
            }

            guard case .string(let text) = message,
                  let data = text.data(using: .utf8),
                  let array = try? JSONSerialization.jsonObject(with: data) as? [Any],
                  let type = array.first as? String else {
                continue
            }

            switch type {
            case "EVENT":
                guard array.count >= 3,
                      let eventSubId = array[1] as? String, eventSubId == subId,
                      let eventDict = array[2] as? [String: Any] else {
                    continue
                }
                await processEvent(eventDict, privateKey: privateKey, relayURL: relayURLString)

            case "EOSE":
                logger.notice("[DebugForegroundSub] EOSE (no stored events) — staying subscribed")

            case "NOTICE":
                let notice = (array.count >= 2 ? array[1] as? String : nil) ?? "(no message)"
                logger.notice("[DebugForegroundSub] NOTICE: \(notice, privacy: .public)")

            case "CLOSED":
                let reason = (array.count >= 3 ? array[2] as? String : nil) ?? "(no reason)"
                await setError("Relay closed sub: \(reason)")
                return

            default:
                continue
            }
        }
    }

    private func processEvent(
        _ eventDict: [String: Any],
        privateKey: Data,
        relayURL: String
    ) async {
        await MainActor.run { [weak self] in self?.eventsReceived += 1 }

        let started = Date()
        do {
            let result = try await LightSigner.handleRequest(
                privateKey: privateKey,
                requestEvent: eventDict,
                skipProtection: true,
                responseRelayUrl: relayURL
            )
            let elapsedMs = Date().timeIntervalSince(started) * 1000.0
            await MainActor.run { [weak self] in
                guard let self = self else { return }
                self.eventsProcessed += 1
                self.appendLatency(elapsedMs)
                if result.status != "signed" {
                    // Signed-vs-error is logged by LightSigner; we just track count.
                }
            }
        } catch {
            await MainActor.run { [weak self] in
                self?.eventsFailed += 1
                self?.lastError = error.localizedDescription
            }
        }
    }

    private func appendLatency(_ ms: Double) {
        latenciesMs.append(ms)
        if latenciesMs.count > Self.latencyRingCap {
            latenciesMs.removeFirst(latenciesMs.count - Self.latencyRingCap)
        }
    }

    private func setError(_ message: String) async {
        await MainActor.run { [weak self] in
            self?.lastError = message
            self?.status = "Error"
        }
        logger.error("[DebugForegroundSub] \(message, privacy: .public)")
    }
}
#endif
