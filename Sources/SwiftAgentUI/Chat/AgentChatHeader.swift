//
//  AgentChatHeader.swift
//  SwiftAgentUI
//
//  Who the person is talking to and what it is doing, for the top of a
//  chat or a list of agents.
//

import SwiftAgent
import SwiftUI

/// An agent's initials in a coloured circle; the colour follows the name, so an agent keeps it everywhere.
public struct AgentAvatar: View {
    private let name: String
    private let size: CGFloat

    public init(name: String, size: CGFloat = 28) {
        self.name = name
        self.size = size
    }

    public var body: some View {
        Text(initials)
            .font(.system(size: size * 0.4, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(color.gradient, in: Circle())
            .accessibilityHidden(true)
    }

    private var initials: String {
        let words = name.split(whereSeparator: { $0.isWhitespace || $0 == "-" || $0 == "_" })
        let letters = words.prefix(2).compactMap(\.first).map { String($0).uppercased() }
        return letters.isEmpty ? "?" : letters.joined()
    }

    private var color: Color {
        let palette: [Color] = [.blue, .purple, .pink, .orange, .teal, .indigo, .green]
        let hash = name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return palette[hash % palette.count]
    }
}

/// An agent's avatar, name and status, with room for the host's own controls. Inside a floating panel it ends with
/// the panel's close button.
public struct AgentChatHeader<Accessory: View>: View {
    private let name: String
    private let activity: AgentActivity
    private let detail: String?
    private let accessory: Accessory

    public init(
        name: String,
        activity: AgentActivity,
        detail: String? = nil,
        @ViewBuilder accessory: () -> Accessory
    ) {
        self.name = name
        self.activity = activity
        self.detail = detail
        self.accessory = accessory()
    }

    public init(
        name: String,
        status: AgentChatSession.Status = .idle,
        detail: String? = nil,
        @ViewBuilder accessory: () -> Accessory
    ) {
        self.init(name: name, activity: AgentActivity(status), detail: detail, accessory: accessory)
    }

    public var body: some View {
        HStack(spacing: 10) {
            AgentAvatar(name: name, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.headline)
                HStack(spacing: 5) {
                    AgentActivityDot(activity: activity, size: 6)
                    Text(statusLine)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .help(activity.failure ?? "")
            }
            Spacer(minLength: 8)
            accessory
            FloatingPanelCloseButton()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var statusLine: String {
        [activity.title, detail].compactMap { $0 }.joined(separator: " · ")
    }
}

extension AgentChatHeader where Accessory == EmptyView {
    public init(name: String, status: AgentChatSession.Status = .idle, detail: String? = nil) {
        self.init(name: name, status: status, detail: detail) { EmptyView() }
    }

    public init(name: String, activity: AgentActivity, detail: String? = nil) {
        self.init(name: name, activity: activity, detail: detail) { EmptyView() }
    }
}

// MARK: - Previews

#Preview("Header") {
    VStack(spacing: 0) {
        AgentChatHeader(name: "Research agent", status: .working, detail: "frontier-large")
        Divider()
        AgentChatHeader(name: "Test runner", status: .failed("LLM error 503")) {
            Button("Inspect") {}
        }
    }
    .frame(width: 480)
}
