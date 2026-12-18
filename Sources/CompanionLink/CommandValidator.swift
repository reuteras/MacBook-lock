import Foundation

/// What the Mac does with a `LockCommand` record (companion spec §8.3).
public enum CommandVerdict: Equatable, Sendable {
    /// Lock the Mac now, like the menu's Lock Now, then delete the record and report the
    /// result of the lock check.
    case lock
    /// Do not lock. Delete the record and report this result in `last_command_result`.
    case refuse(CommandResult)
    /// Already handled: do not lock and do not report again, but delete the record.
    case duplicate
    /// Meant for another Mac: leave the record alone.
    case notMine

    /// Whether the Mac deletes the record after this verdict.
    public var deletesRecord: Bool {
        switch self {
        case .lock, .refuse, .duplicate: true
        case .notMine: false
        }
    }
}

/// Mac side: validates lock requests from the companion (§8.3). Pure logic: the caller passes
/// the decoded record, its record name and the server's creation date, and locks only on
/// ``CommandVerdict/lock``.
///
/// Checks, in the spec's order:
/// 1. the record targets this Mac, else ignored and kept (another Mac, possibly running a newer
///    version, handles it);
/// 2. not handled before (the last ``rememberedIDs`` IDs are kept), else a duplicate, so a
///    re-delivered command never overwrites the result already reported for it;
/// 3. a schema this code knows, else `rejected`;
/// 4. created at most ``maxAge`` ago and at most ``maxFutureSkew`` in the future, else `expired`
///    (so a request queued while the Mac slept cannot lock it hours later);
/// 5. no remote lock in the last ``minimumInterval``, else `rate_limited`.
public struct CommandValidator: Sendable {
    public static let maxAge: TimeInterval = 60
    public static let maxFutureSkew: TimeInterval = 30
    public static let minimumInterval: TimeInterval = 10
    public static let rememberedIDs = 100

    public let macID: String
    private var handled: [String] = []
    private var lastLock: Date?

    public init(macID: String) {
        self.macID = macID
    }

    /// Decides what to do with one command and records it as handled. `createdAt` is the
    /// CloudKit server's `creationDate` of the record, not the companion's `issued_at`.
    public mutating func evaluate(
        _ command: LockCommandRecord,
        id: String,
        createdAt: Date,
        now: Date
    ) -> CommandVerdict {
        guard command.macID == macID else { return .notMine }
        guard !handled.contains(id) else { return .duplicate }
        guard CompanionSchema.isSupported(command.schema) else { return remember(id, .refuse(.rejected)) }

        let age = now.timeIntervalSince(createdAt)
        guard age <= Self.maxAge, -age <= Self.maxFutureSkew else { return remember(id, .refuse(.expired)) }

        if let lastLock, now.timeIntervalSince(lastLock) < Self.minimumInterval {
            return remember(id, .refuse(.rateLimited))
        }
        lastLock = now
        return remember(id, .lock)
    }

    /// Whether this command ID was already handled.
    public func hasHandled(_ id: String) -> Bool {
        handled.contains(id)
    }

    private mutating func remember(_ id: String, _ verdict: CommandVerdict) -> CommandVerdict {
        handled.append(id)
        if handled.count > Self.rememberedIDs { handled.removeFirst(handled.count - Self.rememberedIDs) }
        return verdict
    }
}
