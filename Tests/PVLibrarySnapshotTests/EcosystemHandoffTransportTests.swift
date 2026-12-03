import Foundation
@testable import PVLibrarySnapshot
import XCTest

final class EcosystemHandoffTransportTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let fileManager = FileManager.default
    private var workspace: URL!
    private var root: URL {
        workspace.appendingPathComponent("Ecosystem")
    }

    private var inbox: URL {
        root.appendingPathComponent("Handoff/icube")
    }

    override func setUpWithError() throws {
        workspace = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fileManager.createDirectory(at: workspace, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try fileManager.removeItem(at: workspace)
    }

    private func source(_ name: String = "disc.iso", bytes: String = "disc bytes") throws -> URL {
        let url = workspace.appendingPathComponent(name)
        try Data(bytes.utf8).write(to: url)
        return url
    }

    @discardableResult
    private func stage(
        _ entries: [EcosystemHandoffStager.Entry], id: String = "transfer", sender: String = "ifly",
        date: Date? = nil, manager: FileManager = .default) throws
        -> EcosystemHandoffManifest {
        try EcosystemHandoffStager.stage(
            entries: entries, to: "iCube", from: sender, title: "Game", system: "dreamcast",
            md5: "ABCDEF", root: root, id: id, now: date ?? now, fileManager: manager)
    }

    private func entry(_ source: URL, _ path: String = "disc.iso", role: String = "primary") -> EcosystemHandoffStager
        .Entry {
        .init(source: source, relativePath: path, role: role)
    }

    private func manifest(id: String, sender: String = "ifly", date: Date? = nil) -> EcosystemHandoffManifest {
        .init(version: 1, id: id, from: sender, to: "icube", created: date ?? now,
              kind: "game", title: "Legacy", files: [.init(path: "disc.iso", role: "primary", size: 10)])
    }

    @discardableResult
    private func write(_ manifest: EcosystemHandoffManifest, folder: String? = nil) throws -> URL {
        let directory = inbox.appendingPathComponent(folder ?? manifest.id)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try EcosystemHandoffManifest.encoder().encode(manifest)
            .write(to: directory.appendingPathComponent("manifest.json"))
        return directory
    }

    func testStageRetainsWireRolesLayoutBytesAndHostSource() throws {
        let first = try source()
        let second = try source("track.bin", bytes: "track")
        let result = try stage([
            entry(first, "Disc/game.gdi", role: "host-role"),
            entry(second, "Disc/tracks/track.bin", role: "companion")
        ])
        XCTAssertEqual(result.from, "ifly")
        XCTAssertEqual(result.to, "icube")
        XCTAssertEqual(result.md5, "abcdef")
        XCTAssertEqual(result.files.map(\.role), ["host-role", "companion"])
        XCTAssertEqual(result.files.map(\.size), [10, 5])
        let directory = inbox.appendingPathComponent("transfer")
        let tree = try XCTUnwrap(fileManager.enumerator(atPath: directory.path)).allObjects.compactMap { $0 as? String }
            .sorted()
        XCTAssertEqual(tree, ["files", "files/Disc", "files/Disc/game.gdi", "files/Disc/tracks",
                              "files/Disc/tracks/track.bin", "manifest.json"])
        let data = try Data(contentsOf: directory.appendingPathComponent("manifest.json"))
        XCTAssertEqual(try EcosystemHandoffManifest.decoder().decode(EcosystemHandoffManifest.self, from: data), result)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(
            Set(object.keys),
            Set(["version", "id", "from", "to", "created", "kind", "title", "system", "md5", "files"]))
        XCTAssertEqual(
            try Data(contentsOf: directory.appendingPathComponent("files/Disc/tracks/track.bin")),
            Data("track".utf8))
        XCTAssertEqual(try Data(contentsOf: first), Data("disc bytes".utf8))
        XCTAssertEqual(EcosystemHandoffInbox.pending(root: root, own: "ICUBE").map(\.manifest), [result])
    }

    func testPathValidationMatchesHostContractAndPreventsEscape() throws {
        let invalid = [
            "",
            "/absolute",
            "../outside",
            "a/../b",
            "a/./b",
            "a//b",
            "a/",
            ".hidden",
            "a/.hidden",
            "a\\b",
            "a\0b"
        ]
        let file = try source()
        for path in invalid {
            XCTAssertFalse(EcosystemHandoffInbox.isSafeRelativePath(path), path)
            XCTAssertThrowsError(try stage([entry(file, path)])) { error in
                XCTAssertEqual(error as? EcosystemHandoffStager.StageError, .unsafePath(path))
            }
        }
        for path in ["disc.iso", "disc 1/日本語.bin", "a/...name.txt"] {
            XCTAssertEqual(EcosystemHandoffInbox.isSafeRelativePath(path), !path.contains("...name"))
        }
        XCTAssertFalse(fileManager.fileExists(atPath: root.path))
        for value in ["../escape", "/escape", ".hidden", "a/b", ""] {
            XCTAssertThrowsError(try stage([entry(file)], id: value)) { error in
                XCTAssertEqual(error as? EcosystemHandoffStager.StageError, .invalidIdentifier(value))
            }
            XCTAssertTrue(EcosystemHandoffInbox.pending(root: root, own: value).isEmpty)
        }
        XCTAssertThrowsError(try stage([])) { error in
            XCTAssertEqual(error as? EcosystemHandoffStager.StageError, .noFiles)
        }
    }

    func testFailedCopyAndPublicationCleanOnlyTheirAttempt() throws {
        let file = try source()
        let original = try stage([entry(file)], id: "done")
        let unrelated = inbox.appendingPathComponent(".other.staging")
        try fileManager.createDirectory(at: unrelated, withIntermediateDirectories: false)
        XCTAssertThrowsError(try stage(
            [entry(file), entry(workspace.appendingPathComponent("missing"), "missing.iso")],
            id: "missing")) { error in
            XCTAssertEqual((error as NSError).domain, NSCocoaErrorDomain)
        }
        XCTAssertThrowsError(try stage([entry(file)], id: "done")) { error in
            XCTAssertEqual((error as NSError).domain, NSCocoaErrorDomain)
        }
        XCTAssertEqual(EcosystemHandoffInbox.pending(root: root, own: "icube").map(\.manifest), [original])
        XCTAssertEqual(try Set(fileManager.contentsOfDirectory(atPath: inbox.path)), ["done", ".other.staging"])
        XCTAssertEqual(
            try Data(contentsOf: inbox.appendingPathComponent("done/files/disc.iso")),
            Data("disc bytes".utf8))
    }

    func testDirectoryManifestAndRenameFailuresCleanStagingAndPreserveFilesystemErrors() throws {
        let file = try source()
        for mode in FailingStageFileManager.Mode.allCases {
            let manager = FailingStageFileManager(mode: mode)
            XCTAssertThrowsError(try stage([entry(file)], manager: manager)) { error in
                XCTAssertEqual((error as NSError).domain, NSCocoaErrorDomain)
            }
            XCTAssertTrue(try fileManager.contentsOfDirectory(atPath: inbox.path).isEmpty)
            XCTAssertTrue(EcosystemHandoffInbox.pending(root: root, own: "icube").isEmpty)
        }
    }

    func testCompletedOwnershipMismatchIsNotCollected() throws {
        let file = try source()
        let old = now.addingTimeInterval(-EcosystemHandoffStager.staleAfter - 1)
        try stage([entry(file)], date: old)
        let marker = inbox.appendingPathComponent("transfer/.sender.json")
        let foreignOwner = EcosystemHandoffStager.Ownership(sender: "provenance", id: "transfer", recipient: "icube")
        try JSONEncoder().encode(foreignOwner).write(to: marker)
        XCTAssertEqual(EcosystemHandoffStager.collectGarbage(root: root, sender: "ifly", now: now), 0)
        XCTAssertEqual(EcosystemHandoffStager.collectGarbage(root: root, sender: "provenance", now: now), 0)
        XCTAssertTrue(fileManager.fileExists(atPath: marker.path))
    }

    func testDuplicateAndParentConflictingPathsFailWithoutPublishing() throws {
        let file = try source()
        for paths in [["disc.iso", "disc.iso"], ["disc.iso", "disc.iso/track.bin"]] {
            XCTAssertThrowsError(try stage(paths.map { entry(file, $0) }))
            XCTAssertTrue(try fileManager.contentsOfDirectory(atPath: inbox.path).isEmpty)
        }
    }

    func testDiscoveryFiltersWireAndIdentityButLeavesHostAcceptanceToHost() throws {
        var valid = manifest(id: "old", date: now.addingTimeInterval(-30))
        valid.system = "host-unknown-system"
        valid.files[0].role = "host-unknown-role"
        try write(valid)
        try write(manifest(id: "new"))
        for (id, version, kind, recipient) in [("zero", 0, "game", "icube"), ("future", 2, "game", "icube"),
                                               ("kind", 1, "save", "icube"), ("peer", 1, "game", "ifly")] {
            var value = manifest(id: id)
            value.version = version
            value.kind = kind
            value.to = recipient
            try write(value)
        }
        try write(manifest(id: "mismatch"), folder: "folder")
        try write(manifest(id: "hidden"), folder: ".hidden.staging")
        let malformed = inbox.appendingPathComponent("bad")
        try fileManager.createDirectory(at: malformed, withIntermediateDirectories: false)
        try Data("invalid".utf8).write(to: malformed.appendingPathComponent("manifest.json"))
        XCTAssertEqual(EcosystemHandoffInbox.pending(root: root, own: "icube").map(\.manifest.id), ["old", "new"])
        XCTAssertEqual(try fileManager.contentsOfDirectory(atPath: inbox.path).count, 9)
    }
}

