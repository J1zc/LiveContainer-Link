//
//  LCGitHubSource.swift
//  LiveContainerSwiftUI
//
//  GitHub repository sources: a repo link added like an AltStore
//  source URL is turned into a one-app AltStoreSource built from the
//  repo's latest release, so the existing source list, detail page
//  and install flow work unchanged. The app's real bundle identifier
//  is unknown until the IPA is installed, so GitHub apps carry
//  `githubRepository` ("owner/repo") instead and install-state
//  matching falls back to the installed app's name (see
//  SharedModel.githubSourceInstallState).
//

import Foundation
import SwiftUI

/// A GitHub repository identified by owner and name, parsed from the
/// forms users paste: `https://github.com/owner/repo` (also http,
/// www., a trailing slash, a `.git` suffix, or no scheme at all) and
/// the SSH form `git@github.com:owner/repo.git`. Anything with extra
/// path segments (a file or release link inside the repo) is not a
/// repository link and returns nil, so AltStore source JSON hosted
/// under a repo path keeps loading as a normal source.
struct GitHubRepositoryRef: Hashable {
    let owner: String
    let repo: String

    var fullName: String { "\(owner)/\(repo)" }

    /// Canonical stored form. GitHub names are case-insensitive, so
    /// the stored URL is lowercased to make duplicate detection work
    /// across casings; display names come from the API response.
    var canonicalURL: URL {
        URL(string: "https://github.com/\(owner.lowercased())/\(repo.lowercased())")!
    }

    var webURL: URL { canonicalURL }

    private static let reservedOwners: Set<String> = [
        "features", "topics", "marketplace", "sponsors", "settings",
        "login", "join", "explore", "notifications", "search",
        "orgs", "users", "apps", "collections", "events",
    ]

    init?(owner: String, repo: String) {
        var repo = repo
        if repo.lowercased().hasSuffix(".git") {
            repo = String(repo.dropLast(4))
        }
        guard Self.isValidName(owner), Self.isValidName(repo),
              !Self.reservedOwners.contains(owner.lowercased()),
              !repo.lowercased().hasSuffix(".json"),
              !repo.lowercased().hasSuffix(".ipa"),
              !repo.lowercased().hasSuffix(".tipa") else {
            return nil
        }
        self.owner = owner
        self.repo = repo
    }

    /// Parses a stored source URL. Only the exact
    /// `github.com/owner/repo` shape counts; this is how refresh
    /// tells repository sources apart from AltStore sources.
    init?(url: URL) {
        guard let host = url.host?.lowercased(),
              host == "github.com" || host == "www.github.com" else {
            return nil
        }
        let components = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
        guard components.count == 2 else { return nil }
        self.init(owner: components[0], repo: components[1])
    }

    /// Parses free-form user input from the add-source field.
    static func parse(_ rawValue: String) -> GitHubRepositoryRef? {
        var text = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        if text.lowercased().hasPrefix("git@github.com:") {
            text = String(text.dropFirst("git@github.com:".count))
            let components = text.split(separator: "/", omittingEmptySubsequences: true)
            guard components.count == 2 else { return nil }
            return GitHubRepositoryRef(owner: String(components[0]), repo: String(components[1]))
        }

        // Strip query/fragment; they never identify a repository.
        if let cut = text.firstIndex(where: { $0 == "?" || $0 == "#" }) {
            text = String(text[..<cut])
        }
        for scheme in ["https://", "http://"] where text.lowercased().hasPrefix(scheme) {
            text = String(text.dropFirst(scheme.count))
            break
        }
        if text.lowercased().hasPrefix("www.") {
            text = String(text.dropFirst(4))
        }
        guard text.lowercased().hasPrefix("github.com/") else { return nil }
        text = String(text.dropFirst("github.com/".count))
        let components = text.split(separator: "/", omittingEmptySubsequences: true)
        guard components.count == 2 else { return nil }
        return GitHubRepositoryRef(owner: String(components[0]), repo: String(components[1]))
    }

