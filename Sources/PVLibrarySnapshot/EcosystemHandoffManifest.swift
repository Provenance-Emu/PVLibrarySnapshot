import Foundation

/// Versioned manifest exchanged in the ecosystem App Group. Receivers interpret the kind and file roles.
public struct EcosystemHandoffManifest: Codable, Equatable, Sendable {
    public struct File: Codable, Equatable, Sendable {
        /// Path below `files/`, forward slashes, never absolute, no `..`.
        public var path: String
        /// `primaryRole` for a file the receiver adds to its library (a disc image,
        /// an index, an arcade set); `companionRole` for a file one of those needs
        /// beside it (a track, a NAOMI GD-ROM CHD).
        public var role: String
        public var size: Int64

        public init(path: String, role: String, size: Int64) {
            self.path = path
            self.role = role
            self.size = size
        }
    }

    public static let primaryRole = "primary"
    public static let companionRole = "companion"

    public var version: Int
    /// Also the hand-off's directory name.
    public var id: String
    /// Sender's scheme.
    public var from: String
    /// Recipient's scheme.
    public var to: String
    public var created: Date
    public var kind: String
    /// Display title, for the receiver's messages.
    public var title: String
    /// System id as the sender knows it (`dreamcast`, `naomi`, …), a hint only.
    public var system: String?
    /// Lowercase MD5 of the primary file as the sender's library has it.
    public var md5: String?
    public var files: [File]

    public init(
        version: Int, id: String, from: String, to: String, created: Date, kind: String,
        title: String, system: String? = nil, md5: String? = nil, files: [File]
    ) {
        self.version = version
        self.id = id
        self.from = from
        self.to = to
        self.created = created
        self.kind = kind
        self.title = title
        self.system = system
        self.md5 = md5
        self.files = files
    }

    /// JSON as every app in the drop box writes it: ISO 8601 dates without
    /// fractional seconds, which is what `.iso8601` decodes.
    public static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    public static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
