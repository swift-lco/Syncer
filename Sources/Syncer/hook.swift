import Foundation
import Interfaces
import Readers

extension Sync {
    public struct Hook: Sendable, Hashable {
        public enum Target: Sendable, Hashable {
            case local(cwd: String? = nil)
            case remote(host: String, cwd: String? = nil)
        }

        /// `preflight` runs first, before the preflight is computed and
        /// before anything is asked: a failure stops the run before the plan
        /// is shown. `before` runs after the confirmation and before the
        /// first transfer: a failure sends nothing. `after` runs once
        /// everything is sent: a failure is reported, the files stay.
        public enum Phase: String, Sendable, Hashable, CaseIterable {
            case preflight
            case before
            case after
        }

        /// One shell line, or a script file on this machine. A script is fed
        /// to `<shell> -s` on its stdin, through the hook's own shell and
        /// options, so it runs the same locally and over ssh and never has to
        /// exist on the remote host.
        public enum Body: Sendable, Hashable {
            case line(String)
            case script(path: String)
        }

        /// `changed`: only when the sync changed something for the hook's
        /// host (any destination, for a local hook). Known from the
        /// preflight; without one (`--skip-preflight`) the hook runs.
        public enum When: String, Sendable, Hashable, CaseIterable {
            case always
            case changed
        }

        /// Names a hook for `--only-hook`, `--skip-hook` and `syncer hooks
        /// --hook`; unique within its route.
        public var name: String?
        public var target: Target
        public var body: Body
        public var phase: Phase
        public var when: When
        public var requiresSudo: Bool

        public var shell: String
        public var shellOptions: [String]

        public init(
            name: String? = nil,
            target: Target,
            body: Body,
            phase: Phase = .after,
            when: When = .always,
            requiresSudo: Bool = false,
            shell: String = "sh",
            shellOptions: [String] = ["-lc"]
        ) {
            self.name = name
            self.target = target
            self.body = body
            self.phase = phase
            self.when = when
            self.requiresSudo = requiresSudo
            self.shell = shell
            self.shellOptions = shellOptions
        }

        public static func local(
            _ line: String,
            cwd: String? = nil,
            phase: Phase = .after,
            requiresSudo: Bool = false,
            shell: String = "sh",
            shellOptions: [String] = ["-lc"]
        ) -> Hook {
            .init(
                target: .local(cwd: cwd),
                body: .line(line),
                phase: phase,
                requiresSudo: requiresSudo,
                shell: shell,
                shellOptions: shellOptions
            )
        }

        public static func remote(
            _ host: String,
            _ line: String,
            cwd: String? = nil,
            phase: Phase = .after,
            requiresSudo: Bool = false,
            shell: String = "sh",
            shellOptions: [String] = ["-lc"]
        ) -> Hook {
            .init(
                target: .remote(host: host, cwd: cwd),
                body: .line(line),
                phase: phase,
                requiresSudo: requiresSudo,
                shell: shell,
                shellOptions: shellOptions
            )
        }

        /// What the hook runs, for output and errors (its name first).
        public var label: String {
            let what: String
            switch body {
            case .line(let line):
                what = line
            case .script(let path):
                what = "script \(path)"
            }
            return name.map { "\($0): \(what)" } ?? what
        }

        /// Whether this sync's changes call for it.
        public func isDue(
            given changes: Changes?
        ) -> Bool {
            guard when == .changed, let changes else {
                return true
            }
            switch target {
            case .local:
                return changes.any
            case .remote(let host, _):
                return changes.hosts.contains(host)
            }
        }

        /// Where it runs, for output.
        public var place: String {
            switch target {
            case .local:
                return "local"
            case .remote(let host, _):
                return host
            }
        }
    }

    /// Which hooks a run includes.
    public struct HookSelection: Sendable, Hashable {
        public var phases: Set<Hook.Phase>
        /// Only these names; nil for all.
        public var only: Set<String>?
        public var skip: Set<String>
        /// Run `when: changed` hooks even when nothing changed (a previous
        /// run sent the files but a hook was interrupted).
        public var force: Bool

        public init(
            phases: Set<Hook.Phase> = Set(Hook.Phase.allCases),
            only: Set<String>? = nil,
            skip: Set<String> = [],
            force: Bool = false
        ) {
            self.phases = phases
            self.only = only
            self.skip = skip
            self.force = force
        }

        public static let all = HookSelection()
        public static let none = HookSelection(phases: [])

        public func includes(
            _ hook: Hook
        ) -> Bool {
            guard phases.contains(hook.phase) else {
                return false
            }
            if let name = hook.name, skip.contains(name) {
                return false
            }
            if let only {
                return hook.name.map(only.contains) ?? false
            }
            return true
        }
    }

