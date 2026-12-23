//
//  GalleryStore.swift
//  SwiftAgentGallery
//
//  The gallery's state: a session per scenario, made when first shown, and
//  the conversations opened from JSON files.
//

import Foundation
import SwiftAgent

/// The scenarios and opened files the gallery lists.
@MainActor
final class GalleryStore: ObservableObject {
    // MARK: - Properties

    let scenarios: [MockScenario]
    @Published private(set) var opened: [OpenedContext]
    @Published var openError: String?
    /// The interactive chat, kept so its conversation survives switching away and back.
    let playground = ChatPlayground()
    /// The team of agents behind the floating panels page.
    let workspace = TeamWorkspace()
    /// The agent the chat overlay talks to, over any page of the gallery.
    let overlayChat = ChatPlayground()
    @Published var isShowingOverlayChat = false

    private var sessions: [String: ScenarioSession] = [:]

    // MARK: - Init

    init(scenarios: [MockScenario] = GalleryCatalogue.scenarios, opened: [OpenedContext] = []) {
        self.scenarios = scenarios
        self.opened = opened
    }

    // MARK: - Scenarios

    func scenario(id: String) -> MockScenario? {
        scenarios.first { $0.id == id }
    }

    /// The session for `scenario`, kept so its run survives switching away and back.
    func session(for scenario: MockScenario) -> ScenarioSession {
        if let session = sessions[scenario.id] {
            return session
        }
        let session = ScenarioSession(scenario: scenario)
        sessions[scenario.id] = session
        return session
    }

    // MARK: - Opened files

    func opened(id: UUID) -> OpenedContext? {
        opened.first { $0.id == id }
    }

    /// Opens each file as a conversation, returning the ids of those that opened. Files that fail are named in
    /// `openError`.
    @discardableResult
    func open(_ urls: [URL]) -> [UUID] {
        var failures: [String] = []
        var ids: [UUID] = []
        for url in urls {
            let isScoped = url.startAccessingSecurityScopedResource()
            defer {
                if isScoped { url.stopAccessingSecurityScopedResource() }
            }
            do {
                let context = try OpenedContext.decode(Data(contentsOf: url))
                let document = OpenedContext(name: url.lastPathComponent, context: context)
                opened.append(document)
                ids.append(document.id)
            } catch {
                failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        openError = failures.isEmpty ? nil : failures.joined(separator: "\n")
        return ids
    }

    func close(_ id: UUID) {
        opened.removeAll { $0.id == id }
    }
}
