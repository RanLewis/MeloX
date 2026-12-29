import Foundation

struct AppUpdateResult: Equatable, Sendable {
    let currentVersion: String
    let latestVersion: String
    let releaseName: String
    let releaseURL: URL
    let publishedAt: Date?

    var hasUpdate: Bool {
        AppVersion.compare(latestVersion, to: currentVersion)
            == .orderedDescending
    }
}

enum AppUpdateService {
    nonisolated static let repositoryURL = URL(string: "https://github.com/youshen2/MeloX")!
    private nonisolated static let releasesURL = URL(
        string: "https://api.github.com/repos/youshen2/MeloX/releases?per_page=100"
    )!

    /// 自建更新源（lewis-dash Releases 模块）。客户端用构建时注入 Info.plist 的
    /// `MeloxReleaseKey` 调 `/api/releases/check`；key 缺失或自建源不可用时
    /// 静默回退原有 GitHub Release 检查，不把网络抖动变成更新功能不可用。
    private nonisolated static let selfHostedCheckURL = URL(
        string: "https://dash.ranlewis.us.ci/api/releases/check"
    )!
    private nonisolated static let selfHostedApp = "melox"
    private nonisolated static let selfHostedPlatform = "ios"
    private nonisolated static let selfHostedKeyHeader = "X-Release-Key"
    private nonisolated static let fallbackReleasesURL = URL(
        string: "https://github.com/youshen2/MeloX/releases"
    )!

    nonisolated static func checkLatestRelease(currentVersion: String) async throws -> AppUpdateResult {
        if let key = selfHostedReleaseKey,
           let result = try? await checkSelfHostedRelease(currentVersion: currentVersion, key: key) {
            return result
        }
        return try await checkGitHubRelease(currentVersion: currentVersion)
    }

    private nonisolated static var selfHostedReleaseKey: String? {
        let raw = (Bundle.main.object(forInfoDictionaryKey: "MeloxReleaseKey") as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? nil : raw
    }

    private nonisolated static func checkSelfHostedRelease(
        currentVersion: String,
        key: String
    ) async throws -> AppUpdateResult {
        var request = URLRequest(
            url: selfHostedCheckURL,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: 20
        )
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(key, forHTTPHeaderField: selfHostedKeyHeader)
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "app": selfHostedApp,
            "platform": selfHostedPlatform,
            "version": currentVersion,
        ])

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse,
              (200...299).contains(httpResponse.statusCode) else {
            throw URLError(.badServerResponse)
        }

        let envelope = try JSONDecoder().decode(SelfHostedCheckEnvelope.self, from: data)
        guard envelope.code == 200, let payload = envelope.data else {
            throw AppUpdateError.invalidRelease
        }
        let latestVersion = payload.latestVersion
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !latestVersion.isEmpty else {
            throw AppUpdateError.invalidRelease
        }
        let downloadURL = payload.downloadUrl.isEmpty ? nil : URL(string: payload.downloadUrl)
        return AppUpdateResult(
            currentVersion: currentVersion,
            latestVersion: latestVersion,
            releaseName: "MeloX \(latestVersion)",
            releaseURL: downloadURL ?? fallbackReleasesURL,
            publishedAt: payload.releasedAt > 0
                ? Date(timeIntervalSince1970: TimeInterval(payload.releasedAt) / 1_000)
                : nil
        )
    }

    private nonisolated static func checkGitHubRelease(currentVersion: String) async throws -> AppUpdateResult {
        var request = URLRequest(
            url: releasesURL,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: 20
        )
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("MeloX", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        guard httpResponse.statusCode != 404 else {
            throw AppUpdateError.noRelease
        }
        guard (200...299).contains(httpResponse.statusCode) else {
            throw URLError(.badServerResponse)
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let releases = try decoder.decode([GitHubRelease].self, from: data)
        guard let release = releases.first(where: { release in
            !release.isDraft
                && !release.isPrerelease
                && !release.tagName.lowercased().hasSuffix("_mac")
        }) else {
            throw AppUpdateError.noRelease
        }
        let latestVersion = release.tagName.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !latestVersion.isEmpty,
              let releaseURL = URL(string: release.htmlURL) else {
            throw AppUpdateError.invalidRelease
        }
        let releaseName = (release.name?.isEmpty == false ? release.name : nil) ?? latestVersion

        return AppUpdateResult(
            currentVersion: currentVersion,
            latestVersion: latestVersion,
            releaseName: releaseName,
            releaseURL: releaseURL,
            publishedAt: release.publishedAt
        )
    }
}

enum AppUpdateError: LocalizedError {
    case noRelease
    case invalidRelease

    var errorDescription: String? {
        switch self {
        case .noRelease:
            L10n.string("ui.error.update.no_release")
        case .invalidRelease:
            L10n.string("ui.error.update.invalid_release")
        }
    }
}

private nonisolated struct GitHubRelease: Decodable {
    let tagName: String
    let name: String?
    let htmlURL: String
    let publishedAt: Date?
    let isDraft: Bool
    let isPrerelease: Bool

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case htmlURL = "html_url"
        case publishedAt = "published_at"
        case isDraft = "draft"
        case isPrerelease = "prerelease"
    }
}

private nonisolated struct SelfHostedCheckEnvelope: Decodable {
    let code: Int
    let data: SelfHostedCheckPayload?
}

private nonisolated struct SelfHostedCheckPayload: Decodable {
    let latestVersion: String
    let updateAvailable: Bool
    let forceUpdate: Bool
    let fileName: String
    let size: Int
    let sha256: String
    let releasedAt: Int
    let downloadUrl: String
    let downloadExpiresAt: Int
}
