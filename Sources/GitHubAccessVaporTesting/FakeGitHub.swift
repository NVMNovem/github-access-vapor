import Crypto
import Foundation
import GitHubAccessModels
import GitHubAccessVapor
import NIOConcurrencyHelpers
import Vapor

/// A GitHub that runs on `127.0.0.1`, for testing code that talks to GitHub's REST API.
///
/// It is a real HTTP server, not a stubbed client, so everything between your code and the wire is
/// exercised: headers, redirects, streaming, pagination. It serves the endpoints this package and the
/// Manager use (App, installations, installation tokens, repositories, releases, release assets,
/// manifest conversion) and answers the way GitHub does where that matters:
///
/// - the App endpoints need a JWT whose `iss` is ``appID``; the installation endpoints need a token
///   this fake issued, and a revoked one is `401`;
/// - an asset requested as `application/octet-stream` is a `302` to a *second* server (the "CDN"),
///   and ``storageRequests`` records whether an `Authorization` header reached it, which it must not;
/// - listings honour `per_page` and `page` and send a `Link: …; rel="next"` header.
///
/// ```swift
/// let github = try await FakeGitHub()
/// app.gitHubAccess.configuration.apiBaseURL = github.baseURL
/// // … exercise the code, then:
/// await github.shutdown()
/// ```
public final class FakeGitHub: @unchecked Sendable {

    /// What the fake saw.
    public struct RecordedRequest: Sendable, Equatable {
        public let method: String
        public let path: String
        public let query: String
        public let authorization: String?
        public let accept: String?
        public let userAgent: String?
    }

    /// Where to point `GitHubAccessConfiguration.apiBaseURL`.
    public private(set) var baseURL = URL(string: "http://127.0.0.1")!
    /// The App ID the fake expects in a JWT's `iss`.
    public let appID: String

    private let api: Application
    private let storage: Application
    private let lock = NIOLock()
    private var state = State()

    private struct State {
        var appSlug = "funico-server-manager"
        var installations: [Int64: GitHubInstallation] = [:]
        var repositories: [Int64: [GitHubRepositoryRef]] = [:]
        var releases: [String: [GitHubRelease]] = [:]
        var assets: [Int64: Data] = [:]
        var conversions: [String: GitHubAppManifestConversion] = [:]
        var tokens: [String: Int64] = [:]
        var revoked: Set<String> = []
        var issued = 0
        var pageSize = 100
        var truncateDownloads = false
        var requests: [RecordedRequest] = []
        var storageRequests: [RecordedRequest] = []
        var nextAssetID: Int64 = 9_000
        // Runner hosting, keyed by "orgs/<org>" or "repos/<owner>/<name>".
        var runners: [String: [GitHubSelfHostedRunner]] = [:]
        var nextRunnerID: Int64 = 50_000
        var jitConfigs: [Int64: String] = [:]
        var variables: [String: [String: String]] = [:]
        var runnerGroups: [String: [Int64: GitHubRunnerGroup]] = [:]
        var repositoryDetails: [String: GitHubRepositoryDetails] = [:]
        var forkPullRequestWorkflows: [String: Bool] = [:]
        var permissions: [String: [String: GitHubCollaboratorPermission]] = [:]
        var memberships: [String: [String: GitHubOrganizationMembership]] = [:]
        var jobs: [String: [GitHubWorkflowJob]] = [:]
        /// Runs with a state of their own, by repository and id; others follow their jobs.
        var runs: [String: [Int64: GitHubWorkflowRun]] = [:]
        var cancelledRuns: [String: [Int64]] = [:]
        var rerunRuns: [String: [Int64]] = [:]
    }

    // MARK: Lifecycle

    /// Starts the API and its storage host on free ports.
    public init(appID: String = "424242") async throws {
        self.appID = appID
        let api = try await Application.make(.testing)
        let storage = try await Application.make(.testing)
        api.logger.logLevel = .critical
        storage.logger.logLevel = .critical
        self.api = api
        self.storage = storage

        // Routes first: a Vapor application snapshots its router when the server starts.
        routeStorage()
        try await storage.server.start(address: .hostname("127.0.0.1", port: 0))
        let storageBase = "http://127.0.0.1:\(try Self.port(of: storage))"
        routeAPI(storageBase: storageBase)
        try await api.server.start(address: .hostname("127.0.0.1", port: 0))
        self.baseURL = URL(string: "http://127.0.0.1:\(try Self.port(of: api))")!
    }

