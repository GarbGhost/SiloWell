import Foundation

/// Syntax-only validation of an untrusted user hint. Never proves official
/// ownership, DNS resolution, availability or safety; performs no network IO.
enum AppsUserProvidedSourceURL {
    static let maximumBytes = 2_048

    static func validated(_ value: String?) -> String? {
        guard let value, !value.isEmpty, value.utf8.count <= maximumBytes,
              !value.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0)
                  || CharacterSet.controlCharacters.contains($0) }),
              !value.contains("\\"), !value.contains("%"),
              let c = URLComponents(string: value), c.scheme == "https",
              c.user == nil, c.password == nil, c.query == nil, c.fragment == nil,
              c.port == nil || c.port == 443,
              let host = c.host, host.utf8.count <= 253,
              host.range(of: #"\A[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?(?:\.[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?)+\z"#, options: .regularExpression) != nil,
              let suffix = host.split(separator: ".").last,
              suffix.count >= 2, suffix.allSatisfy({ $0.isASCII && $0.isLetter }),
              !["localhost", "local", "internal", "lan", "home", "test", "invalid", "example", "onion", "arpa"].contains(suffix.lowercased()),
              !c.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
              c.url != nil else { return nil }
        return value
    }
}
