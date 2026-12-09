import Frame
import Syncer

/// The `Syncer` Frame module: what `import Syncer;` makes nameable in a routes file.
///
///     import Syncer;
///
///     let routes: Routes = .{
///         .include = ["@service/conf.d/syncer/deploy.frame"],
///         .excludes = [".DS_Store"],
///         .entries = [
///             .{ .name = "site", .aliases = ["web"], .deletes_extraneous = true, .batches = [
///                 .{
///                     .sources = [ .{ .partition = "websites", .path = "example-site" } ],
///                     .destinations = [ .{ .host = "web-host", .directory = "/var/www/" } ],
///                     .requires_sudo = true,
///                     .chown = "www-data:www-data",
///                     .excludes = [".git/"],
///                 },
///             ], .hooks = [
///                 .{ .host = "web-host", .command = "systemctl reload nginx", .requires_sudo = true },
///             ] },
///         ],
///     };
///
/// A source is a path (`"/srv/data"`, `"~/notes"`) or a partition key with an
/// optional path inside it. `include` adds the routes of other files; a path
/// starting with `@key/` is inside that partition key, a relative path is next
/// to the including file. A file holding only `include` stands in for another.
/// `excludes` on `Routes` applies to every batch in the file and in the files
/// it includes, before the batch's own excludes.
public enum SyncerFrame {
    public static let module = Frame.Module("Syncer", types: [
        .decodable(Routes.self, named: "Routes"),
        .decodable(Route.self, named: "Route"),
        .decodable(Batch.self, named: "Batch"),
        .decodable(Source.self, named: "Source"),
        .decodable(Destination.self, named: "Destination"),
        .decodable(Hook.self, named: "Hook"),
        .decodable(HookDefaults.self, named: "HookDefaults"),
        .decodable(Phase.self, named: "Phase"),
        .decodable(When.self, named: "When"),
    ])

    public static let environment = Frame.Environment([module])

    public struct Routes: Sendable, Hashable, Decodable {
        public let include: [String]?
        /// Excluded from every batch in this file and in the files it includes.
        public let excludes: [String]?
        public let entries: [Route]?
    }

    public struct Route: Sendable, Hashable, Decodable {
        public let name: String
        public let aliases: [String]?
        public let deletes_extraneous: Bool?
        public let batches: [Batch]
        /// What every hook of the route has unless it says otherwise.
        public let hook_defaults: HookDefaults?
        public let hooks: [Hook]?
    }

    /// A route's hook settings, overridden per hook:
    ///
    ///     .hook_defaults = .{ .when = .changed, .shell = "bash" },
    ///     .hooks = [
    ///         .{ .name = "reload-web", .host = "web-host", .command = "nginx -s reload" },
    ///     ]
    ///
    /// No host, command, script or name: those are what a hook is.
    public struct HookDefaults: Sendable, Hashable, Decodable {
        public let phase: Phase?
        public let when: When?
        public let cwd: String?
        public let requires_sudo: Bool?
        public let shell: String?
        public let shell_options: [String]?
    }

    public struct Batch: Sendable, Hashable, Decodable {
        public let sources: [Source]
        public let destinations: [Destination]
        public let requires_sudo: Bool?
        public let chown: String?
        public let excludes: [String]?
    }

    /// `"/srv/data"`, or `.{ .partition = "websites", .path = "example-site" }`.
    public enum Source: Sendable, Hashable, Decodable {
        case path(String)
        case partition(key: String, path: String?)

        private enum CodingKeys: String, CodingKey {
            case partition
            case path
        }

        public init(
            from decoder: any Decoder
        ) throws {
            if let path = try? decoder.singleValueContainer().decode(String.self) {
                self = .path(path)
                return
            }
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self = .partition(
                key: try container.decode(String.self, forKey: .partition),
                path: try container.decodeIfPresent(String.self, forKey: .path)
            )
        }
    }

    /// No host: a local directory.
    public struct Destination: Sendable, Hashable, Decodable {
        public let host: String?
        public let directory: String
    }

    /// A route's hook. No host: on this machine. `.phase = .preflight` runs
    /// first, before the preflight and the question (a failure stops the run
    /// before the plan is shown); `.before` after the confirmation and before
    /// the first transfer (a failure sends nothing); `.after` (the default)
    /// once everything is sent.
    /// `.when = .changed` runs it only when the sync changed something for
    /// its host. Exactly one of `.command` (a shell line) and `.script` (a
    /// file on this machine, fed to the shell on stdin; a path or a
    /// partition and a path). `.name` picks it on the command line.
    ///
    ///     .{ .name = "sites-tests", .phase = .before,
    ///        .command = "sbm test", .cwd = "~/code/site/lib/Sites" }
    public struct Hook: Sendable, Hashable, Decodable {
        public let name: String?
        public let host: String?
        public let phase: Phase?
        public let when: When?
        public let command: String?
        public let script: Source?
        public let cwd: String?
        public let requires_sudo: Bool?
        public let shell: String?
        public let shell_options: [String]?
    }

    public enum Phase: String, Sendable, Hashable, Decodable {
        case preflight
        case before
        case after
    }

    public enum When: String, Sendable, Hashable, Decodable {
        case always
        case changed
    }
}
