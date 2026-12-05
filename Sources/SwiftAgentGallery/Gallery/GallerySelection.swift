//
//  GallerySelection.swift
//  SwiftAgentGallery
//

import Foundation

/// What the gallery's sidebar has selected.
enum GallerySelection: Hashable {
    case scenario(String)
    case opened(UUID)
}
