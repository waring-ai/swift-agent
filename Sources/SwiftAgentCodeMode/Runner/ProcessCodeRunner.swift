#if os(macOS)
import Foundation

/// Runs each script in a fresh `swift-agent-ocaml <toplevel.js>` process, which the engine kills at the script's
/// deadline, when its memory passes the limit, or when the turn is cancelled.
public struct ProcessCodeRunner: CodeScriptRunner {
    /// The name of the runner executable the package builds.
    public static let executableName = "swift-agent-ocaml"

    public let executable: URL
    public let toplevel: URL

    public init(executable: URL, toplevel: URL) {
        self.executable = executable
        self.toplevel = toplevel
    }

    /// The runner built with this package and the toplevel bundled with it, or nil when the executable isn't found.
    ///
    /// It is looked for beside the app's executable, in `Contents/Library/Helpers` and `Contents/MacOS` of the main
    /// bundle, and in the products directory SwiftPM builds into, which is where command-line tools and tests find it.
    public static func bundled() -> ProcessCodeRunner? {
        guard let toplevel = CodeModeResources.toplevel else {
            return nil
        }
        let fileManager = FileManager.default
        for directory in searchDirectories() {
            let candidate = directory.appendingPathComponent(executableName)
            if fileManager.isExecutableFile(atPath: candidate.path) {
                return ProcessCodeRunner(executable: candidate, toplevel: toplevel)
            }
        }
        return nil
    }

    public func start() async throws -> any CodeRunnerConnection {
        try CodeRunnerProcess(executable: executable.path, arguments: [toplevel.path])
    }

    // MARK: - Helpers

    private static func searchDirectories() -> [URL] {
        var directories: [URL] = []
        if let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() {
            directories.append(executable.deletingLastPathComponent())
        }
        let contents = Bundle.main.bundleURL.appendingPathComponent("Contents")
        directories.append(contents.appendingPathComponent("Library/Helpers"))
        directories.append(contents.appendingPathComponent("MacOS"))
        if let resources = CodeModeResources.bundleURL {
            // SwiftPM writes executables beside the resource bundles; test bundles sit a few levels inside it.
            var directory = resources
            for _ in 0..<4 {
                directory.deleteLastPathComponent()
                directories.append(directory)
            }
        }
        return directories
    }
}
#endif
