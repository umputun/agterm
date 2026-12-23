import agtermCore
import Darwin
import Foundation
import os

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
        matched(socketPath: directory + "/" + name) { ZmxDaemonLeader.leader(ofDaemon: $0, children: children(of: $0), row: row(of:)) }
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
        let present = Set(entries.map { directory + "/" + $0 })
        owners.withLock { known in known = known.filter { !$0.key.hasPrefix(directory + "/") || present.contains($0.key) } }
        let daemons = entries.filter(ZmxSupport.isDaemonName).compactMap { name in
            owner(ofSocket: directory + "/" + name).map { (name: name, owner: $0) }
        }
        guard !daemons.isEmpty else { return [:] }
        guard let children = children(ofAny: Set(daemons.map(\.owner.pid))) else { return nil }
        return Dictionary(uniqueKeysWithValues: daemons.compactMap { name, owner in
            guard let leader = ZmxDaemonLeader.leader(ofDaemon: owner.pid, children: children[owner.pid] ?? [], row: row(of:))
            else { return nil }
            owners.withLock { $0[directory + "/" + name] = owner }
            return (name, leader)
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
        matched(socketPath: socketPath) { ZmxDaemonLeader.foreground(ofDaemon: $0, children: children(of: $0), row: row(of:)) }
    }

    /// Owner is the daemon listening at a socket, with the socket file it was found through.
    private struct Owner {
        let device: dev_t
        let inode: ino_t
        let pid: pid_t
        let started: Int64
    }

    /// owners remembers the daemon behind each socket path. A stopped daemon accepts no connection, so one per lookup
    /// fills its queue, and `zmx list` then deletes the socket of a daemon that still runs.
    private static let owners = OSAllocatedUnfairLock<[String: Owner]>(initialState: [:])

    /// matched runs `body` on the daemon behind `socketPath` and remembers that daemon once `body` finds its pty child:
    /// a creator binds the socket before it forks the daemon.
    private static func matched(socketPath: String, _ body: (pid_t) -> pid_t?) -> pid_t? {
        guard let owner = owner(ofSocket: socketPath), let found = body(owner.pid) else { return nil }
        owners.withLock { $0[socketPath] = owner }
        return found
    }

    /// owner is the remembered daemon while the socket file and the process are both the same ones, else a fresh lookup.
    private static func owner(ofSocket path: String) -> Owner? {
        guard let file = identity(ofFile: path) else {
            owners.withLock { $0[path] = nil }
            return nil
        }
        if let known = owners.withLock({ $0[path] }), known.device == file.device, known.inode == file.inode,
           ProcessTable.record(of: known.pid)?.started == known.started { return known }
        // the kernel answers the peer pid from the listener before the daemon accepts, so a stopped daemon still resolves
        guard let fd = UnixSocket.connected(path: path) else { return nil }
        defer { close(fd) }
        guard let pid = peerPID(fd: fd), let process = ProcessTable.record(of: pid), let after = identity(ofFile: path), after == file
        else { return nil }
        return Owner(device: file.device, inode: file.inode, pid: pid, started: process.started)
    }

    private static func identity(ofFile path: String) -> (device: dev_t, inode: ino_t)? {
        var info = stat()
        return stat(path, &info) == 0 ? (info.st_dev, info.st_ino) : nil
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
        guard errno == EPERM, let info = try? ProcessTable.kinfo(of: pid) else { return nil }
        let ownsTerminal = info.kp_proc.p_flag & P_CONTROLT != 0 && info.kp_eproc.e_flag & EPROC_SLEADER != 0
        return ZmxDaemonLeader.Row(parent: info.kp_eproc.e_ppid, ownsTerminal: ownsTerminal,
                                   foreground: info.kp_eproc.e_tpgid)
    }
}