extension EcosystemHandoffTransportTests {
    func testGarbageCollectionAgeSenderAndLegacyOwnership() throws {
        let old = now.addingTimeInterval(-EcosystemHandoffStager.staleAfter - 1)
        let file = try source()
        try stage([entry(file)], id: "old", date: old)
        try stage([entry(file)], id: "boundary", date: now.addingTimeInterval(-EcosystemHandoffStager.staleAfter))
        try stage([entry(file)], id: "other", sender: "provenance", date: old)
        try stage([entry(file)], id: "fresh")
        try write(manifest(id: "identity", date: old), folder: "mismatch")
        let owned = try write(manifest(id: "legacy", date: old), folder: ".legacy.staging")
        let foreign = try write(manifest(id: "foreign", sender: "provenance", date: old), folder: ".foreign.staging")
        let mismatch = try write(manifest(id: "different", date: old), folder: ".wrong.staging")
        let unknown = inbox.appendingPathComponent(".unknown.staging")
        try fileManager.createDirectory(at: unknown, withIntermediateDirectories: false)
        for directory in [owned, foreign, mismatch, unknown] {
            try fileManager.setAttributes(
                [.modificationDate: now.addingTimeInterval(-3601)],
                ofItemAtPath: directory.path)
        }
        XCTAssertEqual(EcosystemHandoffStager.collectGarbage(root: root, sender: "ifly", now: now), 2)
        XCTAssertEqual(try Set(fileManager.contentsOfDirectory(atPath: inbox.path)),
                       [
                           "boundary",
                           "other",
                           "fresh",
                           "mismatch",
                           ".foreign.staging",
                           ".wrong.staging",
                           ".unknown.staging"
                       ])
    }

