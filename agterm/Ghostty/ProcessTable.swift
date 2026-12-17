import agtermCore
import Darwin
import Foundation

/// ProcessTable is the live process table as `ProcessSweep` reads it.
enum ProcessTable {
    /// read returns every process visible to this user, nil when the kernel refuses.
    static func read() -> [ProcessRecord]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        let stride = MemoryLayout<kinfo_proc>.stride
        // the table can grow between the sizing call and the read, which answers ENOMEM
        for margin in [64, 512] {
            var size = 0
            guard sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0, size > 0 else { return nil }
            var procs = [kinfo_proc](repeating: kinfo_proc(), count: size / stride + margin)
            size = procs.count * stride
            if sysctl(&mib, u_int(mib.count), &procs, &size, nil, 0) == 0 {
                return procs.prefix(size / stride).map { record($0) }
            }
            if errno != ENOMEM { return nil }
        }
        return nil
    }

    /// record returns `pid`'s row, nil once it has exited or when the kernel refuses.
    static func record(of pid: pid_t) -> ProcessRecord? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var proc = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, u_int(mib.count), &proc, &size, nil, 0) == 0, size > 0 else { return nil }
        return record(proc)
    }

    private static func record(_ proc: kinfo_proc) -> ProcessRecord {
        let started = proc.kp_proc.p_starttime
        return ProcessRecord(pid: proc.kp_proc.p_pid, started: Int64(started.tv_sec) * 1_000_000 + Int64(started.tv_usec),
                             group: proc.kp_eproc.e_pgid, foreground: proc.kp_eproc.e_tpgid,
                             stopped: Int32(proc.kp_proc.p_stat) == SSTOP)
    }
}

/// ProcessSweeper hangs up the foreground job a killed daemon's shell leaves running, as closing a
/// terminal would have, and continues it if it is left stopped. Injected into `ZmxClient`, which has none
/// by default: a test's fake listing names pids that are real processes on the machine running it.
struct ProcessSweeper {
    /// table reads the process table, nil when it cannot be read.
    var table: () -> [ProcessRecord]? = ProcessTable.read
    var signal: (Int32, pid_t) -> Void = { _ = kill($1, $0) }
    /// resume runs `ProcessResume` off the caller's thread, on the live process table.
    var resume: @Sendable ([Hangup]) -> Void = { hangups in
        DispatchQueue.global(qos: .utility).async {
            ProcessResume(table: ProcessTable.read, cont: { _ = kill($0, SIGCONT) }).run(hangups)
        }
    }

    /// capture returns each shell's foreground job with the shell's row, keyed like `shells`, omitting shells
    /// without a job.
    func capture(shells: [String: pid_t]) -> [String: Hangup] {
        guard let table = table() else { return [:] }
        return shells.mapValues { ProcessSweep.hangup(of: $0, in: table) }.filter { !$0.value.job.isEmpty }
    }

    /// foregroundJob returns one shell's foreground job, nil when the table cannot be read. A caller that
    /// must wait for the job to end cannot treat "unknown" as "none".
    func foregroundJob(of shell: pid_t) -> [ProcessRecord]? {
        table().map { ProcessSweep.foregroundJob(of: shell, in: $0) }
    }

    /// isRunning is whether any process of `job` still runs. An unreadable table counts as running: a
    /// caller waiting for the job to end must not take a failed read as its end.
    func isRunning(_ job: [ProcessRecord]) -> Bool {
        guard let table = table() else { return !job.isEmpty }
        return !ProcessSweep.survivors(of: job, in: table).isEmpty
    }

    func send(_ signal: Int32, to job: [ProcessRecord]) {
        guard let table = table() else { return }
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
