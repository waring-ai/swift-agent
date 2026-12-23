//
//  AgentTeamMap.swift
//  SwiftAgentUI
//
//  A team of agents drawn as a tree, each under the agent it reports to,
//  showing who is working. Made to be the canvas under floating panels: it
//  keeps its agents inside the area the panels leave uncovered.
//

import SwiftAgent
import SwiftUI

/// Agents as a tree of avatars joined to the agent they report to, with what each is doing and how full its context is.
/// Tapping an agent selects it; tapping it again clears the selection. Inside a `FloatingPanelLayout` it stays clear of the panels.
public struct AgentTeamMap: View {
    private let agents: [AgentPresence]
    @Binding private var selection: String?

    @Environment(\.floatingPanelInsets) private var insets

    public init(agents: [AgentPresence], selection: Binding<String?>) {
        self.agents = agents
        _selection = selection
    }

    public var body: some View {
        GeometryReader { proxy in
            let area = Self.area(in: proxy.size, insets: insets, columns: Self.columns(agents))
            let points = Self.layout(agents).mapValues { unit in
                CGPoint(x: area.minX + unit.x * area.width, y: area.minY + unit.y * area.height)
            }
            let center = CGPoint(x: area.midX, y: area.midY)
            ZStack {
                links(points)
                ForEach(agents) { agent in
                    AgentMapNode(agent: agent, isSelected: agent.id == selection) {
                        selection = selection == agent.id ? nil : agent.id
                    }
                    .position(points[agent.id] ?? center)
                }
            }
            .animation(.spring(response: 0.4, dampingFraction: 0.85), value: area)
        }
        .overlay {
            if agents.isEmpty {
                Text("No agents yet")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func links(_ points: [String: CGPoint]) -> some View {
        ForEach(agents) { agent in
            if let parent = agent.identity.parentID, let from = points[parent], let to = points[agent.id] {
                let isActive = agent.activity.isWorking
                    || agents.first { $0.id == parent }?.activity.isWorking == true
                AgentMapLink(from: from, to: to)
                    .stroke(
                        isActive ? Color.blue.opacity(0.7) : Color.secondary.opacity(0.35),
                        style: StrokeStyle(lineWidth: isActive ? 2 : 1.5, lineCap: .round, dash: isActive ? [6, 4] : [])
                    )
            }
        }
    }

    // MARK: - Layout

    /// The widest row's width in nodes: how many agents have no agent under them.
    static func columns(_ agents: [AgentPresence]) -> Int {
        let parents = Set(agents.compactMap(\.identity.parentID))
        return max(1, agents.filter { !parents.contains($0.id) }.count)
    }

    /// Where the agents go: inside `size` less what floating panels cover, with room for each node's label. When
    /// that is too narrow for `columns` nodes side by side, it widens around its centre, as far as the canvas goes,
    /// so nodes pass under a panel's edge rather than over each other.
    static func area(in size: CGSize, insets: EdgeInsets, columns: Int = 1) -> CGRect {
        // Room for half a node either side of its centre, and above the top row for a caption over the canvas.
        let horizontal: CGFloat = 80
        let top: CGFloat = 96
        let bottom: CGFloat = 80
        let rect = CGRect(
            x: insets.leading + horizontal,
            y: insets.top + top,
            width: size.width - insets.leading - insets.trailing - horizontal * 2,
            height: size.height - insets.top - insets.bottom - top - bottom
        )
        let needed = CGFloat(columns - 1) * Self.nodeWidth
        let widest = max(size.width - horizontal * 2, 0)
        let width = min(max(rect.width, needed), widest)
        let minX = min(max(rect.midX - width / 2, horizontal), size.width - horizontal - width)
        return CGRect(x: max(minX, 0), y: rect.minY, width: max(width, 0), height: max(rect.height, 0))
    }

    /// The width a node takes, label included.
    static let nodeWidth: CGFloat = 150

    /// Each agent's place in a unit square: depth down the page, leaves spread evenly across it, and each parent
    /// centred over its children.
    static func layout(_ agents: [AgentPresence]) -> [String: CGPoint] {
        let rows = AgentPresence.tree(agents)
        guard !rows.isEmpty else { return [:] }
        var depth: [String: Int] = [:]
        var children: [String: [String]] = [:]
        var roots: [String] = []
        var parentOf: [String: String] = [:]
        for row in rows {
            depth[row.agent.id] = row.depth
            if row.depth > 0, let parent = row.agent.identity.parentID {
                children[parent, default: []].append(row.agent.id)
                parentOf[row.agent.id] = parent
            } else {
                roots.append(row.agent.id)
            }
        }
        var slot = 0.0
        var x: [String: Double] = [:]
        func place(_ id: String) -> Double {
            let kids = children[id] ?? []
            let value: Double
            if kids.isEmpty {
                value = slot
                slot += 1
            } else {
                let placed = kids.map(place)
                value = placed.reduce(0, +) / Double(placed.count)
            }
            x[id] = value
            return value
        }
        roots.forEach { _ = place($0) }
        let widest = max(slot - 1, 0)
        let deepest = Double(depth.values.max() ?? 0)
        var positions: [String: CGPoint] = [:]
        for (id, value) in x {
            positions[id] = CGPoint(
                x: widest == 0 ? 0.5 : value / widest,
                y: deepest == 0 ? 0.5 : Double(depth[id] ?? 0) / deepest
            )
        }
        return positions
    }
}

/// One agent on the map.
struct AgentMapNode: View {
    let agent: AgentPresence
    let isSelected: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            VStack(spacing: 5) {
                AgentAvatar(name: agent.name, size: 46)
                    .padding(3)
                    .overlay(Circle().strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 2.5))
                    .overlay {
                        if agent.activity.isWorking {
                            AgentWorkingRing()
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        AgentActivityDot(activity: agent.activity, size: 11)
                            .padding(2)
                            .background(Circle().fill(.background))
                    }
                Text(agent.name)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(agent.activity.title)
                    .font(.caption)
                    .foregroundStyle(agent.activity.isWorking ? Color.blue : Color.secondary)
            }
            .lineLimit(1)
            .frame(width: AgentTeamMap.nodeWidth)
            // Hung below the node, so agents in a row line up whether or not their usage is known.
            .overlay(alignment: .bottom) {
                if let usage = agent.contextUsage {
                    ContextUsageGauge(usage, style: .percentage)
                        .offset(y: 18)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(agent.activity.failure ?? [agent.name, agent.detail].compactMap { $0 }.joined(separator: " · "))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}

/// A ring turning around an agent that is working.
private struct AgentWorkingRing: View {
    var body: some View {
        TimelineView(.animation) { timeline in
            let angle = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.6) / 1.6 * 360
            Circle()
                .trim(from: 0, to: 0.3)
                .stroke(Color.blue, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(angle))
        }
    }
}

/// A gentle curve from a parent down to a child.
private struct AgentMapLink: Shape {
    var from: CGPoint
    var to: CGPoint

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(AnimatablePair(from.x, from.y), AnimatablePair(to.x, to.y)) }
        set {
            from = CGPoint(x: newValue.first.first, y: newValue.first.second)
            to = CGPoint(x: newValue.second.first, y: newValue.second.second)
        }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let middle = (from.y + to.y) / 2
        path.move(to: from)
        path.addCurve(to: to, control1: CGPoint(x: from.x, y: middle), control2: CGPoint(x: to.x, y: middle))
        return path
    }
}

// MARK: - Previews

#Preview("Team map") {
    AgentTeamMap(agents: AgentPresence.previewTeam, selection: .constant("coordinator"))
        .frame(width: 800, height: 420)
}
