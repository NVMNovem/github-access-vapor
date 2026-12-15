//
//  GitHubRunnerGroup.swift
//  github-access-vapor
//

import Foundation

/// An organisation's runner group, as `GET /orgs/<org>/actions/runner-groups/<id>` reports it.
public struct GitHubRunnerGroup: Codable, Sendable, Hashable {

    public var id: Int64
    public var name: String
    /// `all` or `selected`.
    public var visibility: String?
    /// Whether public repositories may send jobs to this group's runners.
    public var allowsPublicRepositories: Bool

    public init(id: Int64, name: String, visibility: String? = nil, allowsPublicRepositories: Bool = false) {
        self.id = id
        self.name = name
        self.visibility = visibility
        self.allowsPublicRepositories = allowsPublicRepositories
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, visibility
        case allowsPublicRepositories = "allows_public_repositories"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(Int64.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.visibility = try container.decodeIfPresent(String.self, forKey: .visibility)
        // Unknown means allowed: the safe reading for a check that refuses public repositories.
        self.allowsPublicRepositories = try container.decodeIfPresent(Bool.self, forKey: .allowsPublicRepositories) ?? true
    }
}