    func testManifestProvesOwnershipAfterMarkerRemovalForUniqueAndLegacyStaging() throws {
        let unique = ".unique.\(UUID().uuidString).staging"
        let foreign = ".foreign.\(UUID().uuidString).staging"
        let invalid = ".invalid.not-a-uuid.staging"
        let missingOwner = ".unowned.\(UUID().uuidString).staging"
        let folders = try [
            write(manifest(id: "unique"), folder: unique),
            write(manifest(id: "legacy"), folder: ".legacy.staging"),
            write(manifest(id: "foreign", sender: "provenance"), folder: foreign),
            write(manifest(id: "invalid"), folder: invalid),
            write(manifest(id: "wrong-id"), folder: ".mismatch.\(UUID().uuidString).staging")
        ]
        let unowned = inbox.appendingPathComponent(missingOwner)
        try fileManager.createDirectory(at: unowned, withIntermediateDirectories: false)
        for directory in folders + [unowned] {
            try fileManager.setAttributes(
                [.modificationDate: now.addingTimeInterval(-3601)],
                ofItemAtPath: directory.path)
        }
        XCTAssertEqual(EcosystemHandoffStager.collectGarbage(root: root, sender: "ifly", now: now), 2)
        XCTAssertFalse(fileManager.fileExists(atPath: folders[0].path))
        XCTAssertFalse(fileManager.fileExists(atPath: folders[1].path))
        XCTAssertEqual(try fileManager.contentsOfDirectory(atPath: inbox.path).count, 4)
    }

