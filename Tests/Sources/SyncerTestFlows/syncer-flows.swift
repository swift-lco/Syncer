import Errors
import Foundation
import Syncer
import TestFlows

@main
struct SyncerTestFlowsMain {
    static func main() async {
        await TestFlowCLI.run(
            suite: SyncerTestSuite.self
        )
    }
}

enum SyncerTestSuite: TestFlowRegistry {
    static let title = "Syncer"

    static let route = Sync.Route(
        name: "deploy",
        aliases: ["ship"],
        deletesExtraneous: true,
        batches: [
            .init(
                sources: ["/srv/work/service"],
                destinations: [.init(host: "server-a", directory: "/srv/deploy/")],
                requiresSudo: true,
                excludes: [".build/", ".git/", ".build/"]
            ),
        ]
    )

    static let flows: [TestFlow] = engineFlows + SyncerFrameFlows.flows + PreflightTreeFlows.flows

    static let engineFlows: [TestFlow] = [
        TestFlow("route-matching", tags: ["routes"]) {
            try Expect.true(route.matches("deploy"), "name")
            try Expect.true(route.matches("ship"), "alias")
            try Expect.false(route.matches("dep"), "no prefix matching")
            try Expect.equal(route.allNames, ["deploy", "ship"], "all names")
            return []
        },

        TestFlow("plan-remote-arguments", tags: ["plan"]) {
            let plan = Sync.plan(route)
            try Expect.equal(plan.entries.count, 1, "one source × one destination")
            let arguments = plan.commands[0].arguments

            try Expect.true(arguments.contains("rsync"), "runs rsync")
            try Expect.true(arguments.contains("--delete"), "route deletes extraneous files")
            try Expect.true(arguments.contains("/srv/work/service"), "source as given")
            try Expect.true(arguments.contains("server-a:/srv/deploy/"), "remote destination host:path")
            try Expect.equal(
                arguments.filter { $0.contains(".build/") }.count,
                1,
                "a repeated exclude is passed once"
            )
            try Expect.true(arguments.contains { $0.contains(".git/") }, "every exclude is passed")
            return [.field("command", plan.commands[0].prettyLine)]
        },

        TestFlow("plan-delete-override", tags: ["plan"]) {
            let kept = Sync.plan(route, includeDeleteOverride: false)
            try Expect.false(kept.commands[0].arguments.contains("--delete"), "override keeps extraneous files")
            return []
        },

        TestFlow("plan-local-destination", tags: ["plan"]) {
            let local = Sync.Route(
                name: "copy",
                batches: [.init(sources: ["/srv/a"], destinations: [.init(directory: "/srv/b/")])]
            )
            let arguments = Sync.plan(local).commands[0].arguments
            try Expect.true(arguments.contains("/srv/b"), "local destination path")
            try Expect.false(arguments.contains { $0.contains(":/srv/b") }, "no host prefix")
            try Expect.false(arguments.contains("--delete"), "no delete by default")
            return []
        },

        // Current behaviour, pinned: local paths go through expandingTildeInPath,
        // which drops a trailing slash, so a "contents of" source (`dir/`) syncs
        // the directory itself. Contents sources need this changed (task 04).
        TestFlow("local-paths-drop-trailing-slash", tags: ["plan", "known-behaviour"]) {
            let contents = Sync.Route(
                name: "contents",
                batches: [.init(sources: ["/srv/a/"], destinations: [.init(host: "server-a", directory: "/srv/b/")])]
            )
            let arguments = Sync.plan(contents).commands[0].arguments
            try Expect.true(arguments.contains("/srv/a"), "local source loses its trailing slash")
            try Expect.false(arguments.contains("/srv/a/"), "no contents form")
            try Expect.true(arguments.contains("server-a:/srv/b/"), "remote destination keeps it")
            return []
        },

        TestFlow("sync-error-semantics", tags: ["errors"]) {
            let failed = SyncError.commandFailed(commandLine: "rsync -a /srv/a server-a:/srv/b/", exitCode: 23)
            try Expect.equal(SyncError.errorNamespace, "sync", "namespace")
            try Expect.equal(failed.errorCode, "command_failed", "code")
            try Expect.equal(failed.errorDisposition, .permanent, "disposition")
            try Expect.equal(failed.errorPresentation.message, "rsync failed.", "message")
            try Expect.true(
                failed.errorDiagnosticFields.contains { $0.name == "command" && $0.sensitivity == .potentially_sensitive },
                "the command line is potentially sensitive"
            )
            try Expect.equal(SyncError.hookFailed(hookLine: "true", exitCode: 1).errorCode, "hook_failed", "hook code")
            try Expect.equal(SyncError.checkFailed(hookLine: "true", exitCode: 1).errorCode, "check_failed", "check code")
            return []
        },

        // ssh joins its arguments with spaces and the remote login shell splits
        // them again. Replaying that locally with `sh -c` must run the whole
        // line inside the hook's shell, in its cwd.
        TestFlow("remote-hook-survives-ssh-joining", tags: ["hooks"]) {
            let hook = Sync.Hook.remote(
                "server-a",
                "pwd && echo \"it's here\"",
                cwd: "/tmp",
                shell: "sh",
                shellOptions: ["-c"]
            )
            let arguments = Sync.hookCommand(hook).arguments
            try Expect.equal(Array(arguments.prefix(2)), ["ssh", "server-a"], "ssh, then the host")

            let output = try remoteReplay(arguments.dropFirst(2).joined(separator: " "))
            try Expect.equal(output, "/tmp\nit's here\n", "cd and the whole line ran in the hook's shell")
            return []
        },

        TestFlow("local-hook-quotes-cwd", tags: ["hooks"]) {
            let hook = Sync.Hook.local("pwd", cwd: "/tmp", shell: "sh", shellOptions: ["-c"])
            let arguments = Sync.hookCommand(hook).arguments
            try Expect.equal(arguments, ["/usr/bin/env", "sh", "-c", "cd /tmp && pwd"], "argv straight to the shell")
            return []
        },

        TestFlow("hook-context-and-script", tags: ["hooks"]) {
            let context = Sync.HookContext(route: "deploy", source: "/srv/my work")
            let local = Sync.Hook.local("echo hi", cwd: "/tmp", phase: .before, shell: "sh", shellOptions: ["-c"])
            try Expect.equal(
                Sync.hookCommand(local, context: context).arguments.last,
                "cd /tmp && export SYNCER_ROUTE=deploy SYNCER_PHASE=before SYNCER_SOURCE='/srv/my work' && echo hi",
                "context exported after the cd, quoted"
            )

            let remote = Sync.Hook(target: .remote(host: "server-a"), body: .script(path: "/x.sh"), shell: "zsh", shellOptions: ["-lc"])
            let arguments = Sync.hookCommand(remote, context: context).arguments
            try Expect.equal(Array(arguments.prefix(5)), ["ssh", "server-a", "/usr/bin/env", "zsh", "-lc"], "ssh, then the hook's shell")
            try Expect.true(arguments.last?.contains("SYNCER_HOST=server-a") ?? false, "a remote hook knows its host")
            try Expect.true(arguments.last?.hasSuffix("&& zsh -s'") ?? false, "a script is read from stdin by the hook's shell")
            try Expect.equal(remote.label, "script /x.sh", "label")
            return []
        },

        TestFlow("hook-selection", tags: ["hooks"]) {
            let tests = Sync.Hook(name: "tests", target: .local(), body: .line("t"), phase: .before)
            let reload = Sync.Hook(name: "reload", target: .remote(host: "a"), body: .line("r"))
            let anonymous = Sync.Hook(target: .local(), body: .line("n"))
            let hooks = [tests, reload, anonymous]

            func names(_ selection: Sync.HookSelection) -> [String] {
                hooks.filter(selection.includes).map { $0.name ?? "-" }
            }
            try Expect.equal(names(.all), ["tests", "reload", "-"], "all")
            try Expect.equal(names(.none), [], "none")
            try Expect.equal(names(.init(phases: [.before])), ["tests"], "one phase")
            try Expect.equal(names(.init(phases: [.after])), ["reload", "-"], "the other phase")
            try Expect.equal(names(.init(skip: ["reload"])), ["tests", "-"], "skip by name")
            try Expect.equal(names(.init(only: ["reload"])), ["reload"], "only by name; unnamed hooks out")
            try Expect.equal(names(.init(phases: [.before], only: ["reload"])), [], "phase and name both apply")
            return []
        },

        TestFlow("hook-changed", tags: ["hooks"]) {
            let remote = Sync.Hook(target: .remote(host: "moxy"), body: .line("reload"), when: .changed)
            let local = Sync.Hook(target: .local(), body: .line("notify"), when: .changed)
            let always = Sync.Hook(target: .remote(host: "box"), body: .line("reload"))

            let onlyMoxy = Sync.Changes(hosts: ["moxy"], any: true)
            let nothing = Sync.Changes()
            try Expect.true(remote.isDue(given: onlyMoxy), "its host changed")
            try Expect.false(Sync.Hook(target: .remote(host: "box"), body: .line("r"), when: .changed).isDue(given: onlyMoxy), "another host changed")
            try Expect.true(local.isDue(given: onlyMoxy), "a local hook: anything changed")
            try Expect.false(local.isDue(given: nothing), "nothing changed")
            try Expect.true(always.isDue(given: nothing), "always runs")
            try Expect.true(remote.isDue(given: nil), "unknown changes (no preflight): runs")
            return []
        },

        TestFlow("execute-hook-phases", tags: ["hooks", "execute"]) {
            let dir = try scratch()
            let route = Sync.Route(
                name: "local",
                batches: [.init(sources: ["\(dir)/src"], destinations: [.init(directory: "\(dir)/dst/")])],
                hooks: [
                    .local("mkdir -p \(dir)/src && echo one > \(dir)/src/a.txt && echo checked", phase: .before),
                    .local("cat \(dir)/dst/src/a.txt && echo $SYNCER_PHASE $SYNCER_ROUTE"),
                    Sync.Hook(target: .local(cwd: dir), body: .script(path: "\(dir)/script.sh")),
                ]
            )
            _ = try shell("printf 'echo from-script-$SYNCER_PHASE\\n' > \(dir)/script.sh")

            let results = try await Sync.execute(route, options: .init(output: .quiet))
            let outputs = results.map { $0.stdoutText() }
            try Expect.equal(outputs.first, "checked\n", "the before-hook ran first (it made the source)")
            try Expect.equal(outputs.dropLast().last, "one\nafter local\n", "the after-hook saw the sent file and its context")
            try Expect.equal(outputs.last, "from-script-after\n", "the script ran from stdin")
            _ = try shell("rm -rf \(dir)")
            return []
        },

        TestFlow("execute-before-failure-sends-nothing", tags: ["hooks", "execute"]) {
            let dir = try scratch()
            _ = try shell("mkdir -p \(dir)/src && touch \(dir)/src/a.txt")
            let route = Sync.Route(
                name: "local",
                batches: [.init(sources: ["\(dir)/src"], destinations: [.init(directory: "\(dir)/dst/")])],
                hooks: [
                    .local("exit 3", phase: .before),
                    .local("touch \(dir)/after-ran"),
                ]
            )
            var failure: SyncError?
            do {
                _ = try await Sync.execute(route, options: .init(output: .quiet))
            } catch let error as SyncError {
                failure = error
            }
            try Expect.equal(failure, .checkFailed(hookLine: "exit 3", exitCode: 3), "a before-hook failure")
            try Expect.equal(try shell("ls \(dir)"), "src\n", "nothing sent, no after-hook")
            _ = try shell("rm -rf \(dir)")
            return []
        },

        TestFlow("run-preflight-phase-first-and-once", tags: ["hooks", "execute"]) {
            let dir = try scratch()
            _ = try shell("mkdir -p \(dir)/src && touch \(dir)/src/a.txt")
            let log = "\(dir)/log"
            let route = Sync.Route(
                name: "local",
                batches: [.init(sources: ["\(dir)/src"], destinations: [.init(directory: "\(dir)/dst/")])],
                hooks: [
                    .local("echo after >> \(log)"),
                    .local("echo before >> \(log)", phase: .before),
                    .local("echo preflight >> \(log)", phase: .preflight),
                ]
            )
            let asked = Asked()
            _ = try await Sync.run(
                route,
                options: .init(mode: .gated, execution: .init(output: .quiet), preflight: .init(output: .quiet)),
                shouldRun: { _ in
                    await asked.mark(try shell("cat \(log)"))
                    return true
                }
            )
            try Expect.equal(await asked.log, "preflight\n", "only the preflight hook had run when the question came")
            try Expect.equal(try shell("cat \(log)"), "preflight\nbefore\nafter\n", "each phase once, in order")

            let failing = Sync.Route(
                name: "local",
                batches: route.batches,
                hooks: [.local("exit 4", phase: .preflight)]
            )
            var failure: SyncError?
            let reached = Asked()
            do {
                _ = try await Sync.run(failing, options: .init(mode: .gated), shouldRun: { _ in
                    await reached.mark("asked")
                    return true
                })
            } catch let error as SyncError {
                failure = error
            }
            try Expect.equal(failure, .checkFailed(hookLine: "exit 4", exitCode: 4), "a failing preflight hook stops the run")
            try Expect.equal(await reached.log, "", "before the preflight was shown")
            _ = try shell("rm -rf \(dir)")
            return []
        },

        TestFlow("execute-hooks-only", tags: ["hooks", "execute"]) {
            let dir = try scratch()
            _ = try shell("mkdir -p \(dir)/src && touch \(dir)/src/a.txt")
            let route = Sync.Route(
                name: "local",
                batches: [.init(sources: ["\(dir)/src"], destinations: [.init(directory: "\(dir)/dst/")])],
                hooks: [
                    Sync.Hook(name: "check", target: .local(), body: .line("touch \(dir)/check"), phase: .before),
                    Sync.Hook(name: "reload", target: .local(), body: .line("touch \(dir)/reload")),
                ]
            )
            _ = try await Sync.execute(route, options: .init(output: .quiet, hooks: .init(only: ["reload"]), transfers: false))
            try Expect.equal(try shell("ls \(dir)"), "reload\nsrc\n", "only the named hook ran; nothing sent")
            _ = try shell("rm -rf \(dir)")
            return []
        },
    ]

    /// What a `shouldRun` closure saw.
    actor Asked {
        var log = ""
        func mark(_ text: String) {
            log = text
        }
    }

    /// A fresh directory for one flow.
    static func scratch() throws -> String {
        let dir = NSTemporaryDirectory() + "syncer-flow-" + UUID().uuidString
        _ = try shell("mkdir -p '\(dir)'")
        return dir
    }

    /// `sh -c line`, its stdout.
    @discardableResult
    static func shell(
        _ line: String
    ) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", line]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    /// What a remote login shell does with the string ssh sends it.
    static func remoteReplay(
        _ joined: String
    ) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", joined]
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        process.waitUntilExit()
        return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    }
}
