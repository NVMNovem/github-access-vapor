//
//  GitHubWorkflowJob.swift
//  github-access-vapor
//

import Foundation

/// One job of a workflow run, as the `workflow_job` webhook and `GET …/actions/runs/<id>/jobs`
/// report it.
public struct GitHubWorkflowJob: Codable, Sendable, Hashable {

    public var id: Int64
    public var runID: Int64
    public var name: String?
    /// `queued`, `in_progress`, `completed`, `waiting`, `requested` or `pending`.
    public var status: String
    /// Set once the job is `completed`: `success`, `failure`, `cancelled`, `skipped`, ….
    public var conclusion: String?
    /// The `runs-on` labels. A self-hosted runner takes the job only if it carries all of them.
    public var labels: [String]
    public var runnerID: Int64?
    public var runnerName: String?
    public var runnerGroupID: Int64?
    public var headBranch: String?
    public var workflowName: String?
    public var createdAt: Date?
    public var startedAt: Date?
    public var completedAt: Date?

    public init(
        id: Int64, runID: Int64, name: String? = nil, status: String = "queued", conclusion: String? = nil,
        labels: [String] = [], runnerID: Int64? = nil, runnerName: String? = nil, runnerGroupID: Int64? = nil,
        headBranch: String? = nil, workflowName: String? = nil,
        createdAt: Date? = nil, startedAt: Date? = nil, completedAt: Date? = nil
    ) {
        self.id = id
        self.runID = runID
        self.name = name
        self.status = status
        self.conclusion = conclusion
        self.labels = labels
        self.runnerID = runnerID
        self.runnerName = runnerName
        self.runnerGroupID = runnerGroupID
        self.headBranch = headBranch
        self.workflowName = workflowName
        self.createdAt = createdAt
        self.startedAt = startedAt
        self.completedAt = completedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, status, conclusion, labels
        case runID = "run_id"
        case runnerID = "runner_id"
        case runnerName = "runner_name"
        case runnerGroupID = "runner_group_id"
        case headBranch = "head_branch"
        case workflowName = "workflow_name"
        case createdAt = "created_at"
        case startedAt = "started_at"
        case completedAt = "completed_at"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(Int64.self, forKey: .id)
        self.runID = try container.decode(Int64.self, forKey: .runID)
        self.name = try container.decodeIfPresent(String.self, forKey: .name)
        self.status = try container.decode(String.self, forKey: .status)
        self.conclusion = try container.decodeIfPresent(String.self, forKey: .conclusion)
        self.labels = try container.decodeIfPresent([String].self, forKey: .labels) ?? []
        self.runnerID = try container.decodeIfPresent(Int64.self, forKey: .runnerID)
        self.runnerName = try container.decodeIfPresent(String.self, forKey: .runnerName)
        self.runnerGroupID = try container.decodeIfPresent(Int64.self, forKey: .runnerGroupID)
        self.headBranch = try container.decodeIfPresent(String.self, forKey: .headBranch)
        self.workflowName = try container.decodeIfPresent(String.self, forKey: .workflowName)
        // GitHub sends dates as ISO 8601; a decoder without that strategy still reads the rest.
        self.createdAt = try? container.decodeIfPresent(Date.self, forKey: .createdAt)
        self.startedAt = try? container.decodeIfPresent(Date.self, forKey: .startedAt)
        self.completedAt = try? container.decodeIfPresent(Date.self, forKey: .completedAt)
    }
}