    func testOwnedStagingSidecarAndMismatchedManifestCleanup() throws {
        try fileManager.createDirectory(at: inbox, withIntermediateDirectories: true)
        for (id, sender, recipient, mismatch, age) in [
            ("own", "ifly", "icube", false, 3601.0), ("other", "provenance", "icube", false, 3601),
            ("peer", "ifly", "ifly", false, 3601), ("mismatch", "ifly", "icube", true, 3601),
            ("boundary", "ifly", "icube", false, 3600), ("fresh", "ifly", "icube", false, 1)
        ] {
            let directory = inbox.appendingPathComponent(".\(id).\(UUID().uuidString).staging")
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: false)
            let owner = EcosystemHandoffStager.Ownership(sender: sender, id: id, recipient: recipient)
            try JSONEncoder().encode(owner)
                .write(to: directory.appendingPathComponent(EcosystemHandoffStager.ownershipName))
            if mismatch {
                try EcosystemHandoffManifest.encoder().encode(manifest(id: id, sender: "provenance"))
                    .write(to: directory.appendingPathComponent("manifest.json"))
            }
            try fileManager.setAttributes(
                [.modificationDate: now.addingTimeInterval(-age)],
                ofItemAtPath: directory.path)
        }
        XCTAssertEqual(EcosystemHandoffStager.collectGarbage(root: root, sender: "ifly", now: now), 1)
        XCTAssertEqual(try fileManager.contentsOfDirectory(atPath: inbox.path).count, 5)
    }

    func testSymlinkBoundariesCannotPublishDiscoverOrCollectOutsideRoot() throws {
        let file = try source()
        let outside = workspace.appendingPathComponent("outside")
        try fileManager.createDirectory(at: outside, withIntermediateDirectories: false)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        let handoff = root.appendingPathComponent("Handoff")
        try fileManager.createSymbolicLink(at: handoff, withDestinationURL: outside)
        XCTAssertThrowsError(try stage([entry(file)]))
        XCTAssertTrue(EcosystemHandoffInbox.pending(root: root, own: "icube").isEmpty)
        XCTAssertEqual(EcosystemHandoffStager.collectGarbage(root: root, sender: "ifly", now: now), 0)
        XCTAssertTrue(try fileManager.contentsOfDirectory(atPath: outside.path).isEmpty)
        try fileManager.removeItem(at: handoff)
        try fileManager.createDirectory(at: handoff, withIntermediateDirectories: false)
        try fileManager.createSymbolicLink(at: inbox, withDestinationURL: outside)
        XCTAssertThrowsError(try stage([entry(file)]))
        XCTAssertTrue(EcosystemHandoffInbox.pending(root: root, own: "icube").isEmpty)
        XCTAssertEqual(EcosystemHandoffStager.collectGarbage(root: root, sender: "ifly", now: now), 0)
        try fileManager.removeItem(at: inbox)
        let legacy = try write(manifest(id: "outside", date: now.addingTimeInterval(-700_000)))
        try fileManager.moveItem(at: legacy, to: outside.appendingPathComponent("outside"))
        try fileManager.createSymbolicLink(at: legacy, withDestinationURL: outside.appendingPathComponent("outside"))
        XCTAssertTrue(EcosystemHandoffInbox.pending(root: root, own: "icube").isEmpty)
        XCTAssertEqual(EcosystemHandoffStager.collectGarbage(root: root, sender: "ifly", now: now), 0)
        XCTAssertTrue(fileManager.fileExists(atPath: outside.appendingPathComponent("outside/manifest.json").path))
        let link = workspace.appendingPathComponent("link.iso")
        try fileManager.createSymbolicLink(at: link, withDestinationURL: file)
        XCTAssertThrowsError(try stage([entry(link)]))
        XCTAssertThrowsError(try stage([entry(outside)]))
        XCTAssertEqual(try fileManager.contentsOfDirectory(atPath: inbox.path), ["outside"])
    }

    func testConcurrentSameIDPublishesOneWholeTransferAndCleansOnlyLoser() throws {
        let first = try source("first.iso", bytes: "first")
        let second = try source("second.iso", bytes: "second")
        let manager = PausedCopyFileManager()
        let done = expectation(description: "blocked sender completed")
        let entries = [entry(first)]
        let transferRoot = root
        let date = now
        DispatchQueue.global().async {
            defer { done.fulfill() }
            do {
                _ = try EcosystemHandoffStager.stage(
                    entries: entries, to: "icube", from: "ifly", title: "first", system: nil, md5: nil,
                    root: transferRoot, id: "same", now: date, fileManager: manager)
                XCTFail("The later publication must not replace the completed same-ID transfer")
            } catch {
                XCTAssertEqual((error as NSError).domain, NSCocoaErrorDomain)
            }
        }
        defer { manager.resume.signal() }
        XCTAssertEqual(manager.entered.wait(timeout: .now() + 10), .success)
        XCTAssertTrue(EcosystemHandoffInbox.pending(root: root, own: "icube").isEmpty)
        let hidden = try XCTUnwrap(try fileManager.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil)
            .first)
        XCTAssertTrue(hidden.lastPathComponent.hasSuffix(".staging"))
        XCTAssertTrue(fileManager.fileExists(atPath: hidden.appendingPathComponent(".sender.json").path))
        XCTAssertEqual(EcosystemHandoffStager.collectGarbage(root: root, sender: "ifly", now: Date()), 0)
        let winner = try stage([entry(second)], id: "same")
        XCTAssertEqual(EcosystemHandoffInbox.pending(root: root, own: "icube").map(\.manifest), [winner])
        XCTAssertTrue(fileManager.fileExists(atPath: hidden.path))
        manager.resume.signal()
        wait(for: [done], timeout: 10)
        XCTAssertEqual(try fileManager.contentsOfDirectory(atPath: inbox.path), ["same"])
        XCTAssertEqual(try Data(contentsOf: inbox.appendingPathComponent("same/files/disc.iso")), Data("second".utf8))
    }
}
