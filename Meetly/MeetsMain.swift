//
//  MeetsMain.swift
//  Meetly
//

import Foundation
import SwiftUI

/// The app's entry point. `Meets --mcp` runs the read-only MCP server on stdin/stdout for AI agents
/// (Claude Code, Codex) and never starts the app: no window, no mic, no migration.
@main
enum MeetsMain {
    static func main() {
        if CommandLine.arguments.contains(MeetsMCPServer.launchArgument) {
            MeetsMCPServer.run()
        } else {
            MeetlyApp.main()
        }
    }
}
