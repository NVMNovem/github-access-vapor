//
//  GitHubWorkflowJobEvent.swift
//  github-access-vapor
//

import Foundation

/// The payload of a `workflow_job` webhook delivery: a job was queued, picked up, or finished.
///
/// This is how a self-hosted runner host learns about work without polling:
///
/// ```swift
/// app.gitHubEvents.on(.workflowJob) { event, request in
///     guard event.action == .queued, event.workflowJob.labels.contains("self-hosted") else { return }
///     // start a runner for event.repository.fullName
/// }
/// ```
public struct GitHubWorkflowJobEvent: GitHubWebhookEvent {

    public static let eventName: GitHubEventName = .workflowJob

    public let action: Action
    public let workflowJob: GitHubWorkflowJob
    public let repository: GitHubRepository
    /// Set when the repository belongs to an organisation.
    public let organization: GitHubUser?
    public let sender: GitHubUser?
    public let installation: GitHubInstallationReference?

    /// The `action` field of a `workflow_job` payload. Open, like every action type here.
    public struct Action: RawRepresentable, Hashable, Sendable, Codable, ExpressibleByStringLiteral {

        public let rawValue: String

        public init(rawValue: String) { self.rawValue = rawValue }
        public init(_ rawValue: String) { self.rawValue = rawValue }
        public init(stringLiteral value: StringLiteralType) { self.rawValue = value }

        public static let queued: Action = "queued"
        public static let waiting: Action = "waiting"
        public static let inProgress: Action = "in_progress"
        public static let completed: Action = "completed"
    }

    private enum CodingKeys: String, CodingKey {
        case action
        case workflowJob = "workflow_job"
        case repository
        case organization
        case sender
        case installation
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.action = try container.decode(Action.self, forKey: .action)
        self.workflowJob = try container.decode(GitHubWorkflowJob.self, forKey: .workflowJob)
        self.repository = try container.decode(GitHubRepository.self, forKey: .repository)
        self.organization = try container.decodeIfPresent(GitHubUser.self, forKey: .organization)
        self.sender = try container.decodeIfPresent(GitHubUser.self, forKey: .sender)
        self.installation = try container.decodeIfPresent(GitHubInstallationReference.self, forKey: .installation)
    }

    public init(
        action: Action,
        workflowJob: GitHubWorkflowJob,
        repository: GitHubRepository,
        organization: GitHubUser? = nil,
        sender: GitHubUser? = nil,
        installation: GitHubInstallationReference? = nil
    ) {
        self.action = action
        self.workflowJob = workflowJob
        self.repository = repository
        self.organization = organization
        self.sender = sender
        self.installation = installation
    }
}
