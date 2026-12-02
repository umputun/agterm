import Testing
@testable import agterm

struct BoxDrawingTests {
    @Test(arguments: [("─", BoxDrawing.Arms(left: 1, right: 1)), ("━", .init(left: 2, right: 2)), ("│", .init(up: 1, down: 1)),
                      ("┼", .init(up: 1, down: 1, left: 1, right: 1)), ("┌", .init(down: 1, right: 1)), ("┛", .init(up: 2, left: 2)),
                      ("├", .init(up: 1, down: 1, right: 1)), ("╴", .init(left: 1)), ("╭", .init(down: 1, right: 1, arc: true)),
                      ("╯", .init(up: 1, left: 1, arc: true))] as [(Unicode.Scalar, BoxDrawing.Arms)])
    func linesAndCornersHaveTheirArms(character: Unicode.Scalar, arms: BoxDrawing.Arms) {
        #expect(BoxDrawing.arms(character) == arms)
    }

    @Test(arguments: ["═", "┄", "a", "●"] as [Unicode.Scalar])
    func otherCharactersAreLeftToTheFont(character: Unicode.Scalar) {
        #expect(BoxDrawing.arms(character) == nil)
    }
}
