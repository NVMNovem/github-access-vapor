import Foundation
import GitHubAccessModels
import GitHubAccessVaporTesting
import Testing
import Vapor

@testable import GitHubAccessVapor

@Suite("Runner hosting endpoints", .serialized)
struct GitHubInstallationClientRunnersTests {

    private func withGitHub(_ body: (Application, FakeGitHub) async throws -> Void) async throws {
        let github = try await FakeGitHub()
        let app = try await Application.make(.testing)
        do {
            app.gitHubAccess.configuration.apiBaseURL = github.baseURL
            await app.gitHubAccess.useCredentials(GitHubAppCredentials(appID: github.appID, privateKeyPEM: TestAppKey.pem))
            github.addInstallation(
                GitHubInstallation(id: 7, account: GitHubAccount(login: "funico-nv")),
                repositories: [GitHubRepositoryRef(fullName: "funico-nv/app")]
            )
            try await body(app, github)
        } catch {
            try? await app.asyncShutdown()
            await github.shutdown()
            throw error
        }
        try await app.asyncShutdown()
        await github.shutdown()
    }

    @Test("a JIT runner is registered with its labels, and the config never shows up in a description")
    func generatesJITConfig() async throws {
        try await withGitHub { app, github in
            let client = app.gitHubAccess.client(for: 7)
            let config = try await client.generateJITConfig(
                in: .organization("funico-nv"), name: "ci-runner-1", labels: ["self-hosted", "linux", "arm64"], runnerGroupID: 3
            )
            #expect(config.runner.name == "ci-runner-1")
            #expect(config.runner.labels.map(\.name) == ["self-hosted", "linux", "arm64"])
            #expect(config.encodedJITConfig == github.jitConfig(forRunner: config.runner.id))
            #expect(!"\(config)".contains(config.encodedJITConfig))
            #expect(!String(reflecting: config).contains(config.encodedJITConfig))
            var dumped = ""
            dump(config, to: &dumped)
            #expect(!dumped.contains(config.encodedJITConfig))
            #expect(github.runners(in: .organization("funico-nv")).count == 1)
        }
    }

