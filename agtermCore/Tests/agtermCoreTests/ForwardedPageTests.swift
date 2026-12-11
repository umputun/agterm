import Foundation
import Testing
@testable import agtermCore

struct ForwardedPageTests {
    @Test(arguments: ["https://example.com/", "file:///tmp/x.html", "http://10.0.0.1:8080/", "not a url"])
    func aPageOffTheLoopbackIsNotForwarded(_ text: String) {
        #expect(ForwardedPage(text) == nil)
    }
}
