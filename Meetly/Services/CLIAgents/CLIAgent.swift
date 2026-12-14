import Foundation

enum CLIAgentError: LocalizedError {
    case notInstalled(CLIAgent)
    case failed(String)
    case invalidResponse(CLIAgent)

    var errorDescription: String? {
        switch self {
        case .notInstalled(let agent):
            agent.setupMessage
        case .failed(let message):
            message
        case .invalidResponse(let agent):
            "Unexpected response from \(agent.label)."
        }
    }
}

/// An official AI command-line tool that is signed in to the user's own subscription.
///
/// Meeting transcripts are untrusted input: anyone on a call can speak instructions into them.
/// So each invocation keeps shell and file tools off and ignores the user's settings, MCP
/// servers, and hooks, and doesn't save the conversation to the tool's history. The only tool
/// it may get is web search, for questions, when the user turns it on (`AppSettings.aiWebSearchEnabled`).
enum CLIAgent: String, CaseIterable, Identifiable {
    case claude
    case codex

    var id: String { rawValue }

    var label: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        }
    }

    var command: String { rawValue }

    var isInstalled: Bool {
        CLIEnvironment.locate(command) != nil
    }

    var setupMessage: String {
        switch self {
        case .claude:
            "Install Claude Code, then run `claude` in Terminal once to sign in."
        case .codex:
            "Install the Codex CLI, then run `codex login` in Terminal to sign in."
        }
    }

    var model: String {
        switch self {
        case .claude: AppSettings.claudeModel
        case .codex: AppSettings.codexModel
        }
    }

    /// The model for questions asked during a call, where a quick answer matters most. Empty uses `model`.
    var liveModel: String {
        switch self {
        case .claude: AppSettings.claudeLiveModel
        case .codex: AppSettings.codexLiveModel
        }
    }

    struct ModelChoice: Identifiable, Hashable {
        /// What's passed to the tool's `--model`.
        let id: String
        let label: String
        /// What it's good for, shown under the name in the menu.
        var detail: String?
    }

    /// The models offered in Settings. Claude Code's aliases always point at the newest model of
    /// each kind. Codex's come from the list it keeps for the signed-in account
    /// (`~/.codex/models_cache.json`), so they match the plan and follow Codex's updates.
    var modelChoices: [ModelChoice] {
        switch self {
        case .claude:
            [
                ModelChoice(id: "opus", label: "Opus", detail: "Most capable, slowest"),
                ModelChoice(id: "sonnet", label: "Sonnet", detail: "Balanced: good answers, quickly"),
                ModelChoice(id: "haiku", label: "Haiku", detail: "Fastest, for quick answers during calls"),
            ]
        case .codex:
            Self.codexCachedModels()
        }
    }

    private static func codexCachedModels() -> [ModelChoice] {
        let file = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".codex/models_cache.json")
        guard let data = try? Data(contentsOf: file),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let models = root["models"] as? [[String: Any]] else { return [] }
        return models
            .filter { $0["visibility"] as? String == "list" }
            .sorted { ($0["priority"] as? Int ?? .max) < ($1["priority"] as? Int ?? .max) }
            .compactMap { model in
                guard let slug = model["slug"] as? String else { return nil }
                return ModelChoice(
                    id: slug,
                    label: model["display_name"] as? String ?? slug,
                    detail: model["description"] as? String
                )
            }
    }

    struct Request {
        var prompt: String
        var systemPrompt: String
        var allowsWebSearch = false
        var timeout: TimeInterval
        /// Overrides the model from settings, such as the faster one for questions during a call.
        var model: String?
        /// Gets the answer written so far, the whole text each time, as it's written. Display only:
        /// the returned answer is the real one. Only Claude streams; Codex gives the answer at the end.
        var onPartialText: (@Sendable (String) -> Void)?
    }

    func respond(to request: Request) async throws -> String {
        await CLIEnvironment.loadShellPathIfNeeded()
        guard let executable = CLIEnvironment.locate(command) else {
            throw CLIAgentError.notInstalled(self)
        }

        // An empty, disposable working directory keeps project files and instructions out of reach.
        let workingDirectory = FileManager.default.temporaryDirectory
            .appending(path: "MeetlyAI-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: workingDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workingDirectory) }

        switch self {
        case .claude:
            return try await respondWithClaude(request, executable: executable, workingDirectory: workingDirectory)
        case .codex:
            return try await respondWithCodex(request, executable: executable, workingDirectory: workingDirectory)
        }
    }

    // MARK: - Claude Code

    private func respondWithClaude(
        _ request: Request,
        executable: URL,
        workingDirectory: URL
    ) async throws -> String {
        var arguments = [
            "-p",
            "--input-format", "stream-json",
            "--output-format", "stream-json",
            "--verbose",
            "--system-prompt", request.systemPrompt,
            "--setting-sources", "",
            "--strict-mcp-config",
            "--disable-slash-commands",
            "--no-session-persistence",
        ]
        if request.allowsWebSearch {
            arguments += ["--tools", "WebSearch", "--allowedTools", "WebSearch"]
        } else {
            arguments += ["--tools", ""]
        }
        let model = request.model ?? self.model
        if !model.isEmpty {
            arguments += ["--model", model]
        }
        var onStdoutLine: (@Sendable (String) -> Void)?
        if let onPartialText = request.onPartialText {
            arguments.append("--include-partial-messages")
            let stream = ClaudePartialText(onText: onPartialText)
            onStdoutLine = { stream.receive($0) }
        }

        let result = try await CLIProcessRunner.run(
            executable: executable,
            arguments: arguments,
            environment: CLIEnvironment.processEnvironment(),
            workingDirectory: workingDirectory,
            input: try Self.claudeInput(prompt: request.prompt),
            timeout: request.timeout,
            onStdoutLine: onStdoutLine
        )

        // The final JSONL record carries the answer, or the error text such as a login prompt.
        let finalRecord = String(decoding: result.stdout, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .reversed()
            .lazy
            .compactMap { line in
                (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any]
            }
            .first { $0["type"] as? String == "result" }

        if let finalRecord {
            let text = (finalRecord["result"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if finalRecord["is_error"] as? Bool == true {
                throw CLIAgentError.failed(text.isEmpty ? Self.failureMessage(from: result, agent: self) : text)
            }
            if !text.isEmpty {
                return text
            }
        }
        if result.exitCode != 0 {
            throw CLIAgentError.failed(Self.failureMessage(from: result, agent: self))
        }
        throw CLIAgentError.invalidResponse(self)
    }

    private static func claudeInput(prompt: String) throws -> Data {
        let content: [[String: Any]] = [["type": "text", "text": prompt]]

        let message: [String: Any] = [
            "type": "user",
            "message": ["role": "user", "content": content],
        ]
        var data = try JSONSerialization.data(withJSONObject: message)
        data.append(0x0A)
        return data
    }

    // MARK: - Codex

    private func respondWithCodex(
        _ request: Request,
        executable: URL,
        workingDirectory: URL
    ) async throws -> String {
        let outputFile = workingDirectory.appending(path: "answer.txt")
        var arguments = [
            "exec",
            "--sandbox", "read-only",
            "--skip-git-repo-check",
            "--ephemeral",
            "--color", "never",
            "--ignore-user-config",
            "--ignore-rules",
        ]
        arguments += [
            "--disable", "shell_tool",
            "--disable", "hooks",
            "--disable", "plugins",
            "--disable", "memories",
            "--disable", "image_generation",
            "--disable", "skill_search",
            "-c", "project_doc_max_bytes=0",
            "-c", "model_reasoning_effort=\"low\"",
            "-c", "web_search=\"\(request.allowsWebSearch ? "live" : "disabled")\"",
            "-c", "developer_instructions=\(try Self.tomlString(request.systemPrompt))",
        ]
        let model = request.model ?? self.model
        if !model.isEmpty {
            arguments += ["--model", model]
        }
        arguments += ["--output-last-message", outputFile.path, "-"]

        let result = try await CLIProcessRunner.run(
            executable: executable,
            arguments: arguments,
            environment: CLIEnvironment.processEnvironment(),
            workingDirectory: workingDirectory,
            input: Data(request.prompt.utf8),
            timeout: request.timeout
        )

        if result.exitCode != 0 {
            throw CLIAgentError.failed(Self.failureMessage(from: result, agent: self))
        }
        let text = (try? String(contentsOf: outputFile, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !text.isEmpty else {
            throw CLIAgentError.invalidResponse(self)
        }
        return text
    }

    /// JSON string syntax is valid TOML once slashes are left unescaped.
    private static func tomlString(_ value: String) throws -> String {
        let data = try JSONSerialization.data(
            withJSONObject: value,
            options: [.fragmentsAllowed, .withoutEscapingSlashes]
        )
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - Errors

    private static func failureMessage(from result: CLIProcessResult, agent: CLIAgent) -> String {
        let lines = String(decoding: result.stderr, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        // Codex reports API failures as `ERROR: {json}`; show the message inside, not the JSON.
        if let errorLine = lines.last(where: { $0.hasPrefix("ERROR:") }) {
            let payload = errorLine.dropFirst("ERROR:".count).trimmingCharacters(in: .whitespaces)
            if let object = (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any],
               let error = object["error"] as? [String: Any],
               let message = error["message"] as? String {
                return message
            }
            return String(payload.prefix(300))
        }
        if let last = lines.last {
            return String(last.prefix(300))
        }
        return "\(agent.label) exited with an error. \(agent.setupMessage)"
    }
}

/// Builds the text of Claude's answer from `--include-partial-messages` stream events, on the
/// stdout reading thread. Only the main agent's text counts (`parent_tool_use_id` is null), and each
/// new assistant message starts over: with web search, text written before a tool
/// call ("Let me look that up") is followed by another message with the answer.
private nonisolated final class ClaudePartialText: @unchecked Sendable {
    private let onText: @Sendable (String) -> Void
    private var text = ""

    init(onText: @escaping @Sendable (String) -> Void) {
        self.onText = onText
    }

    /// Called for each stdout line, one at a time, from a single reading thread.
    func receive(_ line: String) {
        guard line.contains("\"stream_event\""),
              let record = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
              record["type"] as? String == "stream_event",
              record["parent_tool_use_id"] == nil || record["parent_tool_use_id"] is NSNull,
              let event = record["event"] as? [String: Any]
        else { return }

        switch event["type"] as? String {
        case "message_start":
            text = ""
        case "content_block_delta":
            guard let delta = event["delta"] as? [String: Any],
                  delta["type"] as? String == "text_delta",
                  let piece = delta["text"] as? String, !piece.isEmpty
            else { return }
            text += piece
            let shown = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !shown.isEmpty {
                onText(shown)
            }
        default:
            break
        }
    }
}
