import Syncer

/// Prints what routes would run (preflight and before hooks, rsync commands, after hooks) without running anything.
enum PlanRunner {
    static func run(
        _ options: PlanOptions
    ) throws {
        let routes: [Sync.Route]
        switch options.selection {
        case .all:
            routes = try SyncerRoutes.all().sorted { $0.name < $1.name }
        case .route(let name):
            guard let selected = try SyncerRoutes.byName(name) else {
                throw SyncerCLIError.unknownRoute(name)
            }
            routes = [selected]
        }

        for route in routes {
            print("== \(route.name) aliases=\(route.aliases) delete=\(route.deletesExtraneous)")
            for phase in [Sync.Hook.Phase.preflight, .before] {
                for hook in route.hooks where hook.phase == phase {
                    print("   hook \(HookFlags.describe(hook)) shell=\(hook.shell) \(hook.shellOptions)")
                }
            }
            for command in Sync.plan(route).commands {
                print("   \(command.prettyLine)")
            }
            for hook in route.hooks where hook.phase == .after {
                print("   hook \(HookFlags.describe(hook)) shell=\(hook.shell) \(hook.shellOptions)")
            }
        }
    }
}
