import Foundation

enum SharedConstants {
    static let appGroup = "group.dev.nostr.clave"
    static let keychainService = "dev.nostr.clave.shared"
    static let keychainAccount = "signer-nsec"
    static let relayURL = "wss://relay.powr.build"
    /// Base URL for the clave.casa kind:0 profile editor.
    /// Tap target for the "Edit on clave.casa" row in AccountDetailView.
    /// Construct full link as `\(claveCasaEditBaseURL)#bunker=<URL-encoded-bunker-uri>`.
    /// Fragment (#) ensures the bunker URI never reaches Cloudflare logs;
    /// clave.casa parses client-side and `history.replaceState`-scrubs after parse.
    static let claveCasaEditBaseURL: String = "https://clave.casa/edit"
    static let defaultProxyURL = "https://proxy.clave.casa"

    // UserDefaults keys
    static let signerPubkeyHexKey = "signerPubkeyHex"
    static let clientPubkeyHexKey = "clientPubkeyHex"
    static let deviceTokenKey = "apnsDeviceToken"
    static let proxyURLKey = "proxyURL"
    static let activityLogKey = "activityLog"
    static let connectedClientsKey = "connectedClients"
    static let blockedKindsKey = "blockedKinds"
    static let autoSignKey = "autoSignEnabled"
    static let pendingRequestsKey = "pendingRequests"
    static let pendingPairOpsKey = "pendingPairOps"
    static let bunkerSecretKey = "bunkerSecret"
    static let pairedClientsKey = "pairedClients"
    static let clientPermissionsKey = "clientPermissions"
    /// Persisted permissions-schema version. Bumped to 3 when v3 grants
    /// (per-(method, kind, scope?)) land. Migration policy is "wipe all
    /// ClientPermissions on schema upgrade" (BACKLOG NIP-44 v3
    /// "permission migration RESOLVED 2026-06-02"). Stored as Int via
    /// `UserDefaults.integer(forKey:)` which returns 0 for missing keys,
    /// so any pre-v3 user reads as schema=0 and triggers the wipe.
    static let permissionsSchemaVersionKey = "permissionsSchemaVersion"
    /// One-time flag the approval UI reads to decide whether to show the
    /// "we improved how Clave shows what apps want to do — re-grant
    /// permissions for your existing apps the next time they make a
    /// request" explainer card. Set true by the migration; the UI clears
    /// it after the user dismisses the card.
    static let needsV3ExplainerCardKey = "needsV3ExplainerCard"
    static let cachedProfileKey = "cachedProfile"
    /// Snapshot of the user's last signed kind:3 contact-list pubkey set,
    /// stored as a JSON-encoded `[String]` (sorted hex pubkeys). Used by
    /// `ActivitySummary` to compute add/remove diffs on subsequent kind:3
    /// signs so the activity summary reads "Followed @alice" instead of
    /// "Followed 712 accounts". Skipped when the new kind:3 has >2000 p tags.
    static let lastContactSetKey = "lastContactSet"
    /// `Date.timeIntervalSince1970` of the most recent successful POST to
    /// `/register`. Used by `AppState.ensureRegisteredFresh()` to throttle
    /// opportunistic re-registers to ~30 min while still self-healing from
    /// silently-dropped network failures (audit follow-up 2026-04-28).
    static let lastRegisterSucceededAtKey = "lastRegisterSucceededAt"
    /// Same shape, for the most recent failed POST. Used to enforce a 60s
    /// cooldown between failed attempts so a dead proxy doesn't get hammered.
    static let lastRegisterFailedAtKey = "lastRegisterFailedAt"

    // MARK: - Multi-account keys (added 2026-04-30, feat/multi-account)
    //
    // These reserve the new UserDefaults namespace for multi-account state.
    // No callers wired up yet (Task 1 is pure additive); follow-up tasks
    // populate them. See ~/hq/clave/plans/2026-04-30-multi-account-sprint.md.

    /// JSON-encoded `[Account]` array — the user's identities. Source of
    /// truth for which accounts exist on this device. Pubkey is the foreign
    /// key linking to per-pubkey records in SharedStorage and Keychain.
    static let accountsKey = "accounts"

    /// Current account's signer pubkey hex. UI scope only — NSE never
    /// reads this for routing (NSE uses `signer_pubkey` from APNs payload).
    /// Replaces `signerPubkeyHexKey` semantically; the legacy key stays in
    /// sync as a write-through for callers that still read it during the
    /// transitional window.
    static let currentSignerPubkeyHexKey = "currentSignerPubkeyHex"

