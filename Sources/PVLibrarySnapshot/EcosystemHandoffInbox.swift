// Copyright © 2026 Provenance Emu. All rights reserved.
// Extracted from public Provenance PVLibrary ecosystem handoff transport.

import Foundation

/// Discovery only. Hosts retain acceptance, placement, retry and library policy.
public enum EcosystemHandoffInbox {
    public struct Pending: Equatable, Sendable {
        public let directory: URL
        public let manifest: EcosystemHandoffManifest

        public init(directory: URL, manifest: EcosystemHandoffManifest) {
            self.directory = directory
            self.manifest = manifest
        }
    }

    /// Complete v1 game handoffs addressed to this host, oldest first. Unknown wire versions
    /// and kinds remain on disk. Symlinks and directory/manifest ID mismatches are ignored.
    public static func pending(root: URL, own: String, fileManager: FileManager = .default) -> [Pending] {
        guard let inbox = try? HandoffStorage.inbox(root: root, scheme: own, create: false, fileManager: fileManager),
              let items = try? fileManager.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil)
        else { return [] }
        return items.compactMap { item -> Pending? in
            let name = item.lastPathComponent
            guard HandoffStorage.isIdentifier(name), HandoffStorage.isType(
                      item,
                      .typeDirectory,
                      fileManager: fileManager),
                let manifest = HandoffStorage.manifest(in: item, fileManager: fileManager),
                manifest.id == name, manifest.version == 1, manifest.kind == "game",
                manifest.to.lowercased() == own.lowercased() else { return nil }
            return Pending(directory: item, manifest: manifest)
        }.sorted {
            if $0.manifest.created == $1.manifest.created {
                return $0.manifest.id < $1.manifest.id
            }
            return $0.manifest.created < $1.manifest.created
        }
    }

    /// Lexical check only; hosts must also reject symlinks during file placement.
    /// Paths may not contain empty, hidden, dot, traversal, backslash or NUL components.
    public static func isSafeRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\"), !path.contains("\0") else { return false }
        return path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
            !$0.isEmpty && !$0.hasPrefix(".")
        }
    }
}
