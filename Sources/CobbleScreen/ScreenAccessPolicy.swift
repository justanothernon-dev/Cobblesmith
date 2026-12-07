import SmithCore

public struct ScreenScopeContext: Sendable, Equatable {
    public let scopeRule: ScopeDomainRule?
    public let ownerTokenDigest: String?
    public var isOwner: Bool { scopeRule == nil }
}
