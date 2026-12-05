//
//  GallerySelection.swift
//  SwiftAgentGallery
//

import Foundation

/// What the gallery's sidebar has selected.
enum GallerySelection: Hashable {
    case playground
    case workspace
    case overlay
    case scenario(String)
    case opened(UUID)
}
