import Testing
@testable import agtermCore

struct TitleAdmissionTests {
    @Test func aChangedTitleBetweenTwoEqualOnesQueuesAllThree() {
        var admission = TitleAdmission()
        #expect(["T", "U", "T"].map { admission.admit($0) } == [true, true, true])
    }

    @Test func theSameTitleQueuesAgainOnceTheQueueDrains() {
        var admission = TitleAdmission()
        let queued = ["T", "U"].map { admission.admit($0) }
        admission.complete()
        let whilePending = admission.admit("U")
        admission.complete()
        let afterDrain = admission.admit("U")
        #expect(queued == [true, true])
        #expect(!whilePending)
        #expect(afterDrain)
    }
}
