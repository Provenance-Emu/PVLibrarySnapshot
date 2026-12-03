import Foundation
import XCTest
@testable import PVLibrarySnapshot

final class EcosystemHandoffTests: XCTestCase {
    func testManifestRetainsV1KeysAndOpenEndedRoles() throws {
        let data = Data(#"{"version":1,"id":"transfer","from":"ifly","to":"provenance","created":"2026-12-03T01:02:03Z","kind":"game","title":"Disc","system":"dreamcast","files":[{"path":"disc/tracks.bin","role":"future-role","size":4294967297}]}"#.utf8)
        let manifest = try EcosystemHandoffManifest.decoder().decode(EcosystemHandoffManifest.self, from: data)
        XCTAssertNil(manifest.md5)
        XCTAssertEqual(manifest.files.first?.size, 4_294_967_297)
        XCTAssertEqual(manifest.files.first?.role, "future-role")
        try assertEncodedObject(manifest, matches: data)
    }

    func testPresenceRetainsEmptySystemListAndTimestamp() throws {
        let data = Data(#"{"version":1,"scheme":"provenance","bundleID":"org.test.app","appVersion":"3.4","build":"12","handoff":1,"accepts":["game"],"systems":[],"updated":"2026-12-03T01:02:03Z"}"#.utf8)
        let presence = try EcosystemHandoffManifest.decoder().decode(EcosystemPresence.self, from: data)
        XCTAssertEqual(presence.systems, [])
        try assertEncodedObject(presence, matches: data)
    }

    private func assertEncodedObject<T: Encodable>(_ value: T, matches original: Data) throws {
        let encoded = try EcosystemHandoffManifest.encoder().encode(value)
        let actual = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? NSDictionary)
        let expected = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? NSDictionary)
        XCTAssertEqual(actual, expected)
    }
}
