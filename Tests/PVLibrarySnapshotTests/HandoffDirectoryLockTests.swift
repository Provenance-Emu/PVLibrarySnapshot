import Foundation
@testable import PVLibrarySnapshot
import XCTest
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

#if os(macOS) || os(Linux)
    final class HandoffDirectoryLockTests: XCTestCase {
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

        func testStalePausedCopySurvivesConcurrentGCAndRemainsLockedThroughRename() throws {
            let file = workspace.appendingPathComponent("game.iso")
            try Data("whole game".utf8).write(to: file)
            let manager = PausedPublicationFileManager()
            let done = expectation(description: "sender completed")
            let transferRoot = root
            let created = Date().addingTimeInterval(-EcosystemHandoffStager.staleAfter - 1)
            DispatchQueue.global().async {
                defer { done.fulfill() }
                do {
                    _ = try EcosystemHandoffStager.stage(
                        entries: [.init(source: file, relativePath: "game.iso", role: "primary")],
                        to: "icube", from: "ifly", title: "game", system: nil, md5: nil, root: transferRoot,
                        id: "active", now: created, fileManager: manager)
                } catch { XCTFail("Active transfer failed: \(error)") }
            }
            defer {
                manager.resumeCopy.signal()
                manager.resumeRename.signal()
                manager.resumePublished.signal()
            }
            XCTAssertEqual(manager.copyEntered.wait(timeout: .now() + 10), .success)
            let staging = try XCTUnwrap(try fileManager.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil)
                .first)
            try age(staging)
            // A real second process must also be unable to acquire the directory inode.
            XCTAssertEqual(try probe(directory: staging), 75)
            XCTAssertEqual(collect(), 0)
            XCTAssertTrue(fileManager.fileExists(atPath: staging.appendingPathComponent(".sender.json").path))
            manager.resumeCopy.signal()
            XCTAssertEqual(manager.renameEntered.wait(timeout: .now() + 10), .success)
            XCTAssertFalse(fileManager.fileExists(atPath: staging.appendingPathComponent(".sender.json").path))
            try age(staging)
            XCTAssertEqual(collect(), 0, "Marker-free publication interval must remain leased")
            XCTAssertEqual(try probe(directory: staging), 75)
            manager.resumeRename.signal()
            XCTAssertEqual(manager.publishedEntered.wait(timeout: .now() + 10), .success)
            let published = inbox.appendingPathComponent("active")
            XCTAssertEqual(collect(), 0, "The lock must survive publication even for an old manifest")
            XCTAssertEqual(try probe(directory: published), 75)
            manager.resumePublished.signal()
            wait(for: [done], timeout: 10)
            XCTAssertEqual(try probe(directory: published), 0, "Sender must release its renamed directory lock")
            XCTAssertEqual(
                try Data(contentsOf: published.appendingPathComponent("files/game.iso")),
                Data("whole game".utf8))
            XCTAssertEqual(try Set(fileManager.contentsOfDirectory(atPath: published.path)), ["files", "manifest.json"])
        }

        func testProcessExitReleasesStaleAttemptForReclamation() throws {
            for hasManifest in [false, true] {
                let directory = try staleAttempt(id: UUID().uuidString, hasManifest: hasManifest)
                let child = Process()
                let input = Pipe()
                configurePeer(child, directory: directory, mode: "hold")
                child.standardInput = input
                try child.run()
                defer {
                    if child.isRunning {
                        child.terminate(); child.waitUntilExit()
                    }
                }
                let ready = directory.appendingPathComponent(".peer-ready")
                let started = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    FileManager.default.fileExists(atPath: ready.path)
                }, object: nil)
                wait(for: [started], timeout: 10)
                try age(directory)
                XCTAssertEqual(collect(), 0, "A stale attempt with a live owner must survive")
                XCTAssertTrue(fileManager.fileExists(atPath: directory.path))
                // Exit without explicitly unlocking: the kernel must release the process's descriptor.
                if hasManifest {
                    child.terminate()
                    child.waitUntilExit()
                    XCTAssertEqual(child.terminationReason, .uncaughtSignal)
                } else {
                    try input.fileHandleForWriting.write(contentsOf: Data("X".utf8))
                    child.waitUntilExit()
                    XCTAssertEqual(child.terminationStatus, 0)
                }
                XCTAssertEqual(collect(), 1, "An abandoned owned attempt must become reclaimable")
                XCTAssertFalse(fileManager.fileExists(atPath: directory.path))
            }
        }

        func testDirectoryIdentityRejectsRenameReplacementAndSymlink() throws {
            let original = try staleAttempt(id: "original", hasManifest: true)
            let lease = try HandoffDirectoryLock(original)
            defer { lease.close() }
            try lease.acquire(nonBlocking: false)
            XCTAssertTrue(lease.matches(original))
            let moved = workspace.appendingPathComponent("moved")
            try fileManager.moveItem(at: original, to: moved)
            XCTAssertFalse(lease.matches(original))
            XCTAssertTrue(lease.matches(moved), "The lock must follow the inode through rename")
            try fileManager.createDirectory(at: original, withIntermediateDirectories: false)
            XCTAssertFalse(lease.matches(original))
            try fileManager.removeItem(at: original)
            try fileManager.createSymbolicLink(at: original, withDestinationURL: moved)
            XCTAssertFalse(lease.matches(original))
            XCTAssertThrowsError(try HandoffDirectoryLock(original))
        }

        func testGCRechecksIdentityAfterReadingEligibility() throws {
            let directory = try staleAttempt(id: "swap", hasManifest: true)
            let manager = ReplacingManifestFileManager(
                directory: directory,
                saved: workspace.appendingPathComponent("saved"))
            XCTAssertEqual(collect(manager: manager), 0)
            XCTAssertTrue(manager.replaced)
            XCTAssertTrue(fileManager.fileExists(atPath: directory.appendingPathComponent("manifest.json").path))
        }

        func testOpenFailureRemovesOnlyNewEmptyDirectory() throws {
            let empty = workspace.appendingPathComponent("empty")
            try fileManager.createDirectory(at: empty, withIntermediateDirectories: false)
            XCTAssertThrowsError(try HandoffDirectoryLock(
                empty,
                newlyCreated: true,
                openDirectory: deniedOpen)) { error in
                XCTAssertEqual((error as NSError).domain, NSPOSIXErrorDomain)
                XCTAssertEqual((error as NSError).code, Int(EACCES))
            }
            XCTAssertFalse(fileManager.fileExists(atPath: empty.path))
            let populated = workspace.appendingPathComponent("populated")
            try fileManager.createDirectory(at: populated, withIntermediateDirectories: false)
            let payload = populated.appendingPathComponent("keep")
            try Data("keep".utf8).write(to: payload)
            XCTAssertThrowsError(try HandoffDirectoryLock(populated, newlyCreated: true, openDirectory: deniedOpen))
            XCTAssertEqual(try Data(contentsOf: payload), Data("keep".utf8))
            let link = workspace.appendingPathComponent("link")
            try fileManager.createSymbolicLink(at: link, withDestinationURL: populated)
            XCTAssertThrowsError(try HandoffDirectoryLock(link, newlyCreated: true, openDirectory: deniedOpen))
            XCTAssertEqual(try fileManager.destinationOfSymbolicLink(atPath: link.path), populated.path)
            try fileManager.createDirectory(at: empty, withIntermediateDirectories: false)
            XCTAssertThrowsError(try HandoffDirectoryLock(empty, openDirectory: deniedOpen))
            XCTAssertTrue(
                fileManager.fileExists(atPath: empty.path),
                "GC must not remove an unowned directory on open failure")
        }

        private func deniedOpen(_: URL) -> Int32 {
            errno = EACCES
            return -1
        }

        private func collect(manager: FileManager = .default) -> Int {
            EcosystemHandoffStager.collectGarbage(root: root, sender: "ifly", fileManager: manager)
        }

        private func age(_ directory: URL) throws {
            try fileManager.setAttributes(
                [.modificationDate: Date().addingTimeInterval(-7200)],
                ofItemAtPath: directory.path)
        }

        private func staleAttempt(id: String, hasManifest: Bool) throws -> URL {
            let directory = inbox.appendingPathComponent(".\(id).\(UUID().uuidString).staging")
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            if hasManifest {
                let manifest = EcosystemHandoffManifest(
                    version: 1, id: id, from: "ifly", to: "icube", created: Date(), kind: "game", title: "game",
                    files: [])
                try EcosystemHandoffManifest.encoder().encode(manifest)
                    .write(to: directory.appendingPathComponent("manifest.json"))
            } else {
                let owner = EcosystemHandoffStager.Ownership(sender: "ifly", id: id, recipient: "icube")
                try JSONEncoder().encode(owner).write(to: directory.appendingPathComponent(".sender.json"))
            }
            try age(directory)
            return directory
        }

        private func probe(directory: URL) throws -> Int32 {
            let child = Process()
            configurePeer(child, directory: directory, mode: "probe")
            try child.run()
            child.waitUntilExit()
            return child.terminationStatus
        }

        /// Re-exec a selected test as a fresh process; no runtime compiler or external interpreter.
        private func configurePeer(_ child: Process, directory: URL, mode: String) {
            #if os(macOS)
                child.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
                child.arguments = ["xctest", "-XCTest", "PVLibrarySnapshotTests.HandoffDirectoryLockTests/testLockPeer",
                                   Bundle(for: Self.self).bundlePath]
            #else
                child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
                child.arguments = ["PVLibrarySnapshotTests.HandoffDirectoryLockTests/testLockPeer"]
            #endif
            var environment = ProcessInfo.processInfo.environment
            environment["PV_HANDOFF_LOCK_PEER_DIRECTORY"] = directory.path
            environment["PV_HANDOFF_LOCK_PEER_MODE"] = mode
            environment.removeValue(forKey: "XCTestConfigurationFilePath")
            child.environment = environment
            child.standardOutput = FileHandle.nullDevice
            child.standardError = FileHandle.nullDevice
        }

        func testLockPeer() throws {
            let environment = ProcessInfo.processInfo.environment
            guard let path = environment["PV_HANDOFF_LOCK_PEER_DIRECTORY"],
                  let mode = environment["PV_HANDOFF_LOCK_PEER_MODE"] else { return }
            let directory = URL(fileURLWithPath: path)
            do {
                let lease = try HandoffDirectoryLock(directory)
                defer { lease.close() }
                do { try lease.acquire(nonBlocking: true) } catch {
                    let code = (error as NSError).code
                    _exit(code == Int(EWOULDBLOCK) || code == Int(EAGAIN) ? 75 : 92)
                }
                if mode == "hold" {
                    try Data().write(to: directory.appendingPathComponent(".peer-ready"))
                    _ = FileHandle.standardInput.readData(ofLength: 1)
                }
                // Deliberately bypass defer to exercise kernel release on process death.
                _exit(0)
            } catch { _exit(91) }
        }
    }

    private final class PausedPublicationFileManager: FileManager, @unchecked Sendable {
        let copyEntered = DispatchSemaphore(value: 0)
        let resumeCopy = DispatchSemaphore(value: 0)
        let renameEntered = DispatchSemaphore(value: 0)
        let resumeRename = DispatchSemaphore(value: 0)
        let publishedEntered = DispatchSemaphore(value: 0)
        let resumePublished = DispatchSemaphore(value: 0)

        override func copyItem(at srcURL: URL, to dstURL: URL) throws {
            copyEntered.signal()
            guard resumeCopy.wait(timeout: .now() + 30) == .success else { throw CocoaError(.fileWriteUnknown) }
            try super.copyItem(at: srcURL, to: dstURL)
        }

        override func moveItem(at srcURL: URL, to dstURL: URL) throws {
            renameEntered.signal()
            guard resumeRename.wait(timeout: .now() + 30) == .success else { throw CocoaError(.fileWriteUnknown) }
            try super.moveItem(at: srcURL, to: dstURL)
            publishedEntered.signal()
            guard resumePublished.wait(timeout: .now() + 30) == .success else { throw CocoaError(.fileWriteUnknown) }
        }
    }

    private final class ReplacingManifestFileManager: FileManager, @unchecked Sendable {
        let directory: URL
        let saved: URL
        var replaced = false

        init(directory: URL, saved: URL) {
            self.directory = directory.resolvingSymlinksInPath()
            self.saved = saved
        }

        override func attributesOfItem(atPath path: String) throws -> [FileAttributeKey: Any] {
            let requested = URL(fileURLWithPath: path)
            if !replaced, requested.lastPathComponent == "manifest.json",
               requested.deletingLastPathComponent().lastPathComponent == directory.lastPathComponent {
                replaced = true
                try super.moveItem(at: directory, to: saved)
                try super.copyItem(at: saved, to: directory)
            }
            return try super.attributesOfItem(atPath: path)
        }
    }
#endif
