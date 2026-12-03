// Copyright © 2026 Provenance Emu. All rights reserved.
// Extracted from public Provenance PVLibrary ecosystem handoff transport.

import Foundation

/// File transport only. Hosts classify paths/roles and choose an entitled Ecosystem root.
public enum EcosystemHandoffStager {
    public enum StageError: Error, Equatable {
        case noFiles
        case unsafePath(String)
        case invalidIdentifier(String)
    }

    /// Host-classified file below the transfer's `files/` directory. Roles are opaque.
    public struct Entry: Equatable, Sendable {
        public let source: URL
        public let relativePath: String
        public let role: String

        public init(source: URL, relativePath: String, role: String) {
            self.source = source
            self.relativePath = relativePath
            self.role = role
        }
    }

    static let staleAfter: TimeInterval = 7 * 24 * 60 * 60
    static let stagingStaleAfter: TimeInterval = 60 * 60
    static let ownershipName = ".sender.json"

    struct Ownership: Codable {
        let sender: String
        let id: String
        let recipient: String
    }

    // Host metadata remains explicit to preserve existing adapters.
    // swiftlint:disable function_parameter_count
    /// Publishes by a same-directory rename after every copy and manifest write succeeds.
    /// Concurrent attempts use separate staging directories; a completed ID is never replaced.
    /// Invalid inputs throw `StageError`; filesystem errors propagate unchanged.
    public static func stage(
        entries: [Entry], to peer: String, from sender: String, title: String,
        system: String?, md5: String?, root: URL, id: String = UUID().uuidString,
        now: Date = Date(), fileManager: FileManager = .default) throws
        -> EcosystemHandoffManifest {
        guard !entries.isEmpty else { throw StageError.noFiles }
        for identifier in [peer, sender, id] {
            guard HandoffStorage.isIdentifier(identifier) else { throw StageError.invalidIdentifier(identifier) }
        }
        for entry in entries {
            guard EcosystemHandoffInbox.isSafeRelativePath(entry.relativePath) else {
                throw StageError.unsafePath(entry.relativePath)
            }
        }
        let inbox = try HandoffStorage.inbox(root: root, scheme: peer, create: true, fileManager: fileManager)
        let staging = inbox.appendingPathComponent(".\(id).\(UUID().uuidString).staging", isDirectory: true)
        // Exclusive creation: no attempt may clean up a directory owned by another attempt.
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: false)
        let directoryLock = try HandoffDirectoryLock(staging, newlyCreated: true)
        defer { directoryLock.close() }
        do {
            try directoryLock.acquire(nonBlocking: false)
            guard directoryLock.matches(staging) else { throw CocoaError(.fileNoSuchFile) }
            let ownership = Ownership(sender: sender, id: id, recipient: peer.lowercased())
            try JSONEncoder().encode(ownership).write(
                to: staging.appendingPathComponent(ownershipName),
                options: .atomic)
            let files = staging.appendingPathComponent("files", isDirectory: true)
            try fileManager.createDirectory(at: files, withIntermediateDirectories: false)
            let manifestFiles = try copy(entries, into: files, fileManager: fileManager)
            let manifest = EcosystemHandoffManifest(
                version: 1, id: id, from: sender, to: peer.lowercased(), created: now,
                kind: "game", title: title, system: system, md5: md5?.lowercased(), files: manifestFiles)
            try EcosystemHandoffManifest.encoder().encode(manifest)
                .write(to: staging.appendingPathComponent("manifest.json"), options: .atomic)
            // Once complete, the manifest proves ownership. Keep staging-only metadata
            // out of the published tree consumed by existing hosts.
            try fileManager.removeItem(at: staging.appendingPathComponent(ownershipName))
            try fileManager.moveItem(at: staging, to: inbox.appendingPathComponent(id, isDirectory: true))
            return manifest
        } catch {
            if directoryLock.matches(staging) {
                try? fileManager.removeItem(at: staging)
            }
            throw error
        }
    }

    // swiftlint:enable function_parameter_count

    /// Removes this sender's completed transfers after seven days and owned staging after one hour.
    /// Legacy staging needs a matching manifest to establish ownership. Unowned, malformed,
    /// mismatched and linked directories are left intact, including legacy staging without a manifest.
    /// A nonblocking directory lock skips active transfers regardless of their age.
    @discardableResult
    public static func collectGarbage(
        root: URL, sender: String, now: Date = Date(), fileManager: FileManager = .default)
        -> Int {
        guard HandoffStorage.isIdentifier(sender),
              let handoff = try? HandoffStorage.handoff(root: root, create: false, fileManager: fileManager),
              let inboxes = try? fileManager.contentsOfDirectory(at: handoff, includingPropertiesForKeys: nil)
        else { return 0 }
        var removed = 0
        for inbox in inboxes {
            let peer = inbox.lastPathComponent
            guard HandoffStorage.isIdentifier(peer), peer == peer.lowercased(),
                  HandoffStorage.isType(inbox, .typeDirectory, fileManager: fileManager),
                  let items = try? fileManager.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil)
            else { continue }
            for item in items where collect(item, peer: peer, sender: sender, now: now, fileManager: fileManager) {
                removed += 1
            }
        }
        return removed
    }

    private static func copy(
        _ entries: [Entry], into files: URL, fileManager: FileManager) throws
        -> [EcosystemHandoffManifest.File] {
        var manifestFiles: [EcosystemHandoffManifest.File] = []
        for entry in entries {
            // copyItem would otherwise preserve a symbolic link (or recursively copy a directory).
            let sourceAttributes = try fileManager.attributesOfItem(atPath: entry.source.path)
            guard sourceAttributes[.type] as? FileAttributeType == .typeRegular else {
                throw CocoaError(.fileReadInvalidFileName)
            }
            let destination = files.appendingPathComponent(entry.relativePath)
            try fileManager.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            try fileManager.copyItem(at: entry.source, to: destination)
            let size = try (fileManager.attributesOfItem(atPath: destination.path)[.size] as? NSNumber)?
                .int64Value ?? 0
            manifestFiles.append(.init(path: entry.relativePath, role: entry.role, size: size))
        }
        return manifestFiles
    }

    private static func collect(
        _ item: URL, peer: String, sender: String, now: Date, fileManager: FileManager)
        -> Bool {
        // A stale mtime does not establish abandonment: a large payload can take hours to copy.
        // Acquire before reading eligibility, then recheck the locked inode immediately before removal.
        guard let directoryLock = try? HandoffDirectoryLock(item) else { return false }
        defer { directoryLock.close() }
        guard (try? directoryLock.acquire(nonBlocking: true)) != nil,
              directoryLock.matches(item),
              isGarbage(item, peer: peer, sender: sender, now: now, fileManager: fileManager),
              directoryLock.matches(item) else { return false }
        return (try? fileManager.removeItem(at: item)) != nil
    }

    private static func isGarbage(
        _ item: URL, peer: String, sender: String, now: Date, fileManager: FileManager)
        -> Bool {
        let name = item.lastPathComponent
        let staging = name.hasPrefix(".") && name.hasSuffix(".staging")
        let manifest = HandoffStorage.manifest(in: item, fileManager: fileManager)
        if staging {
            let attributes = try? fileManager.attributesOfItem(atPath: item.path)
            guard let modified = attributes?[.modificationDate] as? Date,
                  now.timeIntervalSince(modified) > stagingStaleAfter else { return false }
        } else {
            guard let manifest, HandoffStorage.isIdentifier(name), manifest.id == name,
                  now.timeIntervalSince(manifest.created) > staleAfter else { return false }
        }
        return provesOwnership(item, manifest: manifest, peer: peer, sender: sender, fileManager: fileManager)
    }

    private static func provesOwnership(
        _ item: URL, manifest: EcosystemHandoffManifest?, peer: String, sender: String, fileManager: FileManager)
        -> Bool {
        let manifestURL = item.appendingPathComponent("manifest.json")
        let hasManifest = (try? fileManager.attributesOfItem(atPath: manifestURL.path)) != nil
        if hasManifest {
            guard let manifest, manifest.from == sender, manifest.to.lowercased() == peer else { return false }
        }
        let ownerURL = item.appendingPathComponent(ownershipName)
        let id: String
        if (try? fileManager.attributesOfItem(atPath: ownerURL.path)) != nil {
            guard HandoffStorage.isType(ownerURL, .typeRegular, fileManager: fileManager),
                  let data = try? Data(contentsOf: ownerURL),
                  let owner = try? JSONDecoder().decode(Ownership.self, from: data),
                  owner.sender == sender, owner.recipient == peer,
                  manifest.map({ $0.id == owner.id }) ?? true else { return false }
            id = owner.id
        } else {
            guard let manifest else { return false }
            id = manifest.id
        }
        guard HandoffStorage.isIdentifier(id) else { return false }
        return item.lastPathComponent == id || HandoffStorage.isStagingName(item.lastPathComponent, id: id)
    }
}

