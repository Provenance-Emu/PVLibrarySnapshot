import Foundation
@testable import PVLibrarySnapshot
import XCTest

final class PausedCopyFileManager: FileManager, @unchecked Sendable {
    let entered = DispatchSemaphore(value: 0)
    let resume = DispatchSemaphore(value: 0)

    override func copyItem(at srcURL: URL, to dstURL: URL) throws {
        entered.signal()
        guard resume.wait(timeout: .now() + 15) == .success else { throw CocoaError(.fileWriteUnknown) }
        try super.copyItem(at: srcURL, to: dstURL)
    }
}

final class FailingStageFileManager: FileManager, @unchecked Sendable {
    enum Mode: CaseIterable { case directory, manifest, markerRemoval, rename }
    let mode: Mode

    init(mode: Mode) {
        self.mode = mode
    }

    override func createDirectory(at url: URL, withIntermediateDirectories createIntermediates: Bool,
                                  attributes: [FileAttributeKey: Any]? = nil) throws {
        if mode == .directory, url.lastPathComponent == "files" {
            throw CocoaError(.fileWriteOutOfSpace)
        }
        try super.createDirectory(at: url, withIntermediateDirectories: createIntermediates, attributes: attributes)
    }

    override func copyItem(at srcURL: URL, to dstURL: URL) throws {
        try super.copyItem(at: srcURL, to: dstURL)
        if mode == .manifest {
            // Reproduce a manifest write failure after a successful payload copy.
            let staging = dstURL.deletingLastPathComponent().deletingLastPathComponent()
            try super.createDirectory(
                at: staging.appendingPathComponent("manifest.json"),
                withIntermediateDirectories: false)
        }
    }

    override func removeItem(at url: URL) throws {
        if mode == .markerRemoval, url.lastPathComponent == ".sender.json" {
            throw CocoaError(.fileWriteNoPermission)
        }
        try super.removeItem(at: url)
    }

    override func moveItem(at srcURL: URL, to dstURL: URL) throws {
        XCTAssertFalse(fileExists(atPath: srcURL.appendingPathComponent(".sender.json").path))
        XCTAssertNotNil(HandoffStorage.manifest(in: srcURL, fileManager: self))
        if mode == .rename {
            throw CocoaError(.fileWriteNoPermission)
        }
        try super.moveItem(at: srcURL, to: dstURL)
    }
}
