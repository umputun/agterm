import Foundation

/// ProcessRecord is one row of the process table, identified by pid plus start time so a recycled pid
/// is not mistaken for the process that held it.
public struct ProcessRecord: Equatable, Hashable, Sendable {
    public let pid: Int32
    /// started is the start time, compared only for identity: microseconds since the epoch on macOS, clock ticks
    /// since boot on Linux.
    public let started: Int64
    public let group: Int32
    /// foreground is the foreground process group of the process's terminal, 0 without one.
    public let foreground: Int32
    /// stopped is whether job control stopped the process.
    public let stopped: Bool

    public init(pid: Int32, started: Int64, group: Int32 = 0, foreground: Int32 = 0, stopped: Bool = false) {
        self.pid = pid
        self.started = started
        self.group = group
        self.foreground = foreground
        self.stopped = stopped
    }
}

/// Hangup is a pane shell's foreground job read before a kill, with the shell's own row: the job can only be
/// resumed once that shell, matched on pid and start time, has exited.
public struct Hangup: Equatable, Sendable {
    /// shell is nil when the shell was not in the table, and the job is then empty.
    public let shell: ProcessRecord?
    public let job: [ProcessRecord]

    public init(shell: ProcessRecord?, job: [ProcessRecord]) {
        self.shell = shell
        self.job = job
    }
}

/// ProcessResume continues hung-up jobs that are left stopped once their shell has exited. A stopped
/// process that catches SIGHUP keeps it pending until continued, so it never exits on its own. The shell's
/// exit orphans the job's process group and revokes its terminal, after which the kernel discards terminal
/// stops: a job still running then cannot be stopped by its terminal, and one already stopped needs this
/// SIGCONT.
public struct ProcessResume: Sendable {
    let table: @Sendable () -> [ProcessRecord]?
    let cont: @Sendable (Int32) -> Void
    /// limit bounds the wait for the shells; zmx kills a shell that ignores its hangup within half a second.
    var limit: Duration = .seconds(3)
    var every: Duration = .milliseconds(50)

    public init(table: @escaping @Sendable () -> [ProcessRecord]?, cont: @escaping @Sendable (Int32) -> Void) {
        self.table = table
        self.cont = cont
    }

    /// run blocks until every hangup's shell is gone or `limit` passes. A job whose shell outlives the limit is
    /// left alone, and so is everything while the table cannot be read.
    public func run(_ hangups: [Hangup]) {
        let clock = ContinuousClock()
        let deadline = clock.now + limit
        var pending = hangups.filter { !$0.job.isEmpty }
        while !pending.isEmpty {
            if let table = table() {
                pending = pending.filter { hangup in
                    guard let stopped = ProcessSweep.stoppedSurvivors(of: hangup, in: table) else { return true }
                    for record in stopped { cont(record.pid) }
                    return false
                }
            }
            guard !pending.isEmpty, clock.now < deadline else { return }
            Thread.sleep(forTimeInterval: Double(every.components.seconds) + Double(every.components.attoseconds) / 1e18)
        }
    }
}

/// ProcessSweep selects the one thing a killed pane shell leaves running that a closed terminal would
/// have ended: its foreground job. `zmx kill` signals the shell's own process group, and a pane's
/// creation command runs in a group of its own. Background and disowned jobs are never selected.
public enum ProcessSweep {
    /// foregroundJob returns the members of the terminal's foreground group when `shell` is not in it.
    public static func foregroundJob(of shell: Int32, in table: [ProcessRecord]) -> [ProcessRecord] {
        guard let leader = table.first(where: { $0.pid == shell }), leader.foreground > 1,
              leader.foreground != leader.group else { return [] }
        return table.filter { $0.group == leader.foreground && $0.pid != shell }
    }

    /// hangup is `foregroundJob` together with the shell's row.
    public static func hangup(of shell: Int32, in table: [ProcessRecord]) -> Hangup {
        Hangup(shell: table.first { $0.pid == shell }, job: foregroundJob(of: shell, in: table))
    }

    /// stoppedSurvivors returns the job's members `table` shows stopped, nil while the hangup's shell still runs.
    static func stoppedSurvivors(of hangup: Hangup, in table: [ProcessRecord]) -> [ProcessRecord]? {
        if let shell = hangup.shell, !survivors(of: [shell], in: table).isEmpty { return nil }
        let job = Set(hangup.job.map { Identity(pid: $0.pid, started: $0.started) })
        return table.filter { $0.pid > 1 && $0.stopped && job.contains(Identity(pid: $0.pid, started: $0.started)) }
    }

    /// survivors returns the snapshot entries still running in `table`, matched on pid and start time.
    public static func survivors(of snapshot: [ProcessRecord], in table: [ProcessRecord]) -> [ProcessRecord] {
        let running = Set(table.map { Identity(pid: $0.pid, started: $0.started) })
        return snapshot.filter { $0.pid > 1 && running.contains(Identity(pid: $0.pid, started: $0.started)) }
    }

    private struct Identity: Hashable {
        let pid: Int32
        let started: Int64
    }
}
