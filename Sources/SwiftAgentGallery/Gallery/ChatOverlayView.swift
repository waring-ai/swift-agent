//
//  ChatOverlayView.swift
//  SwiftAgentGallery
//
//  SwiftAgentUI's agentChatOverlay as an app would use it: a chat with one
//  agent that drops from the top centre of the window over whatever page is
//  showing. The gallery window hosts the overlay; this page explains it.
//

import SwiftAgentUI
import SwiftUI

/// The chat overlay page.
struct ChatOverlayView: View {
    @ObservedObject var gallery: GalleryStore

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            prompt
        }
    }

    // MARK: - Parts

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "rectangle.topthird.inset.filled")
                .font(.title)
                .foregroundStyle(.tint)
                .frame(width: 36)
            VStack(alignment: .leading, spacing: 4) {
                Text("Chat overlay")
                    .font(.title2.weight(.semibold))
                Text("""
                    agentChatOverlay on the gallery window: AgentChatView in a floatingModal that drops from the top \
                    centre. Open it with ⌘K from any page; Esc, a click outside or its close button closes it.
                    """)
                    .foregroundStyle(.secondary)
                    .lineLimit(1...3)
            }
            Spacer(minLength: 12)
            Button {
                gallery.overlayChat.startOver()
            } label: {
                Label("Start Over", systemImage: "arrow.counterclockwise")
            }
            .help("Clear the overlay's conversation.")
        }
        .padding(12)
    }

    private var prompt: some View {
        VStack(spacing: 14) {
            Image(systemName: "rectangle.topthird.inset.filled")
                .font(.system(size: 44))
                .foregroundStyle(.tertiary)
            Text("Summon an agent over anything")
                .font(.title3.weight(.semibold))
            Text("""
                The conversation and your draft survive closing the overlay, and it keeps working while closed. \
                While the agent works, Esc stops it rather than closing the chat.
                """)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
            Button {
                gallery.isShowingOverlayChat = true
            } label: {
                Label("Ask \(ChatPlayground.agent.identity.name)", systemImage: "bubble.left.and.text.bubble.right")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Previews

#Preview("Chat overlay") {
    let gallery = GalleryStore()
    gallery.isShowingOverlayChat = true
    return GalleryView(gallery: gallery)
        .frame(width: 1_200, height: 760)
}
