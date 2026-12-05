//
//  GalleryApp.swift
//  SwiftAgentGallery
//
//  A gallery of mocked agent conversations, each run through the real agent
//  loop and shown in SwiftAgentUI's inspector. Run it with
//  `swift run SwiftAgentGallery`, or open Package.swift in Xcode and pick the
//  SwiftAgentGallery scheme.
//

import SwiftUI
#if os(macOS)
import AppKit
#endif

@main
struct GalleryApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor(GalleryAppDelegate.self) private var appDelegate
    #endif
    @StateObject private var gallery = GalleryStore()

    var body: some Scene {
        WindowGroup("SwiftAgent Gallery") {
            GalleryView(gallery: gallery)
                .frame(minWidth: 1_100, minHeight: 720)
        }
    }
}

#if os(macOS)
/// Makes the app a regular, frontmost app when launched with `swift run`, which starts executables as background
/// processes without a Dock icon or key window.
final class GalleryAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}
#endif
