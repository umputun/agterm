import Foundation
import Testing
@testable import agtermCore

struct ProcessSweepTests {
    private let shell = ProcessRecord(pid: 100, started: 10, group: 100, foreground: 300)
    private var table: [ProcessRecord] {
        [
            shell,
            ProcessRecord(pid: 300, started: 11, group: 300, foreground: 300),
            ProcessRecord(pid: 301, started: 12, group: 300, foreground: 300),
            ProcessRecord(pid: 400, started: 13, group: 400, foreground: 300),
            ProcessRecord(pid: 500, started: 14, group: 500, foreground: 0),
        ]
    }

    @Test func foregroundJobIsTheTerminalsForegroundGroupOnly() {
        let job = ProcessSweep.foregroundJob(of: 100, in: table)
        #expect(Set(job.map(\.pid)) == [300, 301])
    }

    @Test func aShellAtItsPromptHasNoForegroundJob() {
        let idle = [ProcessRecord(pid: 100, started: 10, group: 100, foreground: 100),
                    ProcessRecord(pid: 400, started: 13, group: 400, foreground: 100)]
        #expect(ProcessSweep.foregroundJob(of: 100, in: idle).isEmpty)
    }

    @Test func anUnknownShellOrOneWithoutATerminalHasNoForegroundJob() {
        #expect(ProcessSweep.foregroundJob(of: 999, in: table).isEmpty)
        #expect(ProcessSweep.foregroundJob(of: 500, in: table).isEmpty)
    }

    @Test func survivorsMatchPidAndStartTime() {
        let snapshot = ProcessSweep.foregroundJob(of: 100, in: table)
        let later = [ProcessRecord(pid: 300, started: 11), ProcessRecord(pid: 301, started: 999)]
        #expect(ProcessSweep.survivors(of: snapshot, in: later).map(\.pid) == [300])
    }

    @Test func survivorsNeverNameLaunchd() {
        let snapshot = [ProcessRecord(pid: 1, started: 1), ProcessRecord(pid: 0, started: 0)]
        #expect(ProcessSweep.survivors(of: snapshot, in: snapshot).isEmpty)
    }

    @Test func aHangupCarriesTheShellBesideItsForegroundJob() {
        let hangup = ProcessSweep.hangup(of: 100, in: table)
        #expect(hangup.shell == shell)
        #expect(Set(hangup.job.map(\.pid)) == [300, 301])
        #expect(ProcessSweep.hangup(of: 999, in: table) == Hangup(shell: nil, job: []))
    }

    @Test func nothingIsResumableWhileTheShellStillRuns() {
        let hangup = ProcessSweep.hangup(of: 100, in: table)
        let stopped = [shell, ProcessRecord(pid: 300, started: 11, group: 300, stopped: true)]
        #expect(ProcessSweep.stoppedSurvivors(of: hangup, in: stopped) == nil)
    }

    @Test func onceTheShellIsGoneOnlyStoppedSurvivorsAreResumable() {
        let hangup = ProcessSweep.hangup(of: 100, in: table)
        let later = [ProcessRecord(pid: 100, started: 77, group: 100),
                     ProcessRecord(pid: 300, started: 11, group: 300, stopped: true),
                     ProcessRecord(pid: 301, started: 12, group: 300),
                     ProcessRecord(pid: 400, started: 13, group: 400, stopped: true)]
        #expect(ProcessSweep.stoppedSurvivors(of: hangup, in: later)?.map(\.pid) == [300])
        #expect(ProcessSweep.stoppedSurvivors(of: hangup, in: [ProcessRecord(pid: 300, started: 99, group: 300, stopped: true)]) == [])
    }

    @Test func theResumePassContinuesAStoppedJobOnceItsShellExits() {
        let hangup = ProcessSweep.hangup(of: 100, in: table)
        let polls = Counter()
        let continued = Recorder()
        var resume = ProcessResume(table: { [shell] in
            polls.next() < 2 ? [shell, ProcessRecord(pid: 300, started: 11, stopped: true)]
                : [ProcessRecord(pid: 300, started: 11, stopped: true)]
        }, cont: { continued.add($0) })
        resume.every = .zero

        resume.run([hangup])

        #expect(continued.pids == [300])
        #expect(polls.count == 3)
    }

    @Test func theResumePassLeavesAJobAloneWhenItCannotSeeTheShellExit() {
        let hangup = ProcessSweep.hangup(of: 100, in: table)
        let continued = Recorder()
        let stopped = ProcessRecord(pid: 300, started: 11, stopped: true)
        var outlived = ProcessResume(table: { [shell] in [shell, stopped] }, cont: { continued.add($0) })
        outlived.limit = .zero
        var unreadable = ProcessResume(table: { nil }, cont: { continued.add($0) })
        unreadable.limit = .zero

        outlived.run([hangup])
        unreadable.run([hangup])

        #expect(continued.pids.isEmpty)
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var count: Int { lock.withLock { value } }
        func next() -> Int { lock.withLock { defer { value += 1 }; return value } }
    }

    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [Int32] = []
        var pids: [Int32] { lock.withLock { stored } }
        func add(_ pid: Int32) { lock.withLock { stored.append(pid) } }
    }
}
