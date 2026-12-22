import Darwin
import Foundation

/// Literal IPs only. Resolving a DNS name or expanding an SSH alias must never opt it into a network rule.
struct CredentialNetwork: Hashable, Codable, CustomStringConvertible {
    private let bytes: [UInt8]
    let prefix: Int

    static func address(_ value: String) -> [UInt8]? {
        guard !value.isEmpty, value.utf8.count < INET6_ADDRSTRLEN, value.isLine else { return nil }
        // Darwin also accepts zero-padded octets, which other address parsers can interpret differently.
        if value.contains("."), let dotted = value.split(separator: ":").last {
            guard !dotted.split(separator: ".").contains(where: { $0.count > 1 && $0.first == "0" }) else { return nil }
        }
        let v6 = value.contains(":")
        var bytes = [UInt8](repeating: 0, count: v6 ? 16 : 4)
        guard value.withCString({ inet_pton(v6 ? AF_INET6 : AF_INET, $0, &bytes) }) == 1 else { return nil }
        return bytes
    }

    static func parseList(_ text: String) throws -> [Self]? {
        guard !text.clean.isEmpty else { return nil }
        let parts = text.parts
        guard !parts.isEmpty else {
            throw Failure(
                L("请输入 IP 或网段，清空可取消限制", "Enter an IP or network, or clear the field to remove the restriction."))
        }
        return try parts.map(Self.init)
    }

    init(_ value: String) throws {
        let fields = value.clean.components(separatedBy: "/")
        let invalid = Failure(L("请输入 IP 或网段，例如 192.0.2.0/24", "Enter an IP or network such as 192.0.2.0/24"))
        guard fields.count <= 2, let address = Self.address(fields[0]) else { throw invalid }
        let width = address.count * 8
        let bits = fields.count == 1 ? width : Int(fields[1]) ?? 0
        guard (1...width).contains(bits), fields.count == 1 || String(bits) == fields[1] else { throw invalid }
        prefix = bits
        bytes = address.enumerated().map { i, octet in
            octet & (UInt8.max << min(8, max(0, (i + 1) * 8 - bits)))
        }
        guard address == bytes else {
            throw Failure(L("请填写网段起始地址", "Use the network address") + " · " + description)
        }
    }

    func contains(_ address: [UInt8]) -> Bool {
        guard address.count == bytes.count else { return false }
        let full = prefix / 8
        let tail = prefix % 8
        guard address.prefix(full).elementsEqual(bytes.prefix(full)) else { return false }
        return tail == 0 || (address[full] ^ bytes[full]) >> (8 - tail) == 0
    }

    var description: String {
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        _ = inet_ntop(bytes.count == 4 ? AF_INET : AF_INET6, bytes, &buffer, socklen_t(INET6_ADDRSTRLEN))
        return String(cString: buffer) + (prefix == bytes.count * 8 ? "" : "/\(prefix)")
    }

    init(from decoder: Decoder) throws {
        try self.init(decoder.singleValueContainer().decode(String.self))
    }

    func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        try value.encode(description)
    }
}

extension Credential {
    var scoped: Bool { networks?.isEmpty == false }

    func accepts(user: String) -> Bool {
        user.isEmpty || user == login.user
    }
}

extension Library {
    /// Only new sessions and Quick Connect use suggestions. Saved sessions always resolve their own binding.
    func suggestedCredential(for host: Host) -> Credential? {
        guard host.transport.usesSSH, !credentials.isEmpty else { return nil }
        var match: Credential?
        let literal = host.host.clean
        let value = literal.first == "[" && literal.last == "]" ? String(literal.dropFirst().dropLast()) : literal
        if let address = CredentialNetwork.address(value) {
            var longest = -1
            for credential in credentials {
                for range in credential.networks ?? [] where range.prefix > longest && range.contains(address) {
                    longest = range.prefix
                    match = credential
                }
            }
        }
        if match == nil, let fallback = credentials[id: defaultCredential], !fallback.scoped {
            match = fallback
        }
        // A typed user wins. Do not fall through to a broader rule if a more specific rule disagrees.
        guard let match, match.accepts(user: host.login.user), !match.login.missingKey else { return nil }
        return match
    }
}

enum QuickLogin: Equatable {
    case automatic, manual
    case shared(UUID)

    func credential(for host: Host, in library: Library) throws -> Credential? {
        switch self {
        case .automatic: return library.suggestedCredential(for: host)
        case .manual: return nil
        case .shared(let id):
            guard let ref = library.credentials[id: id] else {
                throw Failure(L("凭据已移除，请重新选择", "Credential removed. Choose again."))
            }
            guard ref.accepts(user: host.login.user) else {
                throw Failure(
                    L("用户名与所选凭据不同，请检查用户名或改用独立登录", "User does not match. Check the name or use individual login."))
            }
            return ref
        }
    }

    func prepare(_ input: String, in library: Library, confirm: (Host, Credential) -> Bool?) throws -> Host? {
        var host = try Host.quick(input)
        guard let credential = try credential(for: host, in: library) else { return host }
        // A global default alone doesn't authorize silently sending a password to an arbitrary new server.
        if self == .automatic && !credential.scoped {
            guard let use = confirm(host, credential) else { return nil }
            if !use { return host }
        }
        host.credential = credential.id
        return host
    }
}

extension Catalog {
    @discardableResult
    func toggleDefaultCredential(_ id: UUID) -> Bool {
        update { library in
            guard library.credentials[id: id] != nil else { throw Failure(L("凭据已移除", "Credential removed")) }
            library.defaultCredential = library.defaultCredential == id ? nil : id
        }
    }
}