    private static func port(of app: Application) throws -> Int {
        guard let port = app.http.server.shared.localAddress?.port else {
            throw Abort(.internalServerError, reason: "The fake GitHub did not bind a port.")
        }
        return port
    }

    /// Stops both servers.
    public func shutdown() async {
        await api.server.shutdown()
        await storage.server.shutdown()
        try? await api.asyncShutdown()
        try? await storage.asyncShutdown()
    }

    // MARK: Scripting

    /// The slug `GET /app` reports.
    public var appSlug: String {
        get { lock.withLock { state.appSlug } }
        set { lock.withLock { state.appSlug = newValue } }
    }

    /// Caps `per_page`, to force pagination with small fixtures.
    public var pageSize: Int {
        get { lock.withLock { state.pageSize } }
        set { lock.withLock { state.pageSize = max(1, newValue) } }
    }

    /// Makes the storage host send half of each asset and then close, like a dropped connection.
    public var truncatesDownloads: Bool {
        get { lock.withLock { state.truncateDownloads } }
        set { lock.withLock { state.truncateDownloads = newValue } }
    }

    public func addInstallation(_ installation: GitHubInstallation, repositories: [GitHubRepositoryRef] = []) {
        lock.withLock {
            state.installations[installation.id] = installation
            state.repositories[installation.id] = repositories
        }
    }

    public func removeInstallation(id: Int64) {
        lock.withLock {
            state.installations[id] = nil
            state.repositories[id] = nil
        }
    }

    /// Adds `release` to `repository` (`owner/name`), newest first.
    public func addRelease(_ release: GitHubRelease, in repository: String) {
        lock.withLock { state.releases[repository, default: []].insert(release, at: 0) }
    }

    /// Attaches an asset with `data` to the release tagged `tag`, with GitHub's `digest` if `publishDigest`.
    @discardableResult
    public func addAsset(
        _ data: Data, named name: String, toTag tag: String, in repository: String, publishDigest: Bool = true
    ) -> GitHubReleaseAsset {
        lock.withLock {
            state.nextAssetID += 1
            let id = state.nextAssetID
            let digest = publishDigest ? "sha256:" + SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() : nil
            let asset = GitHubReleaseAsset(
                id: id, name: name, contentType: "application/octet-stream", size: data.count, digest: digest
            )
            state.assets[id] = data
            if let index = state.releases[repository]?.firstIndex(where: { $0.tagName == tag }) {
                state.releases[repository]?[index].assets.append(asset)
            }
            return asset
        }
    }

    /// What `POST /app-manifests/<code>/conversions` returns for `code`, once.
    public func addManifestConversion(code: String, _ conversion: GitHubAppManifestConversion) {
        lock.withLock { state.conversions[code] = conversion }
    }

    // MARK: Scripting runners

    /// The runners registered in `scope`, in registration order.
    public func runners(in scope: GitHubRunnerScope) -> [GitHubSelfHostedRunner] {
        lock.withLock { state.runners[Self.key(scope)] ?? [] }
    }

    /// Registers a runner as if it had been configured by hand.
    public func addRunner(_ runner: GitHubSelfHostedRunner, in scope: GitHubRunnerScope) {
        lock.withLock { state.runners[Self.key(scope), default: []].append(runner) }
    }

    /// Marks a runner busy or idle, as GitHub does when it hands it a job.
    public func setRunner(id: Int64, busy: Bool, status: String = "online") {
        lock.withLock {
            for key in state.runners.keys {
                if let index = state.runners[key]?.firstIndex(where: { $0.id == id }) {
                    state.runners[key]?[index].busy = busy
                    state.runners[key]?[index].status = status
                }
            }
        }
    }

    /// Removes a runner the way GitHub removes a JIT runner after its job.
    public func finishRunner(id: Int64) {
        lock.withLock { for key in state.runners.keys { state.runners[key]?.removeAll { $0.id == id } } }
    }

    /// The JIT configuration issued for runner `id`, to check it reached the right place.
    public func jitConfig(forRunner id: Int64) -> String? {
        lock.withLock { state.jitConfigs[id] }
    }

