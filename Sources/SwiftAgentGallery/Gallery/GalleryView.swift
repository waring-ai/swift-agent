//
//  GalleryView.swift
//  SwiftAgentGallery
//
//  The gallery window: scenarios and opened files in a sidebar, the
//  selected one in the inspector, and a chat overlay over all of it.
//

import SwiftUI
import UniformTypeIdentifiers

/// The gallery's root view.
struct GalleryView: View {
    @ObservedObject var gallery: GalleryStore

    @State private var selection: GallerySelection?
    @State private var query = ""
    @State private var isOpening = false

    init(gallery: GalleryStore) {
        self.gallery = gallery
        _selection = State(initialValue: gallery.scenarios.first.map { .scenario($0.id) })
    }

    var body: some View {
        NavigationSplitView {
            GallerySidebar(gallery: gallery, selection: $selection, query: query)
                .searchable(text: $query, placement: .sidebar, prompt: "Filter scenarios")
                .navigationSplitViewColumnWidth(min: 220, ideal: 270)
        } detail: {
            detail
        }
        .agentChatOverlay(
            isPresented: $gallery.isShowingOverlayChat,
            session: gallery.overlayChat.session,
            placeholder: "Ask about the swift-parser repository",
            suggestions: ChatPlayground.suggestions
        )
        .chatToolTitles(ChatPlayground.toolTitle)
        .toolbar {
            ToolbarItem {
                Button {
                    gallery.isShowingOverlayChat.toggle()
                } label: {
                    Label("Ask Agent", systemImage: "rectangle.topthird.inset.filled")
                }
                .keyboardShortcut("k")
                .help("Chat with the demo agent over the window.")
            }
            ToolbarItem {
                Button {
                    isOpening = true
                } label: {
                    Label("Open Context…", systemImage: "folder")
                }
                .keyboardShortcut("o")
                .help("Open an AgentContext, or an array of chat messages, saved as JSON.")
            }
        }
        .fileImporter(isPresented: $isOpening, allowedContentTypes: [.json], allowsMultipleSelection: true) { result in
            open(result)
        }
        .alert("Some files couldn't be opened", isPresented: hasOpenError) {
            Button("OK") { gallery.openError = nil }
        } message: {
            Text(gallery.openError ?? "")
        }
    }

    // MARK: - Parts

    @ViewBuilder
    private var detail: some View {
        switch selection {
        case .scenario(let id):
            if let scenario = gallery.scenario(id: id) {
                ScenarioDetailView(session: gallery.session(for: scenario))
                    .id(id)
            }
        case .playground:
            ChatPlaygroundView(playground: gallery.playground)
        case .workspace:
            TeamWorkspaceView(workspace: gallery.workspace)
        case .overlay:
            ChatOverlayView(gallery: gallery)
        case .opened(let id):
            if let document = gallery.opened(id: id) {
                OpenedContextView(document: document) {
                    gallery.close(id)
                    selection = gallery.scenarios.first.map { .scenario($0.id) }
                }
                .id(id)
            }
        case nil:
            GalleryPlaceholder(
                title: "Pick a conversation",
                systemImage: "sidebar.left",
                message: "Choose a mocked scenario, or open a conversation saved as JSON."
            )
        }
    }

    // MARK: - Helpers

    private var hasOpenError: Binding<Bool> {
        Binding(get: { gallery.openError != nil }, set: { if !$0 { gallery.openError = nil } })
    }

    private func open(_ result: Result<[URL], any Error>) {
        switch result {
        case .success(let urls):
            if let first = gallery.open(urls).first {
                selection = .opened(first)
            }
        case .failure(let error):
            gallery.openError = error.localizedDescription
        }
    }
}

// MARK: - Previews

#Preview("Gallery") {
    GalleryView(gallery: GalleryStore())
        .frame(width: 1_200, height: 760)
}
