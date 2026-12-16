//
//  GitHubWorkflowRun.swift
//  github-access-vapor
//

import Foundation

/// A workflow run's state, as `GET /repos/<owner>/<repo>/actions/runs/<id>` reports it.
public struct GitHubWorkflowRun: Codable, Sendable, Hashable {

    public var id: Int64
    /// `queued`, `in_progress`, `completed`, `waiting`, `requested` or `pending`.
    public var status: String
    /// Set once the run is `completed`: `success`, `failure`, `cancelled`, ….
    public var conclusion: String?
    /// 1 for the first attempt, then one more for each re-run.
    public var runAttempt: Int?

    public init(id: Int64, status: String, conclusion: String? = nil, runAttempt: Int? = nil) {
        self.id = id
        self.status = status
        self.conclusion = conclusion
        self.runAttempt = runAttempt
    }

    public var isCompleted: Bool { status == "completed" }

    private enum CodingKeys: String, CodingKey {
        case id, status, conclusion
        case runAttempt = "run_attempt"
    }
}