    private static func isValidName(_ name: String) -> Bool {
        guard !name.isEmpty, name != ".", name != ".." else { return false }
        return name.unicodeScalars.allSatisfy { scalar in
            CharacterSet.alphanumerics.contains(scalar)
                || scalar == "-" || scalar == "_" || scalar == "."
        }
    }
}

/// Optional GitHub personal access token, used only to raise the API
/// rate limit. Stored in the app-group defaults like the other
/// settings; the value is never logged or shown back (the settings
/// UI only reports whether one is set).
enum LCGitHubTokenStore {
    static let defaultsKey = "LCGitHubToken"

    static var token: String? {
        guard let stored = LCUtils.appGroupUserDefault.string(forKey: defaultsKey) else {
            return nil
        }
        let trimmed = stored.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static var isSet: Bool { token != nil }

    static func setToken(_ token: String) {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            clear()
        } else {
            LCUtils.appGroupUserDefault.set(trimmed, forKey: defaultsKey)
        }
    }

    static func clear() {
        LCUtils.appGroupUserDefault.removeObject(forKey: defaultsKey)
    }
}

enum GitHubSourceError: LocalizedError {
    case repositoryNotFound(String)
    case noRelease(String)
    case noIPAAsset(String)
    case rateLimited(resetDate: Date?)
    case invalidToken
    case httpError(Int)

    var errorDescription: String? {
        switch self {
        case .repositoryNotFound(let fullName):
            return "lc.sources.github.error.repoNotFound %@".localizeWithFormat(fullName)
        case .noRelease(let fullName):
            return "lc.sources.github.error.noRelease %@".localizeWithFormat(fullName)
        case .noIPAAsset(let fullName):
            return "lc.sources.github.error.noIPA %@".localizeWithFormat(fullName)
        case .rateLimited(let resetDate):
            if let resetDate {
                let time = DateFormatter.localizedString(
                    from: resetDate, dateStyle: .none, timeStyle: .short)
                return "lc.sources.github.error.rateLimitedReset %@".localizeWithFormat(time)
            }
            return "lc.sources.github.error.rateLimited".loc
        case .invalidToken:
            return "lc.sources.github.error.invalidToken".loc
        case .httpError(let code):
            return "lc.sources.github.error.http %@".localizeWithFormat("\(code)")
        }
    }
}

enum GitHubSourceLoader {
    private struct RepositoryResponse: Decodable {
        struct Owner: Decodable {
            let login: String?
            let avatarURL: String?

            enum CodingKeys: String, CodingKey {
                case login
                case avatarURL = "avatar_url"
            }
        }

        let name: String?
        let fullName: String?
        let description: String?
        let defaultBranch: String?
        let owner: Owner?

        enum CodingKeys: String, CodingKey {
            case name
            case fullName = "full_name"
            case description
            case defaultBranch = "default_branch"
            case owner
        }
    }

    private struct ReleaseResponse: Decodable {
        struct Asset: Decodable {
            let name: String?
            let size: Int64?
            let downloadURL: String?

            enum CodingKeys: String, CodingKey {
                case name
                case size
                case downloadURL = "browser_download_url"
            }
        }

