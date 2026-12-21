#if os(macOS)
import Darwin
import Foundation

/// Starts helper processes the engine talks to over pipes.
enum ChildProcess {
    struct Spawned {
        let pid: pid_t
        /// The child's stdin, for writing.
        let input: FileHandle
        /// The child's stdout, for reading.
        let output: FileHandle
        /// The child's stderr, for reading.
        let errors: FileHandle
    }

    /// Starts `executable` leading a new process group, with only the three standard descriptors and default signal
    /// handling, so the whole group can be killed at once.
    static func spawn(
        _ executable: String,
        arguments: [String],
        environment: [String: String],
        directory: String
    ) throws -> Spawned {
        let stdin = Pipe()
        let stdout = Pipe()
        let stderr = Pipe()
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, stdin.fileHandleForReading.fileDescriptor, 0)
        posix_spawn_file_actions_adddup2(&actions, stdout.fileHandleForWriting.fileDescriptor, 1)
        posix_spawn_file_actions_adddup2(&actions, stderr.fileHandleForWriting.fileDescriptor, 2)
        posix_spawn_file_actions_addchdir_np(&actions, directory)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        let flags = POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
        posix_spawnattr_setflags(&attributes, Int16(flags))
        posix_spawnattr_setpgroup(&attributes, 0)
        var all = sigset_t()
        var none = sigset_t()
        sigfillset(&all)
        sigemptyset(&none)
        posix_spawnattr_setsigdefault(&attributes, &all)
        posix_spawnattr_setsigmask(&attributes, &none)

        let argv = ([executable] + arguments).map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        var child: pid_t = 0
        let status = posix_spawn(&child, executable, &actions, &attributes, argv, envp)
        try? stdin.fileHandleForReading.close()
        try? stdout.fileHandleForWriting.close()
        try? stderr.fileHandleForWriting.close()
        guard status == 0 else {
            try? stdin.fileHandleForWriting.close()
            try? stdout.fileHandleForReading.close()
            try? stderr.fileHandleForReading.close()
            let name = (executable as NSString).lastPathComponent
            throw CodeModeError("\(name) could not be started (\(String(cString: strerror(status)))).")
        }
        // A child that exits early must not raise SIGPIPE in the host.
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        return Spawned(
            pid: child,
            input: stdin.fileHandleForWriting,
            output: stdout.fileHandleForReading,
            errors: stderr.fileHandleForReading
        )
    }
}
#endif