    /// The Actions variables set in `scope`.
    public func variables(in scope: GitHubRunnerScope) -> [String: String] {
        lock.withLock { state.variables[Self.key(scope)] ?? [:] }
    }

    public func addRunnerGroup(_ group: GitHubRunnerGroup, organization: String) {
        lock.withLock { state.runnerGroups["orgs/\(organization)", default: [:]][group.id] = group }
    }

    /// What `GET /repos/<owner>/<name>` reports, and the fork pull request setting when given.
    public func addRepositoryDetails(_ details: GitHubRepositoryDetails, runsForkPullRequestWorkflows: Bool? = nil) {
        lock.withLock {
            state.repositoryDetails[details.fullName] = details
            state.forkPullRequestWorkflows[details.fullName] = runsForkPullRequestWorkflows
        }
    }

    public func setPermission(_ permission: GitHubCollaboratorPermission, of username: String, in repository: String) {
        lock.withLock { state.permissions[repository, default: [:]][username] = permission }
    }

    public func setMembership(_ membership: GitHubOrganizationMembership?, of username: String, in organization: String) {
        lock.withLock { state.memberships[organization, default: [:]][username] = membership }
    }

    /// Runs of `repository` that were cancelled through the API, in order.
    public func cancelledRuns(in repository: String) -> [Int64] { lock.withLock { state.cancelledRuns[repository] ?? [] } }

    /// Runs of `repository` whose failed jobs were re-run through the API, in order.
    public func rerunRuns(in repository: String) -> [Int64] { lock.withLock { state.rerunRuns[repository] ?? [] } }

    /// Adds a job to `repository`. A `queued` job's run shows up as a queued run.
    public func addJob(_ job: GitHubWorkflowJob, in repository: String) {
        lock.withLock { state.jobs[repository, default: []].append(job) }
    }

    private static func key(_ scope: GitHubRunnerScope) -> String {
        switch scope {
        case .organization(let login): return "orgs/\(login)"
        case .repository(let repository): return "repos/\(repository)"
        }
    }

    /// Makes `token` fail with `401` from now on, like a token for an installation that was removed.
    public func revokeToken(_ token: String) {
        lock.withLock { _ = state.revoked.insert(token) }
    }

    /// Every installation token issued so far.
    public var issuedTokens: [String] { lock.withLock { Array(state.tokens.keys).sorted() } }

    /// Requests to the API host, oldest first.
    public var requests: [RecordedRequest] { lock.withLock { state.requests } }

    /// Requests to the storage host, oldest first.
    public var storageRequests: [RecordedRequest] { lock.withLock { state.storageRequests } }

    // MARK: Routes

