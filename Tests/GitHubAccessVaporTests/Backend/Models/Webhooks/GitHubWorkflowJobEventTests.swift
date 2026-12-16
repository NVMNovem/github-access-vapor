import Foundation
import Testing

@testable import GitHubAccessVapor

@Suite("workflow_job event")
struct GitHubWorkflowJobEventTests {

    @Test("a queued delivery decodes with its labels, repository and installation")
    func decodesQueued() throws {
        let json = """
        {"action":"queued","workflow_job":{"id":29679449,"run_id":5,"status":"queued","conclusion":null,
         "labels":["self-hosted","linux","build-farm"],"runner_id":null,"created_at":"2026-12-10T10:00:00Z","name":"build"},
         "repository":{"id":1,"full_name":"funico-nv/app","private":true},
         "organization":{"login":"funico-nv"},"sender":{"login":"damian"},"installation":{"id":7}}
        """
        let event = try GitHubWebhookDelivery.makeDecoder().decode(GitHubWorkflowJobEvent.self, from: Data(json.utf8))
        #expect(event.action == .queued)
        #expect(event.workflowJob.labels == ["self-hosted", "linux", "build-farm"])
        #expect(event.workflowJob.createdAt != nil)
        #expect(event.repository.isPrivate)
        #expect(event.organization?.login == "funico-nv")
        #expect(event.installation?.id == 7)
        #expect(GitHubWorkflowJobEvent.eventName.rawValue == "workflow_job")
    }

    @Test("an unknown action still decodes")
    func unknownAction() throws {
        let json = """
        {"action":"something_new","workflow_job":{"id":1,"run_id":2,"status":"completed","conclusion":"success"},
         "repository":{"full_name":"a/b"}}
        """
        let event = try GitHubWebhookDelivery.makeDecoder().decode(GitHubWorkflowJobEvent.self, from: Data(json.utf8))
        #expect(event.action.rawValue == "something_new")
        #expect(event.workflowJob.conclusion == "success")
    }
}
