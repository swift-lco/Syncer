import ANSI
import Foundation
import Syncer

/// A route's hooks, nothing sent: before-hooks, then after-hooks, in the
/// route's order. `when: changed` does not apply (nothing is synced to
/// compare), so every selected hook runs.
enum HooksRunner {
    static func run(
        _ options: HooksOptions
    ) async throws {
        guard let route = try SyncerRoutes.byName(options.route) else {
            throw SyncerCLIError.unknownRoute(options.route)
        }
        try HookFlags.check(options.hooks, against: route)

        let selected = route.hooks.filter(options.hooks.includes)
        guard !selected.isEmpty else {
            print("No hooks selected on \(route.name).".ansi(.yellow))
            return
        }

        print()
        print("Hooks of \(route.name), without syncing:".ansi(.brightBlack))
        let order = Sync.Hook.Phase.allCases
        for hook in order.flatMap({ phase in selected.filter { $0.phase == phase } }) {
            print("    \(HookFlags.describe(hook))")
        }
        print()

        let verbose = options.verbose
        try await Sync.execute(
            route,
            options: .init(
                output: verbose ? .verbose : .quietUntilFailure,
                hooks: options.hooks,
                transfers: false,
                onEvent: { event in
                    switch event {
                    case let .hookStarted(hook, index, total):
                        print("Hooks (\(hook.phase.rawValue)): \(index + 1)/\(total): \(hook.label)".ansi(.brightBlack))
                    case let .hookFinished(hook, result):
                        if case .exited(let code) = result.status, code != 0 {
                            if !verbose {
                                let out = result.stdoutText()
                                let err = result.stderrText()
                                if !out.isEmpty { print(out) }
                                if !err.isEmpty { fputs(err + "\n", stderr) }
                            }
                            print("✖ \(hook.label) (exit \(code))".ansi(.red))
                        } else {
                            print("✔︎ \(hook.label)".ansi(.green))
                        }
                    default:
                        break
                    }
                }
            )
        )
    }
}
