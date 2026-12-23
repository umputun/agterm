import agtermCore
import Darwin
import Foundation

/// ZmxDaemonForeground finds a wrapped pane's foreground process group from the kernel alone: the daemon's
/// pid from its socket, then its single pty child. No daemon has to answer, so a stalled one costs only its
/// own pane.
struct ZmxDaemonForeground {
    let foregroundPID: (String) -> pid_t?

    static func socket(directory: String) -> ZmxDaemonForeground {
        ZmxDaemonForeground { name in lookup(socketPath: directory + "/" + name) }
    }

    /// leaderPID is the pid of the pty shell of the daemon listening at `directory`/`name`, so a restart sees its new
    /// shell run without `zmx list`, which waits on every other daemon.
    static func leaderPID(directory: String, name: String) -> pid_t? {
        withDaemon(socketPath: directory + "/" + name) { ZmxDaemonLeader.leader(ofDaemon: $0, children: children(of: $0), row: row(of:)) }
    }

    /// leaders maps every agterm daemon socket in `directory` to its shell pid; a socket with no leader found is left
    /// out. An absent directory has no daemons; nil means the directory or the process list could not be read.
    static func leaders(directory: String) -> [String: pid_t]? {
        let entries: [String]
        do {
            entries = try FileManager.default.contentsOfDirectory(atPath: directory)
        } catch CocoaError.fileReadNoSuchFile {
            return [:]
        } catch {
            return nil
        }
        // each connection closes before the processes are read: one held per daemon could reach the open file limit
        let daemons = entries.filter(ZmxSupport.isDaemonName).compactMap { name in
            withDaemon(socketPath: directory + "/" + name) { $0 }.map { (name: name, pid: $0) }
        }
        guard !daemons.isEmpty else { return [:] }
        guard let children = children(ofAny: Set(daemons.map(\.pid))) else { return nil }
        return Dictionary(uniqueKeysWithValues: daemons.compactMap { daemon in
            ZmxDaemonLeader.leader(ofDaemon: daemon.pid, children: children[daemon.pid] ?? [], row: row(of:)).map { (daemon.name, $0) }
        })
    }

    /// probe reports `pane`'s daemon in `directory`: its leader, or absent when no socket exists at the pane's name.
    /// A socket left with no leader found, or a lookup that fails otherwise, is unknown.
    static func probe(directory: String, pane: UUID) -> DaemonProbe {
        let name = ZmxSupport.daemonName(for: pane)
        if let leader = leaderPID(directory: directory, name: name) {
            return ProcessTable.record(of: leader).map { DaemonProbe.running(leader: DaemonShell(pid: leader, started: $0.started)) } ?? .unknown
        }
        return access(directory + "/" + name, F_OK) != 0 && errno == ENOENT ? .absent : .unknown
    }

    private static func lookup(socketPath: String) -> pid_t? {
        withDaemon(socketPath: socketPath) { ZmxDaemonLeader.foreground(ofDaemon: $0, children: children(of: $0), row: row(of:)) }
    }

    // the kernel answers the peer pid from the listener before the daemon accepts, so a stopped daemon still resolves
    private static func withDaemon(socketPath: String, _ body: (pid_t) -> pid_t?) -> pid_t? {
        guard let fd = UnixSocket.connected(path: socketPath) else { return nil }
        defer { close(fd) }
        guard let daemon = peerPID(fd: fd) else { return nil }
        return body(daemon)
    }

    private static func peerPID(fd: Int32) -> pid_t? {
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0, uid == geteuid() else { return nil }
        var pid: pid_t = 0
        var length = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &length) == 0, pid > 0 else { return nil }
        return pid
    }

    // room for two, so a second child shows as one too many rather than being cut off
    private static func children(of pid: pid_t) -> [pid_t] {
        var pids = [pid_t](repeating: 0, count: 2)
        let count = proc_listchildpids(pid, &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return count > 0 ? Array(pids.prefix(Int(count))) : []
    }

    /// children groups the children of every pid in `parents` from one walk of the process list, nil when the kernel
    /// refuses it. `KERN_PROC_ALL` reads the same in one call but waits, with no timeout, for any process on the Mac
    /// stuck in `posix_spawn`, which would freeze the main thread.
    private static func children(ofAny parents: Set<pid_t>) -> [pid_t: [pid_t]]? {
        // a full buffer may have cut the list short, since processes start between the sizing call and the read
        var pids = [pid_t](repeating: 0, count: Int(max(proc_listallpids(nil, 0), 0)) + 256)
        var count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride)))
        while count == pids.count {
            pids = [pid_t](repeating: 0, count: pids.count * 2)
            count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride)))
        }
        guard count > 0 else { return nil }
        var children: [pid_t: [pid_t]] = [:]
        var info = proc_bsdshortinfo()
        let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
        for pid in pids.prefix(count) {
            // 1 also answers for an exited child, which `proc_listchildpids` counts too
            guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 1, &info, size) == size else { continue }
            let parent = pid_t(info.pbsi_ppid)
            if parents.contains(parent) { children[parent, default: []].append(pid) }
        }
        return children
    }

    /// row is `pid`'s record, nil once it exited.
    static func row(of pid: pid_t) -> ZmxDaemonLeader.Row? {
        var direct = proc_bsdinfo()
        let directSize = Int32(MemoryLayout<proc_bsdinfo>.size)
        if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &direct, directSize) == directSize {
            let flags = Int32(bitPattern: direct.pbi_flags)
            return ZmxDaemonLeader.Row(parent: pid_t(direct.pbi_ppid),
                                       ownsTerminal: flags & PROC_FLAG_CONTROLT != 0 && flags & PROC_FLAG_SLEADER != 0,
                                       foreground: pid_t(bitPattern: direct.e_tpgid))
        }
        // another user's process, such as a `sudo` shell, is refused there; the sysctl answers but walks every process
        guard errno == EPERM else { return nil }
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == pid
        else { return nil }
        let ownsTerminal = info.kp_proc.p_flag & P_CONTROLT != 0 && info.kp_eproc.e_flag & EPROC_SLEADER != 0
        return ZmxDaemonLeader.Row(parent: info.kp_eproc.e_ppid, ownsTerminal: ownsTerminal,
                                   foreground: info.kp_eproc.e_tpgid)
    }
}
