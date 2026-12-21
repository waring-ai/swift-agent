import Foundation

/// The files the package bundles for Code Mode.
enum CodeModeResources {
    /// The OCaml toplevel compiled to JavaScript, which the runner loads. See CodeMode/README.md.
    static var toplevel: URL? {
        Bundle.module.url(forResource: "toplevel", withExtension: "js")
    }

    static var bundleURL: URL? {
        Bundle.module.bundleURL
    }
}
