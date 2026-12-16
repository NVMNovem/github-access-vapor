//
//  GitHubInstallationClient+Runners.swift
//  github-access-vapor
//

import Foundation
import Vapor

/// Self-hosted runners, Actions variables and queued jobs, for an App that hosts runners.
///
/// Needs `organization_self_hosted_runners: write` for organisations, `administration: write` for
/// repositories, `actions_variables`/`organization_actions_variables: write` for variables,
/// `actions: read` for jobs and runs, and `actions: write` to cancel or re-run a run.
extension GitHubInstallationClient {

    // MARK: Runners

    /// Registers a just-in-time runner: it takes exactly one job and is removed by GitHub afterwards.
    ///
    /// - Parameter runnerGroupID: `1` is the default group. Repositories have only that one.
    public func generateJITConfig(
        in scope: GitHubRunnerScope, name: String, labels: [String], runnerGroupID: Int64 = 1, workFolder: String = "_work"
    ) async throws -> GitHubJITRunnerConfig {
        struct Body: Encodable, Sendable {
            var name: String
            var runner_group_id: Int64
            var labels: [String]
            var work_folder: String
        }
        let body = Body(name: name, runner_group_id: runnerGroupID, labels: labels, work_folder: workFolder)
        return try await api.json(
            GitHubJITRunnerConfig.self, .POST, "\(try scope.path())/actions/runners/generate-jitconfig",
            auth: .installation(installationID), body: body, success: [.created]
        )
    }

    /// Every self-hosted runner registered in `scope`.
    public func runners(in scope: GitHubRunnerScope) async throws -> [GitHubSelfHostedRunner] {
        struct Page: Decodable, Sendable { var runners: [GitHubSelfHostedRunner] }
        return try await api.pages(Page.self, "\(try scope.path())/actions/runners", auth: .installation(installationID)) { $0.runners }
    }

    /// One runner, or `nil` when GitHub no longer knows it (a JIT runner is gone after its job).
    public func runner(id: Int64, in scope: GitHubRunnerScope) async throws -> GitHubSelfHostedRunner? {
        let response = try await api.send(.GET, "\(try scope.path())/actions/runners/\(id)", auth: .installation(installationID))
        if response.status == .notFound { return nil }
        try api.check(response, success: [.ok])
        return try api.decode(GitHubSelfHostedRunner.self, from: response)
    }

    /// Removes a runner. One that is already gone is not an error.
    ///
    /// - Returns: `false` if GitHub did not know the runner.
    @discardableResult
    public func deleteRunner(id: Int64, in scope: GitHubRunnerScope) async throws -> Bool {
        let response = try await api.send(.DELETE, "\(try scope.path())/actions/runners/\(id)", auth: .installation(installationID))
        try api.check(response, success: [.noContent, .notFound])
        return response.status == .noContent
    }

    /// An organisation's runner group.
    public func runnerGroup(id: Int64, organization: String) async throws -> GitHubRunnerGroup {
        let path = try GitHubRunnerScope.organization(organization).path()
        return try await api.json(GitHubRunnerGroup.self, .GET, "\(path)/actions/runner-groups/\(id)", auth: .installation(installationID))
    }

    /// All of an organisation's runner groups, for a picker. Each says whether public
    /// repositories may use it.
    public func runnerGroups(organization: String) async throws -> [GitHubRunnerGroup] {
        struct Page: Decodable, Sendable { var runner_groups: [GitHubRunnerGroup] }
        let path = try GitHubRunnerScope.organization(organization).path()
        return try await api.pages(Page.self, "\(path)/actions/runner-groups", auth: .installation(installationID)) { $0.runner_groups }
    }

    // MARK: Variables