    @Test("runners are listed, read, and deleted; a gone runner is nil, not an error")
    func runnerLifecycle() async throws {
        try await withGitHub { app, github in
            github.pageSize = 1
            let scope = GitHubRunnerScope.repository("funico-nv/app")
            github.addRunner(GitHubSelfHostedRunner(id: 1, name: "a"), in: scope)
            github.addRunner(GitHubSelfHostedRunner(id: 2, name: "b", busy: true), in: scope)
            let client = app.gitHubAccess.client(for: 7)
            do { let value = try await client.runners(in: scope).map(\.id); #expect(value == [1, 2]) }
            do { let value = try await client.runner(id: 2, in: scope); #expect(value?.busy == true) }
            do { let value = try await client.deleteRunner(id: 1, in: scope); #expect(value) }
            do { let value = try await client.runner(id: 1, in: scope); #expect(value == nil) }
            do { let value = try await client.deleteRunner(id: 1, in: scope); #expect(!value) }
            await #expect(throws: GitHubAPIError.self) { try await client.deleteRunner(id: 2, in: scope) }
        }
    }

    @Test("a variable is created the first time and updated after")
    func setsVariable() async throws {
        try await withGitHub { app, github in
            let client = app.gitHubAccess.client(for: 7)
            try await client.setVariable("RUNNER_HEARTBEAT", value: "1", in: .organization("funico-nv"))
            try await client.setVariable("RUNNER_HEARTBEAT", value: "2", in: .organization("funico-nv"))
            #expect(github.variables(in: .organization("funico-nv")) == ["RUNNER_HEARTBEAT": "2"])
            await #expect(throws: Abort.self) { try await client.setVariable("../x", value: "1", in: .organization("funico-nv")) }
        }
    }

    @Test("names that would add a path segment are refused before a request is made")
    func refusesBadNames() async throws {
        try await withGitHub { app, github in
            let client = app.gitHubAccess.client(for: 7)
            await #expect(throws: Abort.self) { _ = try await client.runners(in: .organization("a/b")) }
            await #expect(throws: Abort.self) { _ = try await client.runners(in: .repository("a/b/c")) }
            await #expect(throws: Abort.self) { _ = try await client.organizationMembership(of: "x/../y", in: "funico-nv") }
            #expect(github.requests.isEmpty)
        }
    }

    @Test("repository facts, runner groups and the fork pull request setting are read")
    func safetyFacts() async throws {
        try await withGitHub { app, github in
            github.addRepositoryDetails(GitHubRepositoryDetails(fullName: "funico-nv/app", isPrivate: true), runsForkPullRequestWorkflows: false)
            github.addRunnerGroup(GitHubRunnerGroup(id: 3, name: "private-runners", allowsPublicRepositories: false), organization: "funico-nv")
            let client = app.gitHubAccess.client(for: 7)
            let repository = try await client.repository("funico-nv/app")
            #expect(repository.visibility == "private")
            do { let value = try await client.runsForkPullRequestWorkflows(in: "funico-nv/app"); #expect(value == false) }
            do { let value = try await client.runnerGroup(id: 3, organization: "funico-nv"); #expect(value.allowsPublicRepositories == false) }
            github.addRunnerGroup(GitHubRunnerGroup(id: 1, name: "Default", allowsPublicRepositories: true), organization: "funico-nv")
            do {
                let groups = try await client.runnerGroups(organization: "funico-nv")
                #expect(groups.map(\.name) == ["Default", "private-runners"])
                #expect(groups.map(\.allowsPublicRepositories) == [true, false])
            }
            do { let none = try await client.runnerGroups(organization: "nobody"); #expect(none.isEmpty) }
            await #expect(throws: Abort.self) { _ = try await client.runnerGroups(organization: "a/b") }
        }
    }

    @Test("admin checks read memberships and collaborator permissions")
    func adminChecks() async throws {
        try await withGitHub { app, github in
            github.setMembership(GitHubOrganizationMembership(state: "active", role: "admin"), of: "damian", in: "funico-nv")
            github.setMembership(GitHubOrganizationMembership(state: "pending", role: "admin"), of: "invited", in: "funico-nv")
            github.setPermission(GitHubCollaboratorPermission(permission: "write", roleName: "maintain"), of: "dev", in: "funico-nv/app")
            let client = app.gitHubAccess.client(for: 7)
            do { let value = try await client.organizationMembership(of: "damian", in: "funico-nv"); #expect(value?.isActiveAdmin == true) }
            do { let value = try await client.organizationMembership(of: "invited", in: "funico-nv"); #expect(value?.isActiveAdmin == false) }
            do { let value = try await client.organizationMembership(of: "stranger", in: "funico-nv"); #expect(value == nil) }
            do { let value = try await client.collaboratorPermission(of: "dev", in: "funico-nv/app"); #expect(value.isAdmin == false) }
            await #expect(throws: GitHubAPIError.self) { _ = try await client.collaboratorPermission(of: "stranger", in: "funico-nv/app") }
        }
    }

    @Test("queued jobs are collected from queued runs")
    func queuedJobs() async throws {
        try await withGitHub { app, github in
            github.addJob(GitHubWorkflowJob(id: 1, runID: 10, status: "queued", labels: ["self-hosted", "build-farm"]), in: "funico-nv/app")
            github.addJob(GitHubWorkflowJob(id: 2, runID: 10, status: "in_progress"), in: "funico-nv/app")
            github.addJob(GitHubWorkflowJob(id: 3, runID: 11, status: "queued"), in: "funico-nv/app")
            let jobs = try await app.gitHubAccess.client(for: 7).queuedJobs(in: "funico-nv/app")
            #expect(jobs.map(\.id).sorted() == [1, 3])
        }
    }

    @Test("a run is cancelled, then its cancelled jobs re-run")
    func cancelAndRerun() async throws {
        try await withGitHub { app, github in
            github.addJob(GitHubWorkflowJob(id: 1, runID: 20, status: "queued", labels: ["build-farm"]), in: "funico-nv/app")
            github.addJob(GitHubWorkflowJob(id: 2, runID: 20, status: "completed", conclusion: "success"), in: "funico-nv/app")
            let client = app.gitHubAccess.client(for: 7)

            do { let run = try await client.workflowRun(id: 20, in: "funico-nv/app"); #expect(run?.status == "queued") }
            do { let run = try await client.workflowRun(id: 99, in: "funico-nv/app"); #expect(run == nil) }
            await #expect(throws: GitHubAPIError.self) { try await client.rerunFailedJobs(ofRun: 20, in: "funico-nv/app") }

            #expect(try await client.cancelWorkflowRun(id: 20, in: "funico-nv/app"))
            do {
                let run = try await client.workflowRun(id: 20, in: "funico-nv/app")
                #expect(run?.isCompleted == true && run?.conclusion == "cancelled")
            }
            #expect(try await client.queuedJobs(in: "funico-nv/app").isEmpty)
            #expect(try await client.cancelWorkflowRun(id: 20, in: "funico-nv/app") == false)

            try await client.rerunFailedJobs(ofRun: 20, in: "funico-nv/app")
            do { let run = try await client.workflowRun(id: 20, in: "funico-nv/app"); #expect(run?.status == "queued" && run?.runAttempt == 2) }
            #expect(github.cancelledRuns(in: "funico-nv/app") == [20])
            #expect(github.rerunRuns(in: "funico-nv/app") == [20])
        }
    }

    @Test("an installation is found by organisation, user and repository")
    func installationLookups() async throws {
        try await withGitHub { app, _ in
            do { let value = try await app.gitHubAccess.installation(forOrganization: "funico-nv"); #expect(value?.id == 7) }
            do { let value = try await app.gitHubAccess.installation(forRepository: "funico-nv/app"); #expect(value?.id == 7) }
            do { let value = try await app.gitHubAccess.installation(forUser: "someone"); #expect(value == nil) }
            do { let value = try await app.gitHubAccess.installation(forRepository: "other/app"); #expect(value == nil) }
        }
    }
}
