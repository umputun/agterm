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

    @Test func survivorsMatchPidAndStartTime() {
        let snapshot = ProcessSweep.foregroundJob(of: 100, in: table)
        let later = [ProcessRecord(pid: 300, started: 11), ProcessRecord(pid: 301, started: 999)]
        #expect(ProcessSweep.survivors(of: snapshot, in: later).map(\.pid) == [300])
    }

    @Test func survivorsNeverNameLaunchd() {
        let snapshot = [ProcessRecord(pid: 1, started: 1), ProcessRecord(pid: 0, started: 0)]
        #expect(ProcessSweep.survivors(of: snapshot, in: snapshot).isEmpty)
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
}
