//
//  GitHubRepositoryDetails.swift
//  github-access-vapor
//

import Foundation

/// A repository as `GET /repos/<owner>/<name>` reports it: the facts a runner host checks before
/// it accepts jobs from it.
public struct GitHubRepositoryDetails: Codable, Sendable, Hashable {

    public var id: Int64?
    public var fullName: String
    public var isPrivate: Bool
    /// `public`, `private` or `internal`. Older answers leave it out; then ``isPrivate`` decides.
    public var visibility: String
    public var isFork: Bool

    public init(id: Int64? = nil, fullName: String, isPrivate: Bool, visibility: String? = nil, isFork: Bool = false) {
        self.id = id
        self.fullName = fullName
        self.isPrivate = isPrivate
        self.visibility = visibility ?? (isPrivate ? "private" : "public")
        self.isFork = isFork
    }

    private enum CodingKeys: String, CodingKey {
        case id, visibility
        case fullName = "full_name"
        case isPrivate = "private"
        case isFork = "fork"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(Int64.self, forKey: .id)
        self.fullName = try container.decode(String.self, forKey: .fullName)
        // Unknown means public: the safe reading for a check that refuses public repositories.
        self.isPrivate = try container.decodeIfPresent(Bool.self, forKey: .isPrivate) ?? false
        self.visibility = try container.decodeIfPresent(String.self, forKey: .visibility) ?? (isPrivate ? "private" : "public")
        self.isFork = try container.decodeIfPresent(Bool.self, forKey: .isFork) ?? false
    }
}
