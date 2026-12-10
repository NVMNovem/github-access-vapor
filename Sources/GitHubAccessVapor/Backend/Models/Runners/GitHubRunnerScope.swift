//
//  GitHubRunnerScope.swift
//  github-access-vapor
//

import Vapor

/// Where self-hosted runners and Actions variables live: an organisation or one repository.
///
/// The names are validated when the scope is used, so a value that came from a user cannot steer a
/// call to another path.
public enum GitHubRunnerScope: Sendable, Hashable, Codable {
    case organization(String)
    /// `owner/name`.
    case repository(String)

    /// `/orgs/<org>` or `/repos/<owner>/<name>`.
    internal func path() throws -> String {
        switch self {
        case .organization(let login):
            guard GitHubInstallationClient.isName(login) else {
                throw Abort(.badRequest, reason: "An organisation is written as its login.")
            }
            return "/orgs/\(login)"
        case .repository(let repository):
            return try GitHubInstallationClient.repositoryPath(repository)
        }
    }
}
