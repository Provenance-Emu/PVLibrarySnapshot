import Foundation

/// App Group presence record describing an app and the handoffs it advertises.
public struct EcosystemPresence: Codable, Equatable, Sendable {
    public var version: Int
    public var scheme: String
    public var bundleID: String
    public var appVersion: String
    public var build: String
    /// Highest hand-off version this app receives. 0: it does not receive.
    public var handoff: Int
    /// Hand-off kinds it receives.
    public var accepts: [String]
    /// System ids it takes games for. Empty: any system.
    public var systems: [String]
    public var updated: Date

    public init(
        version: Int, scheme: String, bundleID: String, appVersion: String, build: String,
        handoff: Int, accepts: [String], systems: [String], updated: Date
    ) {
        self.version = version
        self.scheme = scheme
        self.bundleID = bundleID
        self.appVersion = appVersion
        self.build = build
        self.handoff = handoff
        self.accepts = accepts
        self.systems = systems
        self.updated = updated
    }
}
