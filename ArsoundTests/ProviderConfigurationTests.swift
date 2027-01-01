import Foundation
import XCTest
@testable import Arsound

final class ProviderConfigurationTests: XCTestCase {
    @MainActor
    func testExplicitVerifiedIDPersistedAndRemovedFromDeviceStore() throws {
        let store = ProviderCredentialStore(service: "dev.decoder.arsound.provider.test." + UUID().uuidString)
        defer { try? store.remove() }
        let first = ProviderSession(store: store)
        XCTAssertEqual(first.jamendoClientID, "")
        XCTAssertNil(first.verifiedCount)
        try first.saveVerifiedID(" fixture-123 ", count: 25)
        XCTAssertEqual(first.jamendoClientID, "fixture-123")
        XCTAssertEqual(first.verifiedCount, 25)
        XCTAssertEqual(try store.read(), "fixture-123")
        XCTAssertThrowsError(try first.saveVerifiedID("bad!secret", count: 1))
        XCTAssertEqual(try store.read(), "fixture-123")
        let reopened = ProviderSession(store: store)
        XCTAssertEqual(reopened.jamendoClientID, "fixture-123")
        XCTAssertNil(reopened.verifiedCount, "Connection verification is not persisted")
        reopened.markVerified("other", count: 4)
        XCTAssertNil(reopened.verifiedCount)
        reopened.markVerified("fixture-123", count: 25)
        XCTAssertEqual(reopened.verifiedCount, 25)
        try reopened.removeID()
        XCTAssertNil(try store.read())
        XCTAssertEqual(ProviderSession(store: store).jamendoClientID, "")
    }

    func testClientIDValidationRejectsInvalidInputs() {
        XCTAssertNil(ProviderCredentialStore.canonicalID(""))
        XCTAssertNil(ProviderCredentialStore.canonicalID("https://example.com"))
        XCTAssertNil(ProviderCredentialStore.canonicalID("a b"))
        XCTAssertNil(ProviderCredentialStore.canonicalID(String(repeating: "a", count: 129)))
        XCTAssertEqual(ProviderCredentialStore.canonicalID("  aBc-019_  "), "aBc-019_")
    }
}
