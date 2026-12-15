//
//  GitHubSelfHostedRunner.swift
//  github-access-vapor
//

import Foundation

/// A self-hosted runner as `GET …/actions/runners` reports it.
public struct GitHubSelfHostedRunner: Codable, Sendable, Hashable {

    public struct Label: Codable, Sendable, Hashable {
        public var name: String
        public init(name: String) { self.name = name }
    }

    public var id: Int64
    public var name: String
    /// `online` or `offline`.
    public var status: String
    /// Whether the runner is running a job. A busy runner must never be removed.
    public var busy: Bool
    public var labels: [Label]

    public init(id: Int64, name: String, status: String = "online", busy: Bool = false, labels: [Label] = []) {
        self.id = id
        self.name = name
        self.status = status
        self.busy = busy
        self.labels = labels
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, status, busy, labels
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(Int64.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.status = try container.decodeIfPresent(String.self, forKey: .status) ?? "offline"
        // Unknown means busy: a runner is never treated as idle on a guess.
        self.busy = try container.decodeIfPresent(Bool.self, forKey: .busy) ?? true
        self.labels = try container.decodeIfPresent([Label].self, forKey: .labels) ?? []
    }
}