    private func record(_ request: Request, storage: Bool = false) {
        let recorded = RecordedRequest(
            method: request.method.rawValue, path: request.url.path, query: request.url.query ?? "",
            authorization: request.headers.first(name: .authorization), accept: request.headers.first(name: .accept),
            userAgent: request.headers.first(name: .userAgent)
        )
        lock.withLock {
            if storage { state.storageRequests.append(recorded) } else { state.requests.append(recorded) }
        }
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private func json(_ value: some Encodable, status: HTTPStatus = .ok, headers: HTTPHeaders = [:]) throws -> Response {
        var headers = headers
        headers.contentType = .json
        return Response(status: status, headers: headers, body: .init(data: try Self.encoder.encode(value)))
    }

    private func message(_ text: String, _ status: HTTPStatus) throws -> Response {
        try json(["message": text], status: status)
    }

    private enum Caller {
        case installation(Int64)
        case refused(Response)
    }

    /// The installation an `Authorization: Bearer ghs_…` header belongs to, or a `401`.
    private func installation(for request: Request) -> Caller {
        guard let token = request.headers.bearerAuthorization?.token else {
            return .refused((try? message("Requires authentication", .unauthorized)) ?? Response(status: .unauthorized))
        }
        let id: Int64? = lock.withLock { state.revoked.contains(token) ? nil : state.tokens[token] }
        guard let id else {
            return .refused((try? message("Bad credentials", .unauthorized)) ?? Response(status: .unauthorized))
        }
        return .installation(id)
    }

    /// Whether the request carries a JWT issued for this App.
    private func isAppJWT(_ request: Request) -> Bool {
        guard let token = request.headers.bearerAuthorization?.token else { return false }
        let parts = token.split(separator: ".")
        guard parts.count == 3 else { return false }
        var payload = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while payload.count % 4 != 0 { payload += "=" }
        guard let data = Data(base64Encoded: payload),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return "\(object["iss"] ?? "")" == appID
    }

    /// A page of `items` with GitHub's `Link` header, honouring `per_page` and `page`.
    private func page<T: Encodable>(_ items: [T], for request: Request, wrap: ((([T]), Int) -> any Encodable)? = nil) throws -> Response {
        let cap = lock.withLock { state.pageSize }
        let perPage = min(request.query[Int.self, at: "per_page"] ?? 30, cap)
        let page = max(1, request.query[Int.self, at: "page"] ?? 1)
        let start = (page - 1) * perPage
        let slice = start < items.count ? Array(items[start..<min(items.count, start + perPage)]) : []
        var headers = HTTPHeaders()
        if start + perPage < items.count {
            var components = URLComponents(string: "http://\(request.headers.first(name: .host) ?? "127.0.0.1")\(request.url.path)")!
            components.queryItems = [.init(name: "per_page", value: String(perPage)), .init(name: "page", value: String(page + 1))]
            headers.add(name: .link, value: "<\(components.string!)>; rel=\"next\"")
        }
        if let wrap { return try json(AnyEncodable(wrap(slice, items.count)), headers: headers) }
        return try json(slice, headers: headers)
    }

    private func routeAPI(storageBase: String) {
        api.get("app") { [self] request -> Response in
            record(request)
            guard isAppJWT(request) else { return try message("A JSON web token could not be decoded", .unauthorized) }
            struct AppRecord: Encodable { var id: Int; var slug: String; var name: String }
            return try json(AppRecord(id: Int(appID) ?? 0, slug: appSlug, name: "Funico Server Manager"))
        }

        api.get("app", "installations") { [self] request -> Response in
            record(request)
            guard isAppJWT(request) else { return try message("A JSON web token could not be decoded", .unauthorized) }
            let all = lock.withLock { state.installations.values.sorted { $0.id < $1.id } }
            return try page(all, for: request)
        }

        api.get("app", "installations", ":id") { [self] request -> Response in
            record(request)
            guard isAppJWT(request) else { return try message("A JSON web token could not be decoded", .unauthorized) }
            guard let id = request.parameters.get("id", as: Int64.self),
                  let installation = lock.withLock({ state.installations[id] }) else { return try message("Not Found", .notFound) }
            return try json(installation)
        }

        api.post("app", "installations", ":id", "access_tokens") { [self] request -> Response in
            record(request)
            guard isAppJWT(request) else { return try message("A JSON web token could not be decoded", .unauthorized) }
            guard let id = request.parameters.get("id", as: Int64.self),
                  lock.withLock({ state.installations[id] != nil }) else { return try message("Not Found", .notFound) }
            let token: String = lock.withLock {
                state.issued += 1
                let token = "ghs_fake_\(id)_\(state.issued)"
                state.tokens[token] = id
                return token
            }
            struct Issued: Encodable { var token: String; var expires_at: Date }
            return try json(Issued(token: token, expires_at: Date().addingTimeInterval(3_600)), status: .created)
        }

        api.get("installation", "repositories") { [self] request -> Response in
            record(request)
            switch installation(for: request) {
            case .refused(let response): return response
            case .installation(let id):
                let repositories = lock.withLock { state.repositories[id] ?? [] }
                struct Wrapper: Encodable { var total_count: Int; var repositories: [GitHubRepositoryRef] }
                return try page(repositories, for: request) { slice, total in Wrapper(total_count: total, repositories: slice) }
            }
        }

        api.get("repos", ":owner", ":repo", "releases") { [self] request -> Response in
            record(request)
            if case .refused(let response) = installation(for: request) { return response }
            let repository = "\(request.parameters.get("owner") ?? "")/\(request.parameters.get("repo") ?? "")"
            guard let releases = lock.withLock({ state.releases[repository] }) else { return try message("Not Found", .notFound) }
            return try page(releases, for: request)
        }

        api.get("repos", ":owner", ":repo", "releases", "latest") { [self] request -> Response in
            record(request)
            if case .refused(let response) = installation(for: request) { return response }
            let repository = "\(request.parameters.get("owner") ?? "")/\(request.parameters.get("repo") ?? "")"
            guard let release = lock.withLock({ state.releases[repository]?.first { !$0.draft && !$0.prerelease } }) else {
                return try message("Not Found", .notFound)
            }
            return try json(release)
        }

        api.get("repos", ":owner", ":repo", "releases", "tags", ":tag") { [self] request -> Response in
            record(request)
            if case .refused(let response) = installation(for: request) { return response }
            let repository = "\(request.parameters.get("owner") ?? "")/\(request.parameters.get("repo") ?? "")"
            let tag = request.parameters.get("tag") ?? ""
            guard let release = lock.withLock({ state.releases[repository]?.first { $0.tagName == tag } }) else {
                return try message("Not Found", .notFound)
            }
            return try json(release)
        }

        api.get("repos", ":owner", ":repo", "releases", "assets", ":id") { [self] request -> Response in
            record(request)
            if case .refused(let response) = installation(for: request) { return response }
            guard let id = request.parameters.get("id", as: Int64.self), lock.withLock({ state.assets[id] != nil }) else {
                return try message("Not Found", .notFound)
            }
            guard request.headers.first(name: .accept)?.contains("application/octet-stream") == true else {
                return try message("The fake serves assets only as application/octet-stream", .notAcceptable)
            }
            let response = Response(status: .found)
            response.headers.replaceOrAdd(name: .location, value: "\(storageBase)/asset/\(id)?sig=fake")
            return response
        }

        api.post("app-manifests", ":code", "conversions") { [self] request -> Response in
            record(request)
            let code = request.parameters.get("code") ?? ""
            guard let conversion = lock.withLock({ state.conversions.removeValue(forKey: code) }) else {
                return try message("Not Found", .notFound)
            }
            return try json(conversion, status: .created)
        }

        routeRunners()
    }

    private func routeRunners() {
        // Installation lookups, as the App.
        // RoutingKit refuses two parameter names at one position, so each prefix keeps the name its
        // other routes use.
        let lookups: [(PathComponent, String)] = [("orgs", "org"), ("users", "user")]
        for (prefix, parameter) in lookups {
            api.get(prefix, .parameter(parameter), "installation") { [self] request -> Response in
                record(request)
                guard isAppJWT(request) else { return try message("A JSON web token could not be decoded", .unauthorized) }
                let account = request.parameters.get(parameter) ?? ""
                let found = lock.withLock { state.installations.values.first { $0.account?.login?.lowercased() == account.lowercased() } }
                guard let found else { return try message("Not Found", .notFound) }
                return try json(found)
            }
        }
        api.get("repos", ":owner", ":repo", "installation") { [self] request -> Response in
            record(request)
            guard isAppJWT(request) else { return try message("A JSON web token could not be decoded", .unauthorized) }
            let repository = "\(request.parameters.get("owner") ?? "")/\(request.parameters.get("repo") ?? "")"
            let found: GitHubInstallation? = lock.withLock {
                guard let id = state.repositories.first(where: { $0.value.contains { $0.fullName == repository } })?.key else { return nil }
                return state.installations[id]
            }
            guard let found else { return try message("Not Found", .notFound) }
            return try json(found)
        }

        // Runners and variables, for organisations and repositories alike.
        let scopes: [([PathComponent], @Sendable (Request) -> String)] = [
            (["orgs", ":org"], { "orgs/\($0.parameters.get("org") ?? "")" }),
            (["repos", ":owner", ":repo"], { "repos/\($0.parameters.get("owner") ?? "")/\($0.parameters.get("repo") ?? "")" }),
        ]
        for (prefix, scopeKey) in scopes {
            api.post(prefix + ["actions", "runners", "generate-jitconfig"]) { [self] request -> Response in
                record(request)
                if case .refused(let response) = installation(for: request) { return response }
                struct Body: Decodable { var name: String; var runner_group_id: Int64; var labels: [String] }
                guard let body = try? request.content.decode(Body.self), !body.labels.isEmpty else {
                    return try message("Invalid request", .unprocessableEntity)
                }
                let key = scopeKey(request)
                let result: GitHubSelfHostedRunner? = lock.withLock {
                    guard !(state.runners[key] ?? []).contains(where: { $0.name == body.name }) else { return nil }
                    state.nextRunnerID += 1
                    let runner = GitHubSelfHostedRunner(
                        id: state.nextRunnerID, name: body.name, status: "offline", busy: false,
                        labels: body.labels.map(GitHubSelfHostedRunner.Label.init(name:))
                    )
                    state.runners[key, default: []].append(runner)
                    state.jitConfigs[runner.id] = "fake-jit-\(UUID().uuidString)"
                    return runner
                }
                guard let result else { return try message("Already exists - A runner with the name already exists.", .conflict) }
                struct Reply: Encodable { var runner: GitHubSelfHostedRunner; var encoded_jit_config: String }
                let config = lock.withLock { state.jitConfigs[result.id] ?? "" }
                return try json(Reply(runner: result, encoded_jit_config: config), status: .created)
            }

            api.get(prefix + ["actions", "runners"]) { [self] request -> Response in
                record(request)
                if case .refused(let response) = installation(for: request) { return response }
                let all = lock.withLock { state.runners[scopeKey(request)] ?? [] }
                struct Wrapper: Encodable { var total_count: Int; var runners: [GitHubSelfHostedRunner] }
                return try page(all, for: request) { slice, total in Wrapper(total_count: total, runners: slice) }
            }

            api.get(prefix + ["actions", "runners", ":id"]) { [self] request -> Response in
                record(request)
                if case .refused(let response) = installation(for: request) { return response }
                let id = request.parameters.get("id", as: Int64.self)
                guard let runner = lock.withLock({ state.runners[scopeKey(request)]?.first { $0.id == id } }) else {
                    return try message("Not Found", .notFound)
                }
                return try json(runner)
            }

            api.delete(prefix + ["actions", "runners", ":id"]) { [self] request -> Response in
                record(request)
                if case .refused(let response) = installation(for: request) { return response }
                let id = request.parameters.get("id", as: Int64.self)
                let removed: Bool? = lock.withLock {
                    guard let runner = state.runners[scopeKey(request)]?.first(where: { $0.id == id }) else { return nil }
                    // GitHub refuses to remove a runner that is running a job.
                    guard !runner.busy else { return false }
                    state.runners[scopeKey(request)]?.removeAll { $0.id == id }
                    return true
                }
                switch removed {
                case nil: return try message("Not Found", .notFound)
                case false?: return try message("Bad request - Runner \(id ?? 0) is still running a job.", .unprocessableEntity)
                case true?: return Response(status: .noContent)
                }
            }

            api.patch(prefix + ["actions", "variables", ":name"]) { [self] request -> Response in
                record(request)
                if case .refused(let response) = installation(for: request) { return response }
                struct Body: Decodable { var value: String }
                let name = request.parameters.get("name") ?? ""
                guard let body = try? request.content.decode(Body.self) else { return try message("Invalid request", .unprocessableEntity) }
                let updated: Bool = lock.withLock {
                    guard state.variables[scopeKey(request)]?[name] != nil else { return false }
                    state.variables[scopeKey(request)]?[name] = body.value
                    return true
                }
                return updated ? Response(status: .noContent) : try message("Not Found", .notFound)
            }

            api.post(prefix + ["actions", "variables"]) { [self] request -> Response in
                record(request)
                if case .refused(let response) = installation(for: request) { return response }
                struct Body: Decodable { var name: String; var value: String }
                guard let body = try? request.content.decode(Body.self) else { return try message("Invalid request", .unprocessableEntity) }
                let created: Bool = lock.withLock {
                    guard state.variables[scopeKey(request)]?[body.name] == nil else { return false }
                    state.variables[scopeKey(request), default: [:]][body.name] = body.value
                    return true
                }
                return created ? try json([String: String](), status: .created) : try message("Already exists", .conflict)
            }
        }

        api.get("orgs", ":org", "actions", "runner-groups") { [self] request -> Response in
            record(request)
            if case .refused(let response) = installation(for: request) { return response }
            let groups = lock.withLock { (state.runnerGroups["orgs/\(request.parameters.get("org") ?? "")"] ?? [:]).values.sorted { $0.id < $1.id } }
            struct Wrapper: Encodable { var total_count: Int; var runner_groups: [GitHubRunnerGroup] }
            return try page(groups, for: request) { slice, total in Wrapper(total_count: total, runner_groups: slice) }
        }

        api.get("orgs", ":org", "actions", "runner-groups", ":id") { [self] request -> Response in
            record(request)
            if case .refused(let response) = installation(for: request) { return response }
            let id = request.parameters.get("id", as: Int64.self) ?? 0
            guard let group = lock.withLock({ state.runnerGroups["orgs/\(request.parameters.get("org") ?? "")"]?[id] }) else {
                return try message("Not Found", .notFound)
            }
            return try json(group)
        }

        api.get("orgs", ":org", "memberships", ":user") { [self] request -> Response in
            record(request)
            if case .refused(let response) = installation(for: request) { return response }
            let org = request.parameters.get("org") ?? "", user = request.parameters.get("user") ?? ""
            guard let membership = lock.withLock({ state.memberships[org]?[user] }) else { return try message("Not Found", .notFound) }
            return try json(membership)
        }

        api.get("repos", ":owner", ":repo") { [self] request -> Response in
            record(request)
            if case .refused(let response) = installation(for: request) { return response }
            let repository = "\(request.parameters.get("owner") ?? "")/\(request.parameters.get("repo") ?? "")"
            guard let details = lock.withLock({ state.repositoryDetails[repository] }) else { return try message("Not Found", .notFound) }
            return try json(details)
        }

        api.get("repos", ":owner", ":repo", "actions", "permissions", "fork-pr-workflows-private-repos") { [self] request -> Response in
            record(request)
            if case .refused(let response) = installation(for: request) { return response }
            let repository = "\(request.parameters.get("owner") ?? "")/\(request.parameters.get("repo") ?? "")"
            guard let runs = lock.withLock({ state.forkPullRequestWorkflows[repository] }) else { return try message("Not Found", .notFound) }
            return try json(["run_workflows_from_fork_pull_requests": runs])
        }

        api.get("repos", ":owner", ":repo", "collaborators", ":user", "permission") { [self] request -> Response in
            record(request)
            if case .refused(let response) = installation(for: request) { return response }
            let repository = "\(request.parameters.get("owner") ?? "")/\(request.parameters.get("repo") ?? "")"
            let user = request.parameters.get("user") ?? ""
            guard let permission = lock.withLock({ state.permissions[repository]?[user] }) else {
                return try message("\(user) is not a user", .notFound)
            }
            return try json(permission)
        }

        api.get("repos", ":owner", ":repo", "actions", "runs") { [self] request -> Response in
            record(request)
            if case .refused(let response) = installation(for: request) { return response }
            let repository = "\(request.parameters.get("owner") ?? "")/\(request.parameters.get("repo") ?? "")"
            let status = request.query[String.self, at: "status"]
            let jobs = lock.withLock { state.jobs[repository] ?? [] }
            let runIDs = Array(Set(jobs.filter { status == nil || $0.status == status }.map(\.runID))).sorted()
            struct Run: Encodable { var id: Int64; var status: String }
            struct Wrapper: Encodable { var total_count: Int; var workflow_runs: [Run] }
            return try json(Wrapper(total_count: runIDs.count, workflow_runs: runIDs.map { Run(id: $0, status: status ?? "queued") }))
        }

        // A run: its own state once cancelled or re-run, otherwise derived from its jobs.
        api.get("repos", ":owner", ":repo", "actions", "runs", ":id") { [self] request -> Response in
            record(request)
            if case .refused(let response) = installation(for: request) { return response }
            let repository = "\(request.parameters.get("owner") ?? "")/\(request.parameters.get("repo") ?? "")"
            let id = request.parameters.get("id", as: Int64.self) ?? 0
            guard let run = lock.withLock({ runState(id, in: repository) }) else { return try message("Not Found", .notFound) }
            return try json(run)
        }

        // Cancelling completes the run at once here, with its unfinished jobs cancelled.
        api.post("repos", ":owner", ":repo", "actions", "runs", ":id", "cancel") { [self] request -> Response in
            record(request)
            if case .refused(let response) = installation(for: request) { return response }
            let repository = "\(request.parameters.get("owner") ?? "")/\(request.parameters.get("repo") ?? "")"
            let id = request.parameters.get("id", as: Int64.self) ?? 0
            let outcome: HTTPStatus = lock.withLock {
                guard let run = runState(id, in: repository) else { return .notFound }
                guard !run.isCompleted else { return .conflict }
                state.runs[repository, default: [:]][id] = GitHubWorkflowRun(id: id, status: "completed", conclusion: "cancelled",
                                                                            runAttempt: run.runAttempt)
                state.jobs[repository] = (state.jobs[repository] ?? []).map { job in
                    guard job.runID == id, job.status != "completed" else { return job }
                    var job = job
                    job.status = "completed"
                    job.conclusion = "cancelled"
                    return job
                }
                state.cancelledRuns[repository, default: []].append(id)
                return .accepted
            }
            if outcome == .accepted { return try json([String: String](), status: .accepted) }
            return try message(outcome == .conflict ? "Cannot cancel a workflow run that is completed." : "Not Found", outcome)
        }

        api.post("repos", ":owner", ":repo", "actions", "runs", ":id", "rerun-failed-jobs") { [self] request -> Response in
            record(request)
            if case .refused(let response) = installation(for: request) { return response }
            let repository = "\(request.parameters.get("owner") ?? "")/\(request.parameters.get("repo") ?? "")"
            let id = request.parameters.get("id", as: Int64.self) ?? 0
            let outcome: HTTPStatus = lock.withLock {
                guard let run = runState(id, in: repository) else { return .notFound }
                guard run.isCompleted else { return .forbidden }
                state.runs[repository, default: [:]][id] = GitHubWorkflowRun(id: id, status: "queued", runAttempt: (run.runAttempt ?? 1) + 1)
                state.rerunRuns[repository, default: []].append(id)
                return .created
            }
            if outcome == .created { return try json([String: String](), status: .created) }
            return try message(outcome == .forbidden ? "This workflow run is not completed." : "Not Found", outcome)
        }

        api.get("repos", ":owner", ":repo", "actions", "runs", ":id", "jobs") { [self] request -> Response in
            record(request)
            if case .refused(let response) = installation(for: request) { return response }
            let repository = "\(request.parameters.get("owner") ?? "")/\(request.parameters.get("repo") ?? "")"
            let id = request.parameters.get("id", as: Int64.self)
            let jobs = lock.withLock { (state.jobs[repository] ?? []).filter { $0.runID == id } }
            struct Wrapper: Encodable { var total_count: Int; var jobs: [GitHubWorkflowJob] }
            return try page(jobs, for: request) { slice, total in Wrapper(total_count: total, jobs: slice) }
        }
    }

    /// Call with the lock held.
    private func runState(_ id: Int64, in repository: String) -> GitHubWorkflowRun? {
        if let run = state.runs[repository]?[id] { return run }
        let jobs = (state.jobs[repository] ?? []).filter { $0.runID == id }
        guard !jobs.isEmpty else { return nil }
        if jobs.allSatisfy({ $0.status == "completed" }) {
            let failed = jobs.contains { $0.conclusion == "failure" || $0.conclusion == "cancelled" }
            return GitHubWorkflowRun(id: id, status: "completed", conclusion: failed ? "failure" : "success", runAttempt: 1)
        }
        let status = jobs.contains { $0.status == "in_progress" } ? "in_progress" : "queued"
        return GitHubWorkflowRun(id: id, status: status, runAttempt: 1)
    }

    private func routeStorage() {
        storage.get("asset", ":id") { [self] request -> Response in
            record(request, storage: true)
            guard let id = request.parameters.get("id", as: Int64.self), let data = lock.withLock({ state.assets[id] }) else {
                return Response(status: .notFound)
            }
            let truncate = lock.withLock { state.truncateDownloads }
            var headers = HTTPHeaders()
            headers.contentType = .binary
            // Declaring the full length and sending half is what a dropped connection looks like.
            headers.replaceOrAdd(name: .contentLength, value: String(data.count))
            let body = truncate ? data.prefix(data.count / 2) : data
            let response = Response(status: .ok, headers: headers, body: .init(data: Data(body)))
            return response
        }
    }
}

private struct AnyEncodable: Encodable {
    let value: any Encodable
    init(_ value: any Encodable) { self.value = value }
    func encode(to encoder: any Encoder) throws { try value.encode(to: encoder) }
}
