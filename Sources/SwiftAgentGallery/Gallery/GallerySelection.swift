//
//  GallerySelection.swift
//  SwiftAgentGallery
//

import Foundation

/// What the gallery's sidebar has selected.
enum GallerySelection: Hashable {
    case playground
    case scenario(String)
    case opened(UUID)
}
