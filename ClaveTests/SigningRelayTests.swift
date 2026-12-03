import XCTest
@testable import Clave

/// Tests for `SigningRelay`, the user-chosen relay the signing path uses
/// (issue #92). The interesting behaviour is all in normalisation and in the
/// fallback: a stored value that no longer parses must never take signing
/// down, and a typo in Settings must not be stored at all.
final class SigningRelayTests: XCTestCase {

    override func setUp() {
        super.setUp()
        SigningRelay.reset()
    }

    override func tearDown() {
        SigningRelay.reset()
        super.tearDown()
    }

    // MARK: - Normalisation

    func testLowercasesSchemeAndHost() {
        XCTAssertEqual(
            SigningRelay.normalized("WSS://Relay.Example.COM"),
            "wss://relay.example.com"
        )
    }

    func testTrimsSurroundingWhitespace() {
        XCTAssertEqual(
            SigningRelay.normalized("  wss://relay.example.com \n"),
            "wss://relay.example.com"
        )
    }

    func testDropsTrailingSlashOnRootPath() {
        XCTAssertEqual(
            SigningRelay.normalized("wss://relay.example.com/"),
            "wss://relay.example.com"
        )
    }

    func testKeepsANonRootPath() {
        XCTAssertEqual(
            SigningRelay.normalized("wss://relay.example.com/nostr"),
            "wss://relay.example.com/nostr"
        )
    }

    func testAcceptsPlainWebSocketForLocalDevelopment() {
        XCTAssertEqual(
            SigningRelay.normalized("ws://127.0.0.1:7778"),
            "ws://127.0.0.1:7778"
        )
    }

    // MARK: - Rejection

    func testRejectsEmptyInput() {
        XCTAssertNil(SigningRelay.normalized(""))
        XCTAssertNil(SigningRelay.normalized("   \n"))
    }

    func testRejectsNonWebSocketSchemes() {
        XCTAssertNil(SigningRelay.normalized("https://relay.example.com"))
        XCTAssertNil(SigningRelay.normalized("relay.example.com"))
    }

    func testRejectsAMissingHost() {
        XCTAssertNil(SigningRelay.normalized("wss://"))
        XCTAssertNil(SigningRelay.normalized("wss:///path"))
    }

    func testRejectsCredentialsInTheURL() {
        XCTAssertNil(SigningRelay.normalized("wss://user:pass@relay.example.com"))
    }

    func testRejectsQueryAndFragment() {
        XCTAssertNil(SigningRelay.normalized("wss://relay.example.com?foo=1"))
        XCTAssertNil(SigningRelay.normalized("wss://relay.example.com#fragment"))
    }

    // MARK: - Current value

    func testCurrentFallsBackToTheDefaultWhenNothingIsStored() {
        XCTAssertEqual(SigningRelay.current, SharedConstants.relayURL)
        XCTAssertFalse(SigningRelay.isCustom)
    }

    func testSetStoresTheNormalisedValue() {
        XCTAssertTrue(SigningRelay.set("  WSS://Relay.Example.COM/ "))
        XCTAssertEqual(SigningRelay.current, "wss://relay.example.com")
        XCTAssertTrue(SigningRelay.isCustom)
    }

    func testSetRejectsAnInvalidRelayAndKeepsThePreviousValue() {
        XCTAssertTrue(SigningRelay.set("wss://first.example.com"))
        XCTAssertFalse(SigningRelay.set("not a relay"))
        XCTAssertEqual(SigningRelay.current, "wss://first.example.com")
    }

    func testResetRestoresTheDefault() {
        XCTAssertTrue(SigningRelay.set("wss://relay.example.com"))
        SigningRelay.reset()
        XCTAssertEqual(SigningRelay.current, SharedConstants.relayURL)
    }

    /// A value written by an older build, or edited by hand, must not break
    /// the signing path: it falls back to the default rather than propagating
    /// an unusable URL.
    func testAnUnusableStoredValueFallsBackToTheDefault() {
        SharedConstants.sharedDefaults.set("not a relay", forKey: SharedConstants.signingRelayURLKey)
        XCTAssertEqual(SigningRelay.current, SharedConstants.relayURL)
        XCTAssertFalse(SigningRelay.isCustom)
    }
}
