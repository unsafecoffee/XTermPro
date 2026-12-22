import Foundation

/// Only stable, canonical GitHub tags are eligible. Never sort versions as strings.
struct UpdateVersion: Comparable, CustomStringConvertible {
    private let parts: [Int]
    var description: String { parts.map(String.init).joined(separator: ".") }
    static let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.15"

    init?(_ value: String) {
        let fields = value.split(separator: ".", omittingEmptySubsequences: false)
        guard fields.count == 3 else { return nil }
        parts = fields.compactMap { Int($0) }
        guard parts.count == 3, parts.allSatisfy({ $0 >= 0 }), description == value else { return nil }
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.parts.lexicographicallyPrecedes(rhs.parts) }
}

struct UpdateRelease: Equatable {
    let version: UpdateVersion
    let size: UInt64
    static let zip = "XTerm-Pro-universal.zip"
    private var prefix: String { "https://github.com/unsafecoffee/XTermPro/releases/download/v\(version)/" }
    var feed: String { prefix + "appcast.xml" }

    /// The API only tells us which tag to check. Sparkle authenticates the feed and the ZIP.
    func matches(version display: String, build: String, installedBuild: String, url: URL?, length: UInt64) -> Bool {
        guard let next = UInt(build), let installed = UInt(installedBuild), next > installed, String(next) == build
        else { return false }
        return display == version.description && url?.absoluteString == prefix + Self.zip && length == size
    }
}

enum UpdateAvailability: Equatable {
    case current
    case ahead(UpdateVersion)
    case incomplete(UpdateVersion)
    case available(UpdateRelease)
}

enum ReleaseLookup {
    private struct Payload: Decodable {
        struct Asset: Decodable {
            let name, state: String
            let size: UInt64
        }
        private enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case draft, prerelease, assets
        }
        let tagName: String
        let draft, prerelease: Bool
        let assets: [Asset]
    }

    static var request: URLRequest {
        let endpoint = URL(string: "https://api.github.com/repos/unsafecoffee/XTermPro/releases/latest")!
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("XTerm-Pro", forHTTPHeaderField: "User-Agent")
        return request
    }

    static func decode(_ data: Data, current: String = UpdateVersion.current) throws -> UpdateAvailability {
        guard let payload = try? JSONDecoder().decode(Payload.self, from: data),
            !payload.draft, !payload.prerelease, payload.tagName.first == "v",
            let remote = UpdateVersion(String(payload.tagName.dropFirst())), let local = UpdateVersion(current)
        else { throw Failure(L("无法识别正式版信息，请稍后重试。", "Invalid release information. Try again later.")) }
        if remote < local { return .ahead(remote) }
        if remote == local { return .current }
        let files = payload.assets.filter { $0.state == "uploaded" && $0.size > 0 }
        guard files.contains(where: { $0.name == "appcast.xml" }),
            let zip = files.first(where: { $0.name == UpdateRelease.zip && $0.size <= 1_073_741_824 })
        else { return .incomplete(remote) }
        return .available(UpdateRelease(version: remote, size: zip.size))
    }

    static func latest() async throws -> UpdateAvailability {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 25
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let request = Self.request
        let (stream, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.url == request.url else {
            throw URLError(.badServerResponse)
        }
        if http.statusCode == 403 || http.statusCode == 429 {
            throw Failure(L("GitHub 暂时限制了检查次数，请稍后重试。", "GitHub rate limit reached. Try again later."))
        }
        let limit = 1_048_576
        guard http.statusCode == 200, http.expectedContentLength <= limit else { throw URLError(.badServerResponse) }
        var data = Data()
        for try await byte in stream {
            guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return try decode(data)
    }
}
