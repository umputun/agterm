import agtermCore
import Darwin
import Foundation

/// ProcessTable reads the rows of the live process table `ProcessSweep` needs.
enum ProcessTable {
    private struct Refused: Error {}

    /// read returns the named processes and their separate foreground jobs, without those already reaped, nil when
    /// the kernel refuses one. `KERN_PROC_ALL` waits, with no timeout, for any process on the Mac stuck in
    /// `posix_spawn`, which would freeze the main thread.
    static func read(_ pids: [pid_t]) -> [ProcessRecord]? {
        do {
            let named = try Set(pids).compactMap(row(of:))
            // the group a process is in itself is never its job
            let groups = Set(named.filter { $0.foreground > 1 && $0.foreground != $0.group }.map(\.foreground))
            return try named + Set(groups.flatMap(members(ofGroup:))).subtracting(pids).compactMap(row(of:))
        } catch {
            return nil
        }
    }

    /// record returns `pid`'s row, nil once it was reaped or when the kernel refuses.
    static func record(of pid: pid_t) -> ProcessRecord? {
        try? row(of: pid)
    }

    /// kinfo reads one process of any user, nil once it was reaped. It walks every process, so `proc_pidinfo`
    /// goes first where it may answer.
    static func kinfo(of pid: pid_t) throws -> kinfo_proc? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var proc = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, u_int(mib.count), &proc, &size, nil, 0) == 0 || errno == ESRCH else { throw Refused() }
        return size > 0 && proc.kp_proc.p_pid == pid ? proc : nil
    }

    private static func row(of pid: pid_t) throws -> ProcessRecord? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        // 1 also answers for an exited process its parent has not reaped, which the sysctl reports too
        if proc_pidinfo(pid, PROC_PIDTBSDINFO, 1, &info, size) == size {
            return ProcessRecord(pid: pid, started: Int64(info.pbi_start_tvsec) * 1_000_000 + Int64(info.pbi_start_tvusec),
                                 group: pid_t(info.pbi_pgid), foreground: pid_t(bitPattern: info.e_tpgid),
                                 stopped: Int32(info.pbi_status) == SSTOP)
        }
        if errno == ESRCH { return nil }
        // another user's process, such as a `sudo` one, is refused there
        guard errno == EPERM else { throw Refused() }
        guard let proc = try kinfo(of: pid) else { return nil }
        let started = proc.kp_proc.p_starttime
        return ProcessRecord(pid: pid, started: Int64(started.tv_sec) * 1_000_000 + Int64(started.tv_usec),
                             group: proc.kp_eproc.e_pgid, foreground: proc.kp_eproc.e_tpgid,
                             stopped: Int32(proc.kp_proc.p_stat) == SSTOP)
    }

    private static func members(ofGroup group: pid_t) throws -> [pid_t] {
        var pids = [pid_t](repeating: 0, count: 64)
        while true {
            errno = 0
            let count = Int(proc_listpgrppids(group, &pids, Int32(pids.count * MemoryLayout<pid_t>.stride)))
            // an empty group and a refusal both answer 0
            guard count > 0 || errno == 0 else { throw Refused() }
            // a full buffer may have cut the list short
            if count < pids.count { return Array(pids.prefix(max(count, 0))) }
            pids = [pid_t](repeating: 0, count: pids.count * 2)
        }
    }
}

/// ProcessSweeper hangs up the foreground job a killed daemon's shell leaves running, as closing a
/// terminal would have, and continues it if it is left stopped. Injected into `ZmxClient`, which has none
/// by default: a test's fake listing names pids that are real processes on the machine running it.
struct ProcessSweeper {
    var table: ([pid_t]) -> [ProcessRecord]? = ProcessTable.read
    var signal: (Int32, pid_t) -> Void = { _ = kill($1, $0) }
    /// resume runs `ProcessResume` off the caller's thread, on the live process table.
    var resume: @Sendable ([Hangup]) -> Void = { hangups in
        let pids = hangups.flatMap { ($0.job + [$0.shell].compactMap { $0 }).map(\.pid) }
        DispatchQueue.global(qos: .utility).async {
            ProcessResume(table: { ProcessTable.read(pids) }, cont: { _ = kill($0, SIGCONT) }).run(hangups)
        }
    }

    /// capture returns each shell's foreground job with the shell's row, keyed like `shells`, omitting shells
    /// without a job.
    func capture(shells: [String: pid_t]) -> [String: Hangup] {
        guard let table = table(Array(shells.values)) else { return [:] }
        return shells.mapValues { ProcessSweep.hangup(of: $0, in: table) }.filter { !$0.value.job.isEmpty }
    }

    /// foregroundJob returns one shell's foreground job, nil when the table cannot be read. A caller that
    /// must wait for the job to end cannot treat "unknown" as "none".
    func foregroundJob(of shell: pid_t) -> [ProcessRecord]? {
        table([shell]).map { ProcessSweep.foregroundJob(of: shell, in: $0) }
    }

    /// isRunning is whether any process of `job` still runs. An unreadable table counts as running: a
    /// caller waiting for the job to end must not take a failed read as its end.
    func isRunning(_ job: [ProcessRecord]) -> Bool {
        guard let table = table(job.map(\.pid)) else { return !job.isEmpty }
        return !ProcessSweep.survivors(of: job, in: table).isEmpty
    }

    func send(_ signal: Int32, to job: [ProcessRecord]) {
        guard let table = table(job.map(\.pid)) else { return }
        for record in ProcessSweep.survivors(of: job, in: table) { self.signal(signal, record.pid) }
    }

    /// hangUp sends each job SIGHUP, then `continueStopped` for all of them.
    func hangUp(_ hangups: [Hangup]) {
        for hangup in hangups { send(SIGHUP, to: hangup.job) }
        continueStopped(hangups)
    }

    /// continueStopped hands hung-up jobs to one `resume` pass.
    func continueStopped(_ hangups: [Hangup]) {
        guard !hangups.isEmpty else { return }
        resume(hangups)
    }
}
