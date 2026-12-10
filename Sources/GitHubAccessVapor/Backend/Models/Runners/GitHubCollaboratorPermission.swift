//
//  GitHubCollaboratorPermission.swift
//  github-access-vapor
//

import Foundation

/// A user's permission on a repository, as
/// `GET /repos/<owner>/<name>/collaborators/<username>/permission` reports it.
public struct GitHubCollaboratorPermission: Codable, Sendable, Hashable {

    /// `admin`, `write`, `read` or `none` (`maintain` and `triage` are folded into `write` and `read`).
    public var permission: String
    /// The finer role: `admin`, `maintain`, `write`, `triage`, `read`, or a custom role's name.
    public var roleName: String?

    /// Whether the user administers the repository.
    public var isAdmin: Bool { permission == "admin" || roleName == "admin" }

    public init(permission: String, roleName: String? = nil) {
        self.permission = permission
        self.roleName = roleName
    }

    private enum CodingKeys: String, CodingKey {
        case permission
        case roleName = "role_name"
    }
}