    /// What a sync changed, from its preflight: per remote host, and in all.
    public struct Changes: Sendable, Hashable {
        public var hosts: Set<String>
        public var any: Bool

        public init(
            hosts: Set<String> = [],
            any: Bool = false
        ) {
            self.hosts = hosts
            self.any = any
        }

        public init(
            report: Preflight.Report
        ) {
            var hosts: Set<String> = []
            var any = false
            for command in report.commands where command.summary.changed > 0 {
                any = true
                if case .remote(let host, _) = command.entry.invocation?.destination {
                    hosts.insert(host)
                }
            }
            self.init(hosts: hosts, any: any)
        }
    }

    /// What a hook knows about its run, exported before its command:
    /// `SYNCER_ROUTE`, `SYNCER_PHASE`, `SYNCER_HOST` (remote hooks) and
    /// `SYNCER_SOURCE` (the route's first source on this machine).
    public struct HookContext: Sendable, Hashable {
        public var route: String
        public var source: String?

        public init(
            route: String,
            source: String? = nil
        ) {
            self.route = route
            self.source = source
        }

        public init(
            route: Route
        ) {
            self.init(
                route: route.name,
                source: route.batches.first?.sources.first
            )
        }

        func variables(
            for hook: Hook
        ) -> [(String, String)] {
            var output = [
                ("SYNCER_ROUTE", route),
                ("SYNCER_PHASE", hook.phase.rawValue),
            ]
            if case .remote(let host, _) = hook.target {
                output.append(("SYNCER_HOST", host))
            }
            if let source {
                output.append(("SYNCER_SOURCE", source))
            }
            return output
        }
    }
}

extension Sync {
    /// A local hook runs `env <shell> <options> <line>` directly. A remote
    /// hook goes through ssh, which joins its arguments with spaces for the
    /// remote login shell to split again; every word is quoted for that shell,
    /// so the line reaches `<shell> -c` whole (cwd included). The context, if
    /// given, is exported first; a script's line is `<shell> -s` (its file
    /// arrives on stdin, `hookInput`).
    public static func hookCommand(
        _ hook: Hook,
        context: HookContext? = nil
    ) -> Command {
        var line: String
        switch hook.body {
        case .line(let text):
            line = text
        case .script:
            line = "\(shellQuoted(hook.shell)) -s"
        }
        if hook.requiresSudo {
            line = "sudo \(line)"
        }

        if let context {
            let exports = context.variables(for: hook)
                .map { "\($0.0)=\(shellQuoted($0.1))" }
                .joined(separator: " ")
            line = "export \(exports) && \(line)"
        }

        switch hook.target {
        case let .local(cwd):
            if let cwd, !cwd.isEmpty {
                line = "cd \(shellQuoted(expandingHome(cwd))) && \(line)"
            }
            return Command(arguments: ["/usr/bin/env", hook.shell] + hook.shellOptions + [line])

        case let .remote(host, cwd):
            if let cwd, !cwd.isEmpty {
                line = "cd \(remoteDirectory(cwd)) && \(line)"
            }
            let remote = ["/usr/bin/env", hook.shell] + hook.shellOptions + [line]
            return Command(arguments: ["ssh", host] + remote.map(shellQuoted))
        }
    }

    /// The script a hook feeds its shell, read when the hook runs (so an
    /// edit applies to the next sync); nil for a line.
    public static func hookInput(
        _ hook: Hook
    ) throws -> Data? {
        guard case .script(let path) = hook.body else {
            return nil
        }
        return try DataFileReader(URL(fileURLWithPath: expandingHome(path))).read().data
    }

    /// One word for a POSIX shell: single-quoted, with embedded quotes escaped.
    public static func shellQuoted(
        _ word: String
    ) -> String {
        let safe = word.allSatisfy { character in
            character.isLetter || character.isNumber || "/._-+=:,@%".contains(character)
        }
        if safe, !word.isEmpty {
            return word
        }
        return "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// `~` and `~/…` stay unquoted so the remote shell expands them.
    static func remoteDirectory(
        _ cwd: String
    ) -> String {
        if cwd == "~" {
            return "~"
        }
        if cwd.hasPrefix("~/") {
            return "~/" + shellQuoted(String(cwd.dropFirst(2)))
        }
        return shellQuoted(cwd)
    }

    static func expandingHome(
        _ path: String
    ) -> String {
        guard path == "~" || path.hasPrefix("~/") else {
            return path
        }
        return NSString(string: path).expandingTildeInPath
    }
}
