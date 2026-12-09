import Arguments

enum HooksCommand: ParsedArgumentCommand {
    typealias Options = HooksOptions

    static let name = "hooks"

    static func components() throws -> [CommandComponentLowerable] {
        [
            about("Run a route's hooks without syncing: all, one phase, or by name."),
            try params(Options.self),
        ]
    }

    static func run(
        _ options: HooksOptions,
        invocation: ParsedInvocation
    ) async throws {
        try await HooksRunner.run(
            options
        )
    }
}