/// Internal filesystem boundary. Root is host-owned; transport children must be real directories.
enum HandoffStorage {
    static func isIdentifier(_ value: String) -> Bool {
        EcosystemHandoffInbox.isSafeRelativePath(value) && !value.contains("/")
    }

    static func isStagingName(_ name: String, id: String) -> Bool {
        if name == ".\(id).staging" {
            return true
        }
        let prefix = ".\(id)."
        let suffix = ".staging"
        guard name.hasPrefix(prefix), name.hasSuffix(suffix) else { return false }
        let attempt = name.dropFirst(prefix.count).dropLast(suffix.count)
        return UUID(uuidString: String(attempt)) != nil
    }

    static func isType(_ url: URL, _ type: FileAttributeType, fileManager: FileManager) -> Bool {
        (try? fileManager.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == type
    }

    static func handoff(root: URL, create: Bool, fileManager: FileManager) throws -> URL {
        // Resolve the trusted root (e.g. /tmp vs /private/tmp), never an untrusted child.
        let root = root.resolvingSymlinksInPath()
        if create {
            try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        }
        guard isType(root, .typeDirectory, fileManager: fileManager) else { throw CocoaError(.fileReadNoSuchFile) }
        return try directory(root.appendingPathComponent("Handoff"), create: create, fileManager: fileManager)
    }

    static func inbox(root: URL, scheme: String, create: Bool, fileManager: FileManager) throws -> URL {
        guard isIdentifier(scheme) else { throw EcosystemHandoffStager.StageError.invalidIdentifier(scheme) }
        let parent = try handoff(root: root, create: create, fileManager: fileManager)
        return try directory(
            parent.appendingPathComponent(scheme.lowercased()),
            create: create,
            fileManager: fileManager)
    }

    private static func directory(_ url: URL, create: Bool, fileManager: FileManager) throws -> URL {
        if create, (try? fileManager.attributesOfItem(atPath: url.path)) == nil {
            do { try fileManager.createDirectory(at: url, withIntermediateDirectories: false) } catch {
                // Another sender may have created this shared parent concurrently.
                guard isType(url, .typeDirectory, fileManager: fileManager) else { throw error }
            }
        }
        guard isType(url, .typeDirectory, fileManager: fileManager) else { throw CocoaError(.fileReadInvalidFileName) }
        return url
    }

    static func manifest(in directory: URL, fileManager: FileManager) -> EcosystemHandoffManifest? {
        let url = directory.appendingPathComponent("manifest.json")
        guard isType(url, .typeRegular, fileManager: fileManager),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? EcosystemHandoffManifest.decoder().decode(EcosystemHandoffManifest.self, from: data)
    }
}