    /// JSON-encoded `[String: String]` mapping signer pubkey → bunker
    /// secret hex. Each account has its own secret rotated independently.
    /// Replaces the legacy global `bunkerSecretKey`.
    static let bunkerSecretsKey = "bunkerSecrets"

    /// JSON-encoded `[String: [String]]` mapping signer pubkey → sorted
    /// kind:3 contact pubkey list. Used by `ActivitySummary.signedSummary`
    /// to compute per-account follow add/remove diffs. Critical
    /// correctness: a global key would cross-contaminate account A's
    /// snapshot with account B's kind:3 sign, producing wildly wrong
    /// follow summaries.
    static let lastContactSetsKey = "lastContactSets"

    /// JSON-encoded `[String: [String: Double]]` (signer pubkey →
    /// `["succeeded": ts, "failed": ts]`). Per-account register throttle
    /// + cooldown. Replaces global `lastRegisterSucceededAtKey` /
    /// `lastRegisterFailedAtKey`.
    static let lastRegisterTimesKey = "lastRegisterTimes"

    /// The relay the signing path uses, as a normalised `ws(s)://` URL.
    /// Absent means `relayURL` — see `SigningRelay`.
    static let signingRelayURLKey = "signingRelayURL"

    static var sharedDefaults: UserDefaults {
        UserDefaults(suiteName: appGroup)!
    }
}

/// Shared identifiers for the lock-screen pending-approval notification
/// category. Both NSE (which sets the category on its modified APNs
/// content for backgrounded pushes) and the main app (which registers
/// the category and routes action taps via `UNUserNotificationCenter`)
/// reference these constants. Lives in `SharedConstants.swift` because
/// both targets compile this file — `PendingApprovalBanner.swift` is
/// app-only since NSE never schedules local banners.
enum PendingApprovalCategory {
    static let identifier = "PENDING_SIGNING_REQUEST"
    static let approveActionId = "APPROVE_SIGNING"
    static let denyActionId = "DENY_SIGNING"
}

/// The relay the NIP-46 signing path uses: the `relay=` in the `bunker://`
/// URI a client is handed, the relay a bunker-paired client's requests are
/// published on, and the fetch fallback in the NSE and the foreground
/// subscription.
///
/// This was `SharedConstants.relayURL` at every call site until issue #92.
/// That made a relay outage unrecoverable without re-pairing every client,
/// because the relay is baked into the URI a client already holds: the signer
/// is healthy and the request is published, but nothing ever reaches its
/// subscription. The stored value is a preference, not a migration — a client
/// paired on an older relay keeps publishing there, and `ConnectedClient.relayUrls`
/// stays the per-client source of truth.
///
/// Lives in `SharedConstants.swift` because both the app and the NSE compile
/// this file, and a new file would have to be added to both targets by hand.
enum SigningRelay {
    /// The relay in use. Falls back to the historical default when nothing is
    /// stored, or when the stored value no longer parses — a hand-edited
    /// default or a value written by an older build must not break signing.
    static var current: String {
        guard let stored = storedValue, let normalised = normalized(stored) else {
            return SharedConstants.relayURL
        }
        return normalised
    }

    /// True when the user has chosen a relay other than the default.
    static var isCustom: Bool {
        current != SharedConstants.relayURL
    }

    /// Stores `raw` after normalising it. Returns false, and stores nothing,
    /// when it is not a usable relay URL, so a typo cannot take signing down.
    @discardableResult
    static func set(_ raw: String) -> Bool {
        guard let value = normalized(raw) else { return false }
        SharedConstants.sharedDefaults.set(value, forKey: SharedConstants.signingRelayURLKey)
        return true
    }

    /// Restores the historical default.
    static func reset() {
        SharedConstants.sharedDefaults.removeObject(forKey: SharedConstants.signingRelayURLKey)
    }

    /// Lowercases scheme and host, trims surrounding whitespace, and drops a
    /// trailing slash on a root path. Returns nil unless the result is a
    /// `ws`/`wss` URL with a host, no credentials, and no query or fragment.
    static func normalized(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard var components = URLComponents(string: trimmed) else { return nil }
        guard let scheme = components.scheme?.lowercased(), scheme == "wss" || scheme == "ws" else {
            return nil
        }
        guard let host = components.host, !host.isEmpty else { return nil }
        guard components.user == nil, components.password == nil else { return nil }
        guard components.query == nil, components.fragment == nil else { return nil }

        components.scheme = scheme
        components.host = host.lowercased()
        if components.path == "/" {
            components.path = ""
        }
        return components.url?.absoluteString
    }

    private static var storedValue: String? {
        let stored = SharedConstants.sharedDefaults.string(forKey: SharedConstants.signingRelayURLKey) ?? ""
        return stored.isEmpty ? nil : stored
    }
}