    /// Creates or updates an Actions variable. An organisation variable is created visible to
    /// private repositories only.
    public func setVariable(_ name: String, value: String, in scope: GitHubRunnerScope) async throws {
        guard Self.isName(name) else { throw Abort(.badRequest, reason: "A variable name is letters, digits and underscores.") }
        struct Body: Encodable, Sendable { var name: String; var value: String; var visibility: String? }
        let base = "\(try scope.path())/actions/variables"
        // PATCH answers 404 for a variable that does not exist yet; then it is created.
        let patch = try await api.send(.PATCH, "\(base)/\(name)", auth: .installation(installationID), body: Body(name: name, value: value))
        if patch.status == .noContent { return }
        guard patch.status == .notFound else { throw GitHubAPI.error(from: patch) }
        var create = Body(name: name, value: value)
        if case .organization = scope { create.visibility = "private" }
        let created = try await api.send(.POST, base, auth: .installation(installationID), body: create)
        try api.check(created, success: [.created])
    }

    // MARK: Jobs

    /// Jobs of `repository` that wait for a runner. GitHub has no listing for that, so this is
    /// queued runs and then each run's jobs: one call plus one per run.
    public func queuedJobs(in repository: String, maxRuns: Int = 50) async throws -> [GitHubWorkflowJob] {
        let path = try Self.repositoryPath(repository)
        struct Runs: Decodable, Sendable { struct Run: Decodable, Sendable { var id: Int64 }; var workflow_runs: [Run] }
        struct Jobs: Decodable, Sendable { var jobs: [GitHubWorkflowJob] }
        let runs = try await api.json(
            Runs.self, .GET, "\(path)/actions/runs", query: ["status": "queued", "per_page": String(max(1, min(maxRuns, 100)))],
            auth: .installation(installationID)
        )
        var queued: [GitHubWorkflowJob] = []
        for run in runs.workflow_runs {
            let jobs = try await api.pages(
                Jobs.self, "\(path)/actions/runs/\(run.id)/jobs", query: ["filter": "latest"], auth: .installation(installationID)
            ) { $0.jobs }
            queued += jobs.filter { $0.status == "queued" }
        }
        return queued
    }

    // MARK: Workflow runs

    /// One workflow run, or `nil` when GitHub does not know it.
    public func workflowRun(id: Int64, in repository: String) async throws -> GitHubWorkflowRun? {
        let path = try Self.repositoryPath(repository)
        let response = try await api.send(.GET, "\(path)/actions/runs/\(id)", auth: .installation(installationID))
        if response.status == .notFound { return nil }
        try api.check(response, success: [.ok])
        return try api.decode(GitHubWorkflowRun.self, from: response)
    }

    /// Asks GitHub to cancel a run. Cancelling is asynchronous: the run reaches `completed` with
    /// conclusion `cancelled` a moment later (see ``workflowRun(id:in:)``).
    ///
    /// - Returns: `false` if the run had already completed (GitHub answers 409).
    @discardableResult
    public func cancelWorkflowRun(id: Int64, in repository: String) async throws -> Bool {
        let path = try Self.repositoryPath(repository)
        let response = try await api.send(.POST, "\(path)/actions/runs/\(id)/cancel", auth: .installation(installationID))
        try api.check(response, success: [.accepted, .conflict])
        return response.status == .accepted
    }

    /// Re-runs the failed and cancelled jobs of a completed run, as a new attempt. Each job's
    /// `runs-on` is evaluated again, with the variables as they are now.
    public func rerunFailedJobs(ofRun id: Int64, in repository: String) async throws {
        let path = try Self.repositoryPath(repository)
        let response = try await api.send(.POST, "\(path)/actions/runs/\(id)/rerun-failed-jobs", auth: .installation(installationID))
        try api.check(response, success: [.created])
    }

    // MARK: Names

    /// A login or variable name: letters, digits, `-` and `_`, nothing that adds a path segment.
    internal static func isName(_ value: String) -> Bool {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
        return !value.isEmpty && value.count <= 100 && value.unicodeScalars.allSatisfy(allowed.contains)
    }
}
