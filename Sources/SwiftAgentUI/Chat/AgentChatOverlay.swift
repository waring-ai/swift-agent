//
//  AgentChatOverlay.swift
//  SwiftAgentUI
//
//  A chat with one agent summoned over an app: AgentChatView in a floating
//  modal that drops from the top centre of the window.
//

import SwiftAgent
import SwiftUI

extension View {
    /// Presents a chat with the agent `session` runs in a `floatingModal` that drops from the top centre of this
    /// view while `isPresented`. Apply it to the root of a window to centre it on the window.
    ///
    /// The composer takes focus when the chat shows. The header's close button, a click outside and Escape close it;
    /// while the agent works, Escape stops the agent instead. Closing keeps the conversation and the draft. With a
    /// `workspace`, files the person drops or attaches are copied into it and tagged in the message by path.
    public func agentChatOverlay(
        isPresented: Binding<Bool>,
        session: AgentChatSession,
        title: String? = nil,
        placeholder: String = "Message",
        suggestions: [String] = [],
        allowsAttachments: Bool = true,
        workspace: (any ChatWorkspace)? = nil,
        width: CGFloat = 640,
        height: CGFloat = 560
    ) -> some View {
        modifier(AgentChatOverlay(
            isPresented: isPresented,
            session: session,
            title: title,
            placeholder: placeholder,
            suggestions: suggestions,
            allowsAttachments: allowsAttachments,
            workspace: workspace,
            size: CGSize(width: width, height: height)
        ))
    }
}

/// See `agentChatOverlay(isPresented:session:title:placeholder:suggestions:allowsAttachments:workspace:width:height:)`.
private struct AgentChatOverlay: ViewModifier {
    @Binding var isPresented: Bool
    @ObservedObject var session: AgentChatSession
    let title: String?
    let placeholder: String
    let suggestions: [String]
    let allowsAttachments: Bool
    let workspace: (any ChatWorkspace)?
    let size: CGSize

    func body(content: Content) -> some View {
        content
            .floatingModal(
                isPresented: $isPresented,
                width: size.width,
                height: size.height,
                // The composer's stop button answers Escape while the agent works.
                dismissesOnEscape: !session.isWorking
            ) {
                AgentChatView(
                    session: session,
                    title: title,
                    placeholder: placeholder,
                    suggestions: suggestions,
                    allowsAttachments: allowsAttachments,
                    workspace: workspace
                )
            }
    }
}

// MARK: - Previews

#Preview("Chat overlay") {
    Color.gray.opacity(0.15)
        .agentChatOverlay(
            isPresented: .constant(true),
            session: AgentChatSession(context: InspectorSamples.context, agent: InspectorSamples.agent) { context, _, _ in
                AgentTurnResult(reply: "", messages: context.history, toolCalls: [], spend: .zero,
                                durationMs: "0s", context: context)
            }
        )
        .frame(width: 1_000, height: 700)
}
