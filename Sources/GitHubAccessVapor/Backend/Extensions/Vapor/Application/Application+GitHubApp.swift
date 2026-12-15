import Foundation
import GitHubAccessModels
import Vapor

extension Application.GitHubAccess {

    /// The App's slug, which is what the install link is built from
    /// (`https://github.com/apps/<slug>/installations/new`).
    ///
    /// Fetched from `GET /app` once and remembered until the credentials change.
    public func appSlug() async throws -> String {
        try await store.appSlug {
            struct AppRecord: Decodable, Sendable { var slug: String }
            return try await GitHubAPI(store.application).json(AppRecord.self, .GET, "/app", auth: .app).slug
        }
    }

    /// One installation of this App, as GitHub reports it.
    ///
    /// This is how a claimed `installation_id` is verified: GitHub answers `404` for an installation
    /// that is not this App's, whoever the caller says they are.
    ///
    /// - Throws: ``GitHubAPIError`` with kind `.notFound` if the App has no such installation.
    public func installation(id: Int64) async throws -> GitHubInstallation {
        try await GitHubAPI(store.application).json(GitHubInstallation.self, .GET, "/app/installations/\(id)", auth: .app)
    }

    /// Every installation of this App, for a periodic reconciliation against missed webhooks.
    public func installations() async throws -> [GitHubInstallation] {
        try await GitHubAPI(store.application).pages([GitHubInstallation].self, "/app/installations", auth: .app) { $0 }
    }

    /// The installation on organisation `login`, or `nil` when the App is not installed there.
    public func installation(forOrganization login: String) async throws -> GitHubInstallation? {
        guard GitHubInstallationClient.isName(login) else { throw Abort(.badRequest, reason: "An organisation is written as its login.") }
        return try await lookUpInstallation("/orgs/\(login)/installation")
    }

    /// The installation on user account `login`, or `nil` when the App is not installed there.
    public func installation(forUser login: String) async throws -> GitHubInstallation? {
        guard GitHubInstallationClient.isName(login) else { throw Abort(.badRequest, reason: "A user is written as their login.") }
        return try await lookUpInstallation("/users/\(login)/installation")
    }

    /// The installation that reaches `repository` (`owner/name`), or `nil` when none does.
    public func installation(forRepository repository: String) async throws -> GitHubInstallation? {
        try await lookUpInstallation("\(try GitHubInstallationClient.repositoryPath(repository))/installation")
    }

    private func lookUpInstallation(_ path: String) async throws -> GitHubInstallation? {
        let api = GitHubAPI(store.application)
        let response = try await api.send(.GET, path, auth: .app)
        if response.status == .notFound { return nil }
        try api.check(response, success: [.ok])
        return try api.decode(GitHubInstallation.self, from: response)
    }

    /// REST access as one installation: repositories, releases and release assets.
    ///
    /// The installation token is minted, cached and renewed by `installationToken(for:)`; a token
    /// GitHub refuses is replaced once before the call fails.
    public func client(for installationID: Int64) -> GitHubInstallationClient {
        GitHubInstallationClient(installationID: installationID, api: GitHubAPI(store.application))
    }
}