        let tagName: String?
        let body: String?
        let publishedAt: String?
        let assets: [Asset]?

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case body
            case publishedAt = "published_at"
            case assets
        }
    }

    /// Loads a repository source. The returned data is the cache
    /// payload: the synthesized source serialized in AltStore source
    /// format (plus the GitHub fields), so the existing cache and
    /// decode path restore it without another API round trip.
    static func load(ref: GitHubRepositoryRef) async throws -> (AltStoreSource, Data) {
        let repository: RepositoryResponse
        do {
            repository = try await apiRequest(path: "repos/\(ref.owner)/\(ref.repo)")
        } catch GitHubSourceError.httpError(404) {
            throw GitHubSourceError.repositoryNotFound(ref.fullName)
        }

        let release: ReleaseResponse
        do {
            release = try await apiRequest(path: "repos/\(ref.owner)/\(ref.repo)/releases/latest")
        } catch GitHubSourceError.httpError(404) {
            throw GitHubSourceError.noRelease(ref.fullName)
        }

        let source = try buildSource(ref: ref, repository: repository, release: release)
        let cacheData = try cacheData(for: source)
        return (source, cacheData)
    }

    /// Raw README markdown, or nil when the repository has none.
    static func fetchREADME(ref: GitHubRepositoryRef) async throws -> String? {
        let url = URL(string: "https://api.github.com/repos/\(ref.owner)/\(ref.repo)/readme")!
        var request = makeRequest(url: url)
        request.setValue("application/vnd.github.raw+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            return String(data: data, encoding: .utf8)
        }
        if httpResponse.statusCode == 404 {
            return nil
        }
        try validate(httpResponse)
        return String(data: data, encoding: .utf8)
    }

    // MARK: - Source synthesis

    private static func buildSource(
        ref: GitHubRepositoryRef,
        repository: RepositoryResponse,
        release: ReleaseResponse
    ) throws -> AltStoreSource {
        let ipaAssets = (release.assets ?? []).filter { asset in
            guard let name = asset.name?.lowercased() else { return false }
            return name.hasSuffix(".ipa") || name.hasSuffix(".tipa")
        }
        guard !ipaAssets.isEmpty else {
            throw GitHubSourceError.noIPAAsset(ref.fullName)
        }
        // LiveContainer signs what it installs, so an explicitly
        // unsigned build is the intended one when a release ships
        // several; otherwise keep the release's own order. The first
        // asset is what the row install button downloads, the rest
        // stay reachable from the detail page's version history.
        let sortedAssets = ipaAssets.enumerated().sorted { lhs, rhs in
            let lhsUnsigned = lhs.element.name?.lowercased().contains("unsigned") ?? false
            let rhsUnsigned = rhs.element.name?.lowercased().contains("unsigned") ?? false
            if lhsUnsigned != rhsUnsigned { return lhsUnsigned }
            return lhs.offset < rhs.offset
        }.map { $0.element }

        let tag = release.tagName ?? ""
        let releaseDate = release.publishedAt.flatMap { ISO8601DateFormatter().date(from: $0) }
        let versions: [AltStoreSourceAppVersion] = sortedAssets.compactMap { asset in
            guard let downloadURLString = asset.downloadURL,
                  let downloadURL = URL(string: downloadURLString) else {
                return nil
            }
            return AltStoreSourceAppVersion(
                version: tag,
                buildVersion: nil,
                releaseDate: releaseDate,
                localizedDescription: asset.name,
                downloadURL: downloadURL,
                size: asset.size
            )
        }
        guard let firstVersion = versions.first else {
            throw GitHubSourceError.noIPAAsset(ref.fullName)
        }
        // The latest version carries the release notes for the
        // detail page's "What's New"; per-asset entries carry the
        // asset file name so several IPAs stay distinguishable.
        let latestVersion = AltStoreSourceAppVersion(
            version: tag,
            buildVersion: nil,
            releaseDate: releaseDate,
            localizedDescription: release.body,
            downloadURL: firstVersion.downloadURL,
            size: firstVersion.size
        )

        let repoName = repository.name ?? ref.repo
        let ownerLogin = repository.owner?.login ?? ref.owner
        let avatarURL = repository.owner?.avatarURL.flatMap { URL(string: $0) }
        let description = repository.description?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let app = AltStoreSourceApp(
            name: repoName,
            // Placeholder only: the real bundle identifier is unknown
            // until the IPA is installed. Display and install-state
            // code key off githubRepository instead of this value.
            bundleIdentifier: "github.\(ref.owner.lowercased()).\(ref.repo.lowercased())",
            developerName: ownerLogin,
            subtitle: (description?.isEmpty == false) ? description : nil,
            description: (description?.isEmpty == false) ? description : nil,
            iconURL: avatarURL,
            tintColor: nil,
            website: ref.webURL,
            size: firstVersion.size,
            screenshots: [],
            versions: versions,
            latestVersion: latestVersion,
            isBeta: false,
            githubRepository: "\(ownerLogin)/\(repoName)",
            githubDefaultBranch: repository.defaultBranch
        )
        return AltStoreSource(
            name: "\(ownerLogin)/\(repoName)",
            identifier: "github.\(ref.owner.lowercased()).\(ref.repo.lowercased())",
            subtitle: (description?.isEmpty == false)
                ? description
                : "lc.sources.github.sourceSubtitle".loc,
            description: (description?.isEmpty == false) ? description : nil,
            iconURL: avatarURL,
            headerURL: URL(string: "https://opengraph.githubassets.com/1/\(ref.owner)/\(ref.repo)"),
            tintColor: nil,
            website: ref.webURL,
            apps: [app]
        )
    }

    /// Serializes the synthesized source in AltStore source format
    /// for the on-disk cache. The app-level legacy version fields
    /// mirror the latest version (with the release notes); the
    /// decoder prefers them for GitHub apps so "What's New" survives
    /// a cache restore.
    private static func cacheData(for source: AltStoreSource) throws -> Data {
        guard let app = source.apps.first else {
            throw GitHubSourceError.httpError(0)
        }
        var appObject: [String: Any] = [
            "name": app.name,
            "bundleIdentifier": app.bundleIdentifier,
            "versions": app.versions.map { version in
                var object: [String: Any] = [
                    "version": version.version,
                    "downloadURL": version.downloadURL.absoluteString,
                ]
                if let date = version.releaseDate {
                    object["date"] = ISO8601DateFormatter().string(from: date)
                }
                if let notes = version.localizedDescription {
                    object["localizedDescription"] = notes
                }
                if let size = version.size {
                    object["size"] = size
                }
                return object
            },
        ]
        if let developerName = app.developerName { appObject["developerName"] = developerName }
        if let subtitle = app.subtitle { appObject["subtitle"] = subtitle }
        if let description = app.description { appObject["localizedDescription"] = description }
        if let iconURL = app.iconURL { appObject["iconURL"] = iconURL.absoluteString }
        if let website = app.website { appObject["website"] = website.absoluteString }
        if let size = app.size { appObject["size"] = size }
        if let githubRepository = app.githubRepository {
            appObject["githubRepository"] = githubRepository
        }
        if let branch = app.githubDefaultBranch {
            appObject["githubDefaultBranch"] = branch
        }
        if let latest = app.latestVersion {
            appObject["version"] = latest.version
            appObject["downloadURL"] = latest.downloadURL.absoluteString
            if let date = latest.releaseDate {
                appObject["versionDate"] = ISO8601DateFormatter().string(from: date)
            }
            if let notes = latest.localizedDescription {
                appObject["versionDescription"] = notes
            }
        }
        var sourceObject: [String: Any] = [
            "name": source.name,
            "apps": [appObject],
        ]
        if let identifier = source.identifier { sourceObject["identifier"] = identifier }
        if let subtitle = source.subtitle { sourceObject["subtitle"] = subtitle }
        if let description = source.description { sourceObject["description"] = description }
        if let iconURL = source.iconURL { sourceObject["iconURL"] = iconURL.absoluteString }
        if let headerURL = source.headerURL { sourceObject["headerURL"] = headerURL.absoluteString }
        if let website = source.website { sourceObject["website"] = website.absoluteString }
        return try JSONSerialization.data(withJSONObject: sourceObject, options: [.sortedKeys])
    }

    // MARK: - API plumbing

    private static func apiRequest<T: Decodable>(path: String) async throws -> T {
        let url = URL(string: "https://api.github.com/\(path)")!
        let (data, response) = try await URLSession.shared.data(for: makeRequest(url: url))
        if let httpResponse = response as? HTTPURLResponse {
            try validate(httpResponse)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    private static func makeRequest(url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("LiveContainer", forHTTPHeaderField: "User-Agent")
        if let token = LCGitHubTokenStore.token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private static func headerValue(_ field: String, in response: HTTPURLResponse) -> String? {
        for (key, value) in response.allHeaderFields {
            if let key = key as? String,
               key.caseInsensitiveCompare(field) == .orderedSame {
                return value as? String
            }
        }
        return nil
    }

    private static func validate(_ response: HTTPURLResponse) throws {
        switch response.statusCode {
        case 200...299:
            return
        case 401:
            throw GitHubSourceError.invalidToken
        case 403, 429:
            // 403 is also GitHub's generic refusal; only call it a
            // rate limit when the quota headers say so.
            let remaining = headerValue("X-RateLimit-Remaining", in: response)
            if response.statusCode == 429 || remaining == "0" {
                var resetDate: Date?
                if let reset = headerValue("X-RateLimit-Reset", in: response),
                   let seconds = TimeInterval(reset) {
                    resetDate = Date(timeIntervalSince1970: seconds)
                }
                throw GitHubSourceError.rateLimited(resetDate: resetDate)
            }
            throw GitHubSourceError.httpError(response.statusCode)
        default:
            throw GitHubSourceError.httpError(response.statusCode)
        }
    }
}

// MARK: - README

/// README section for a GitHub app's detail page. Fetches the raw
/// markdown once when the page appears; relative images and links
/// resolve against the repository's default branch.
struct LCGitHubREADMEView: View {
    let repository: String
    let defaultBranch: String?

    private enum LoadState {
        case loading
        case loaded(String)
        case missing
        case failed(String)
    }

    @State private var state: LoadState = .loading

    private var ref: GitHubRepositoryRef? {
        let components = repository.split(separator: "/", omittingEmptySubsequences: true)
        guard components.count == 2 else { return nil }
        return GitHubRepositoryRef(owner: String(components[0]), repo: String(components[1]))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("lc.sources.detail.readme".loc)
                .font(.headline)
            switch state {
            case .loading:
                HStack(spacing: 8) {
                    ProgressView()
                    Text("lc.common.loading".loc)
                        .foregroundStyle(.secondary)
                }
                .font(.subheadline)
            case .loaded(let markdown):
                LCMarkdownView(
                    markdown: markdown,
                    imageBaseURL: baseURL(host: "raw.githubusercontent.com"),
                    linkBaseURL: baseURL(host: "github.com", pathPrefix: "blob")
                )
            case .missing:
                Text("lc.sources.detail.readme.none".loc)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            case .failed(let message):
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task {
            await load()
        }
    }

    private func baseURL(host: String, pathPrefix: String? = nil) -> URL? {
        guard let ref else { return nil }
        let branch = defaultBranch ?? "HEAD"
        var path = "/\(ref.owner)/\(ref.repo)/"
        if let pathPrefix {
            path += "\(pathPrefix)/"
        }
        path += "\(branch)/"
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.path = path
        return components.url
    }

    private func load() async {
        guard case .loading = state, let ref else { return }
        do {
            if let markdown = try await GitHubSourceLoader.fetchREADME(ref: ref),
               !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                state = .loaded(markdown)
            } else {
                state = .missing
            }
        } catch {
            state = .failed(error.localizedDescription)
        }
    }
}

// MARK: - Markdown rendering

/// Deliberately small block-level markdown renderer for READMEs:
/// headings, paragraphs, lists, blockquotes, fenced code, tables
/// (as monospaced text), rules and images. Inline emphasis, code
/// and links go through AttributedString's markdown parser; HTML
/// tags are stripped (keeping <img> sources as images). Anything it
/// cannot make sense of degrades to plain text instead of failing.
/// Block and character caps keep a huge README from stalling the
/// detail page.
struct LCMarkdownView: View {
    let markdown: String
    let imageBaseURL: URL?
    let linkBaseURL: URL?

    private enum Block {
        case heading(level: Int, text: String)
        case paragraph(String)
        case listItem(indent: Int, marker: String, text: String)
        case quote(String)
        case code(String)
        case table([String])
        case image(URL)
        case rule

    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(blocks.indices, id: \.self) { index in
                blockView(blocks[index])
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func blockView(_ block: Block) -> some View {
        switch block {
        case .heading(let level, let text):
            inlineText(text)
                .font(headingFont(level: level))
                .padding(.top, level <= 2 ? 8 : 4)
        case .paragraph(let text):
            inlineText(text)
                .font(.subheadline)
        case .listItem(let indent, let marker, let text):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(marker)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                inlineText(text)
                    .font(.subheadline)
            }
            .padding(.leading, CGFloat(indent) * 16)
        case .quote(let text):
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.secondary.opacity(0.4))
                    .frame(width: 3)
                inlineText(text)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        case .code(let text):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(text)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(10)
            }
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color(uiColor: .secondarySystemBackground))
            )
        case .table(let rows):
            ScrollView(.horizontal, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(rows.indices, id: \.self) { index in
                        Text(rows[index])
                            .font(.system(.caption, design: .monospaced))
                            .fontWeight(index == 0 ? .bold : .regular)
                    }
                }
                .padding(10)
            }
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color(uiColor: .secondarySystemBackground))
            )
        case .image(let url):
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: 240, alignment: .leading)
                case .empty:
                    ProgressView()
                        .frame(height: 40)
                default:
                    EmptyView()
                }
            }
        case .rule:
            Divider()
        }
    }

    private func headingFont(level: Int) -> Font {
        switch level {
        case 1: return .title2.bold()
        case 2: return .title3.bold()
        case 3: return .headline
        default: return .subheadline.bold()
        }
    }

    // MARK: Parsing

    private var blocks: [Block] {
        let capped = String(markdown.prefix(120_000))
        let lines = capped
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
        var result: [Block] = []
        var paragraphLines: [String] = []
        var codeLines: [String]? = nil
        var quoteLines: [String] = []
        var tableRows: [String] = []

        func flushParagraph() {
            guard !paragraphLines.isEmpty else { return }
            let text = paragraphLines.joined(separator: " ")
            paragraphLines = []
            appendParagraph(text, to: &result)
        }
        func flushQuote() {
            guard !quoteLines.isEmpty else { return }
            let text = quoteLines.joined(separator: " ")
            quoteLines = []
            if !text.trimmingCharacters(in: .whitespaces).isEmpty {
                result.append(.quote(text))
            }
        }
        func flushTable() {
            guard !tableRows.isEmpty else { return }
            result.append(.table(tableRows))
            tableRows = []
        }
        func flushAll() {
            flushParagraph()
            flushQuote()
            flushTable()
        }

        var index = 0
        while index < lines.count, result.count < 400 {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if let fence = fenceMarker(trimmed) {
                if codeLines != nil {
                    result.append(.code(codeLines!.joined(separator: "\n")))
                    codeLines = nil
                } else {
                    flushAll()
                    codeLines = []
                    _ = fence
                }
                index += 1
                continue
            }
            if codeLines != nil {
                codeLines!.append(line)
                index += 1
                continue
            }
            if trimmed.isEmpty {
                flushAll()
                index += 1
                continue
            }
            if let heading = parseHeading(trimmed) {
                flushAll()
                appendParagraph(heading.text, to: &result, headingLevel: heading.level)
                index += 1
                continue
            }
            if isRule(trimmed) {
                flushAll()
                result.append(.rule)
                index += 1
                continue
            }
            if trimmed.hasPrefix(">") {
                flushParagraph()
                flushTable()
                quoteLines.append(String(trimmed.dropFirst())
                    .trimmingCharacters(in: .whitespaces))
                index += 1
                continue
            }
            if let item = parseListItem(line) {
                flushAll()
                result.append(.listItem(indent: item.indent, marker: item.marker, text: item.text))
                index += 1
                continue
            }
            if isTableRow(trimmed) {
                // A table starts when the next line is a separator
                // row; following pipe rows belong to it.
                let nextIsSeparator = index + 1 < lines.count
                    && isTableSeparator(lines[index + 1].trimmingCharacters(in: .whitespaces))
                if nextIsSeparator || !tableRows.isEmpty {
                    flushParagraph()
                    flushQuote()
                    tableRows.append(tableRowText(trimmed))
                    index += nextIsSeparator ? 2 : 1
                    continue
                }
            }
            flushQuote()
            flushTable()
            paragraphLines.append(trimmed)
            index += 1
        }
        if let codeLines, !codeLines.isEmpty {
            result.append(.code(codeLines.joined(separator: "\n")))
        }
        flushAll()
        return result
    }

    /// Splits a paragraph (or heading) into text and image blocks:
    /// markdown images, badge images wrapped in links, and HTML
    /// <img> tags become image blocks, the rest stays text.
    private func appendParagraph(_ text: String, to result: inout [Block], headingLevel: Int? = nil) {
        var remaining = text
        var images: [URL] = []

        for pattern in [
            #"\[!\[[^\]]*\]\(([^)\s]+)[^)]*\)\]\([^)]*\)"#,   // badge [![alt](img)](link)
            #"!\[[^\]]*\]\(([^)\s]+)[^)]*\)"#,                 // ![alt](img)
            #"<img[^>]+src\s*=\s*["']([^"']+)["'][^>]*>"#,     // <img src="...">
        ] {
            remaining = extractMatches(pattern: pattern, from: remaining) { match in
                if let url = resolve(match, base: imageBaseURL) {
                    images.append(url)
                }
            }
        }

        let cleaned = stripHTML(remaining)
            .trimmingCharacters(in: .whitespaces)
        if !cleaned.isEmpty {
            if let headingLevel {
                result.append(.heading(level: headingLevel, text: cleaned))
            } else {
                result.append(.paragraph(cleaned))
            }
        }
        for url in images.prefix(10) {
            result.append(.image(url))
        }
    }

    private func fenceMarker(_ trimmed: String) -> String? {
        if trimmed.hasPrefix("```") { return "```" }
        if trimmed.hasPrefix("~~~") { return "~~~" }
        return nil
    }

    private func parseHeading(_ trimmed: String) -> (level: Int, text: String)? {
        var level = 0
        for character in trimmed {
            if character == "#" { level += 1 } else { break }
        }
        guard (1...6).contains(level) else { return nil }
        let rest = trimmed.dropFirst(level)
        guard rest.hasPrefix(" ") || rest.hasPrefix("\t") else { return nil }
        var text = rest.trimmingCharacters(in: .whitespaces)
        while text.hasSuffix("#") { text = String(text.dropLast()) }
        text = text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        return (level, text)
    }

    private func isRule(_ trimmed: String) -> Bool {
        let compact = trimmed.replacingOccurrences(of: " ", with: "")
        guard compact.count >= 3 else { return false }
        return compact.allSatisfy { $0 == "-" }
            || compact.allSatisfy { $0 == "*" }
            || compact.allSatisfy { $0 == "_" }
    }

    private func parseListItem(_ line: String) -> (indent: Int, marker: String, text: String)? {
        let leadingSpaces = line.prefix(while: { $0 == " " }).count
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        var marker: String?
        var rest: Substring?
        if let first = trimmed.first, "-*+".contains(first),
           trimmed.dropFirst().hasPrefix(" ") {
            marker = "•"
            rest = trimmed.dropFirst(2)
        } else {
            // Ordered: "1. text" / "1) text"
            let digits = trimmed.prefix(while: { $0.isNumber })
            if !digits.isEmpty, digits.count <= 3 {
                let afterDigits = trimmed.dropFirst(digits.count)
                if (afterDigits.hasPrefix(". ") || afterDigits.hasPrefix(") ")) {
                    marker = "\(digits)."
                    rest = afterDigits.dropFirst(2)
                }
            }
        }
        guard let marker, var text = rest.map(String.init) else { return nil }
        if text.hasPrefix("[ ] ") {
            text = "☐ " + String(text.dropFirst(4))
        } else if text.lowercased().hasPrefix("[x] ") {
            text = "☑ " + String(text.dropFirst(4))
        }
        text = text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        return (min(leadingSpaces / 2, 3), marker, text)
    }

    private func isTableRow(_ trimmed: String) -> Bool {
        trimmed.contains("|")
    }

    private func isTableSeparator(_ trimmed: String) -> Bool {
        guard trimmed.contains("-"), trimmed.contains("|") else { return false }
        return trimmed.allSatisfy { "|:- ".contains($0) }
    }

    private func tableRowText(_ trimmed: String) -> String {
        var text = trimmed
        if text.hasPrefix("|") { text = String(text.dropFirst()) }
        if text.hasSuffix("|") { text = String(text.dropLast()) }
        return text
            .components(separatedBy: "|")
            .map { stripHTML($0).trimmingCharacters(in: .whitespaces) }
            .joined(separator: "  |  ")
    }

    // MARK: Inline rendering

    private func inlineText(_ text: String) -> Text {
        let rewritten = rewriteRelativeLinks(stripHTML(text))
        if let attributed = try? AttributedString(
            markdown: rewritten,
            options: AttributedString.MarkdownParsingOptions(
                interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            return Text(attributed)
        }
        return Text(rewritten)
    }

    /// Points relative markdown links at the repository so they open
    /// in the browser instead of resolving against nothing.
    private func rewriteRelativeLinks(_ text: String) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: #"\[([^\]]*)\]\(([^)\s]+)([^)]*)\)"#) else {
            return text
        }
        var result = ""
        var lastEnd = text.startIndex
        let fullRange = NSRange(text.startIndex..., in: text)
        for match in regex.matches(in: text, range: fullRange) {
            guard let matchRange = Range(match.range, in: text),
                  let labelRange = Range(match.range(at: 1), in: text),
                  let urlRange = Range(match.range(at: 2), in: text) else {
                continue
            }
            result += text[lastEnd..<matchRange.lowerBound]
            let label = text[labelRange]
            let rawURL = String(text[urlRange])
            if let resolved = resolve(rawURL, base: linkBaseURL) {
                result += "[\(label)](\(resolved.absoluteString))"
            } else {
                result += label
            }
            lastEnd = matchRange.upperBound
        }
        result += text[lastEnd...]
        return result
    }

    /// Resolves a README-relative reference against a base URL.
    /// Absolute http(s) URLs pass through; anchors and other schemes
    /// are left to fail soft (nil drops the link, keeps the label).
    private func resolve(_ rawValue: String, base: URL?) -> URL? {
        var value = rawValue.trimmingCharacters(in: .whitespaces)
        if value.hasPrefix("<"), value.hasSuffix(">") {
            value = String(value.dropFirst().dropLast())
        }
        guard !value.isEmpty else { return nil }
        let lowercased = value.lowercased()
        if lowercased.hasPrefix("http://") || lowercased.hasPrefix("https://") {
            return URL(string: value)
        }
        if value.hasPrefix("#") {
            // In-page anchor: nothing to open, keep the label text.
            return nil
        }
        guard !lowercased.hasPrefix("mailto:"), let base else { return nil }
        var path = value
        if path.hasPrefix("/") {
            path = String(path.dropFirst())
        }
        let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
        return URL(string: encoded, relativeTo: base)?.absoluteURL
    }

    private func stripHTML(_ text: String) -> String {
        var result = text
            .replacingOccurrences(of: "<br>", with: " ", options: .caseInsensitive)
            .replacingOccurrences(of: "<br/>", with: " ", options: .caseInsensitive)
            .replacingOccurrences(of: "<br />", with: " ", options: .caseInsensitive)
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&nbsp;", with: " ")
        if let regex = try? NSRegularExpression(pattern: "<[^>]+>") {
            result = regex.stringByReplacingMatches(
                in: result,
                range: NSRange(result.startIndex..., in: result),
                withTemplate: "")
        }
        return result
    }

    /// Removes every match of `pattern`, handing capture group 1 to
    /// `collect`. Returns the remaining text.
    private func extractMatches(
        pattern: String,
        from text: String,
        collect: (String) -> Void
    ) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: pattern, options: [.caseInsensitive]) else {
            return text
        }
        var result = ""
        var lastEnd = text.startIndex
        let fullRange = NSRange(text.startIndex..., in: text)
        for match in regex.matches(in: text, range: fullRange) {
            guard let matchRange = Range(match.range, in: text),
                  let captureRange = Range(match.range(at: 1), in: text) else {
                continue
            }
            result += text[lastEnd..<matchRange.lowerBound]
            collect(String(text[captureRange]))
            lastEnd = matchRange.upperBound
        }
        result += text[lastEnd...]
        return result
    }
}
