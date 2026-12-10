//
//  GitHubOrganizationMembership.swift
//  github-access-vapor
//

import Foundation

/// A user's membership of an organisation, as `GET /orgs/<org>/memberships/<username>` reports it.
/// The App needs the organisation permission `members: read` for it.
public struct GitHubOrganizationMembership: Codable, Sendable, Hashable {

    /// `active` or `pending`. A pending invitation is not a member yet.
    public var state: String
    /// `admin` or `member`.
    public var role: String

    /// Whether the user is an active owner of the organisation.
    public var isActiveAdmin: Bool { state == "active" && role == "admin" }

    public init(state: String, role: String) {
        self.state = state
        self.role = role
    }
}
