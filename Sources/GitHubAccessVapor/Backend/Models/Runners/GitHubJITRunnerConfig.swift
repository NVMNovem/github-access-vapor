//
//  GitHubJITRunnerConfig.swift
//  github-access-vapor
//

import Foundation

/// What `POST …/actions/runners/generate-jitconfig` returns: the runner GitHub registered and the
/// one-time configuration that starts it.
///
/// ``encodedJITConfig`` is a credential. It is left out of `description`, `debugDescription` and
/// reflection, so string interpolation and `dump` cannot put it in a log.
public struct GitHubJITRunnerConfig: Sendable {

    public let runner: GitHubSelfHostedRunner
    /// Pass this to the runner (`run.sh --jitconfig`) over a channel nobody else reads; never log it.
    public let encodedJITConfig: String

    public init(runner: GitHubSelfHostedRunner, encodedJITConfig: String) {
        self.runner = runner
        self.encodedJITConfig = encodedJITConfig
    }
}

extension GitHubJITRunnerConfig: Decodable {

    private enum CodingKeys: String, CodingKey {
        case runner
        case encodedJITConfig = "encoded_jit_config"
    }
}

extension GitHubJITRunnerConfig: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {

    public var description: String { "GitHubJITRunnerConfig(runner: \(runner.id), encodedJITConfig: <redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["runner": runner, "encodedJITConfig": "<redacted>"]) }
}
