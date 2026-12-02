import NIOSSH
import Testing
@testable import agterm

struct LinkErrorTests {
    @Test(arguments: [
        ("ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDi64xUmB37omr1+aoxAbe3niGV/01JJ3cES96CAQzjr",
         "SHA256:mrqxmemH9fagdeT6pVMzakhZcCKSLodUU48BBpgiDFo"),
        ("ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBJVIv9oxuz3QEdW1hb"
         + "IlAAEyX0XsPpELfytlBDLKguDMesHnjTlSmU5D0Wlp2ZBcI01S7nSCTzJBCbDbtRhCQ3U=",
         "SHA256:21g4qNaMOsnBwZTPmfxbm2+URZ4NiNIOzj83qHgeih0"),
        ("ecdsa-sha2-nistp384 AAAAE2VjZHNhLXNoYTItbmlzdHAzODQAAAAIbmlzdHAzODQAAABhBLLca4VlH2i3T7cGVAK4FqUba5jlVZq5z4pwKJ91"
         + "bvpiwNnD3qKdoTymiD5NPoO+9uSSvkqEDQCKZwChcUgf3g+kWJhYLJp/hkRVTPq0sr0bvoG9MNV1Y16ethovqW+uCA==",
         "SHA256:+CoQXgqHmVYH2iUxjegMCJkURmyl9NIWQX4vUhqnAck"),
        ("ecdsa-sha2-nistp521 AAAAE2VjZHNhLXNoYTItbmlzdHA1MjEAAAAIbmlzdHA1MjEAAACFBADfBX7K99Ri16GsAx8yX76Vhmq7io0AHosWim7sxqv+1S0rVydnZvxkxL3NDu4x"
         + "ig3h07cBway3Jz2hWrT+cb48UQDEyWB0EmHErqQCBm3gfpbS/xdptT3XVIBr/5yzliXADJmDi5/fcs/zEbnSr5tzX6VsdcSZVbW2CsOLKL7Fye7xOA==",
         "SHA256:R+bCzSxaQ6NwdEk9sJXuHFAtA/DRVgdcTJoUv8d74CE"),
    ])
    func everyHostKeyTypeTheHostIssuesCodesForParsesWithSshKeygensFingerprint(line: String, fingerprint: String) throws {
        #expect(HostKeyFingerprint.sha256(try NIOSSHPublicKey(openSSHPublicKey: line)) == fingerprint)
    }

    @Test(arguments: [LinkError.hostKeyChanged(presented: "x"), .hostKeyNotInCode(presented: "x"), .keyRefused, .presenceNeeded])
    func endsOnlyTheUserCanFixWaitForThem(error: LinkError) {
        #expect(error.waitsForUser)
    }

    @Test(arguments: [LinkError.timedOut("connect"), .refused("exec"), .channelLimit(.oneShot), .overflow, .closed("x")])
    func otherEndsAreDialedAgain(error: LinkError) {
        #expect(!error.waitsForUser)
    }
}
