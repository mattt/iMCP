import Foundation

extension Bundle {
    var name: String? {
        infoDictionary?["CFBundleName"] as? String
    }

    var shortVersionString: String? {
        infoDictionary?["CFBundleShortVersionString"] as? String
    }

    /// The version that the MCP server reports, with the build number as semver build metadata, such as "1.9.0+42".
    /// Clients can cache a server's tool list by its version; the marketing version can stay the same across
    /// builds that add tools, so the build number tells them the list may have changed.
    var serverVersion: String {
        guard let short = shortVersionString else { return "unknown" }
        guard let build = infoDictionary?["CFBundleVersion"] as? String, !build.isEmpty else { return short }
        return "\(short)+\(build)"
    }

    var copyright: String? {
        infoDictionary?["NSHumanReadableCopyright"] as? String
    }
}
