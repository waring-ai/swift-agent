//
//  ChatPlaygroundView.swift
//  SwiftAgentGallery
//
//  SwiftAgentUI's AgentChatView as an app would use it, with the live
//  inspector beside it on demand.
//

import SwiftAgentUI
import SwiftUI

/// The playground: a chat with the demo agent, and optionally its requests.
struct ChatPlaygroundView: View {
    @ObservedObject var playground: ChatPlayground

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                AgentChatView(
                    session: playground.session,
                    placeholder: "Ask about the swift-parser repository",
                    suggestions: ChatPlayground.suggestions
                )
                .chatToolTitles(ChatPlayground.toolTitle)
                if playground.showsInspector {
                    Divider()
                    LiveAgentInspector(store: playground.store)
                        .frame(width: 520)
                }
            }
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.title)
                .foregroundStyle(.tint)
                .frame(width: 36)
            VStack(alignment: .leading, spacing: 4) {
                Text("Chat playground")
                    .font(.title2.weight(.semibold))
                Text("""
                    AgentChatView over a real AgentChatSession and AgentLoop, answered by a pretend model. \
                    Try the suggestions, stop a turn, or retry a failed one.
                    """)
                    .foregroundStyle(.secondary)
                    .lineLimit(1...3)
            }
            Spacer(minLength: 12)
            Toggle(isOn: $playground.showsInspector) {
                Label("Inspector", systemImage: "sidebar.right")
            }
            .toggleStyle(.button)
            .help("Show the requests the chat makes in the live inspector.")
            Button {
                playground.startOver()
            } label: {
                Label("Start Over", systemImage: "arrow.counterclockwise")
            }
            .help("Clear the conversation and its recorded requests.")
        }
        .padding(12)
    }
}

// MARK: - Previews

#Preview("Playground") {
    ChatPlaygroundView(playground: ChatPlayground())
        .frame(width: 1_000, height: 720)
}
