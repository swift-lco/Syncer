import Arguments
import Syncer

/// `syncer hooks <route>`: a route's hooks without syncing.
struct HooksOptions: Sendable, ArgumentParsed {
    typealias ArgumentPayload = Payload

    let route: String
    let hooks: Sync.HookSelection
    let verbose: Bool

    init(
        arguments: Payload
    ) throws {
        guard !arguments.route.isEmpty else {
            throw SyncerCLIError.missingRoute
        }
        route = arguments.route
        verbose = arguments.verbose
        hooks = try HookFlags.selection(
            skipAll: false,
            skipPhases: [],
            phases: arguments.phases,
            skip: arguments.skipHook,
            only: arguments.hook,
            force: true
        )
    }

    struct Payload: ArgumentGroup {
        @Arg("route", help: "Route name or alias.", default: "")
        var route: String

        @Opts("phase", take: .many, help: "Only the hooks of this phase: preflight, before, after (default all, in that order).")
        var phases: [String]

        @Opts("hook", take: .many, help: "Only these hooks (by name).")
        var hook: [String]

        @Opts("skip-hook", take: .many, help: "Leave these hooks out (by name).")
        var skipHook: [String]

        @Flag("verbose", short: "v", help: "Stream hook output live.")
        var verbose: Bool

        init() {}
    }
}
