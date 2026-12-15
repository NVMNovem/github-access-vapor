//
//  GitHubInstallationClient+Access.swift
//  github-access-vapor
//

import Foundation
import Vapor

/// Who may do what, asked as the installation, so a service never has to keep a user's token to
/// decide whether that user administers an organisation or a repository.
extension GitHubInstallationClient {

    /// The repository, with its visibility.
    public func repository(_ repository: String) async throws -> GitHubRepositoryDetails {
        try await api.json(GitHubRepositoryDetails.self, .GET, try Self.repositoryPath(repository), auth: .installation(installationID))
    }

    /// Whether a private repository runs workflows from fork pull requests, or `nil` when GitHub
    /// does not say (public repositories, or an App without `administration: read`).
    public func runsForkPullRequestWorkflows(in repository: String) async throws -> Bool? {
        let path = try Self.repositoryPath(repository)
        let response = try await api.send(.GET, "\(path)/actions/permissions/fork-pr-workflows-private-repos", auth: .installation(installationID))
        guard response.status == .ok else { return nil }
        struct Body: Decodable, Sendable { var run_workflows_from_fork_pull_requests: Bool }
        return try? api.decode(Body.self, from: response).run_workflows_from_fork_pull_requests
    }

    /// `username`'s permission on `repository`.
    ///
    /// - Throws: ``GitHubAPIError`` with kind `.notFound` when the user is not a collaborator.
    public func collaboratorPermission(of username: String, in repository: String) async throws -> GitHubCollaboratorPermission {
        guard Self.isName(username) else { throw Abort(.badRequest, reason: "A username is a GitHub login.") }
        let path = try Self.repositoryPath(repository)
        return try await api.json(
            GitHubCollaboratorPermission.self, .GET, "\(path)/collaborators/\(username)/permission", auth: .installation(installationID)
        )
    }

    /// `username`'s membership of `organization`, or `nil` when they are not a member.
    public func organizationMembership(of username: String, in organization: String) async throws -> GitHubOrganizationMembership? {
        guard Self.isName(username) else { throw Abort(.badRequest, reason: "A username is a GitHub login.") }
        let path = try GitHubRunnerScope.organization(organization).path()
        let response = try await api.send(.GET, "\(path)/memberships/\(username)", auth: .installation(installationID))
        if response.status == .notFound { return nil }
        try api.check(response, success: [.ok])
        return try api.decode(GitHubOrganizationMembership.self, from: response)
    }
}
