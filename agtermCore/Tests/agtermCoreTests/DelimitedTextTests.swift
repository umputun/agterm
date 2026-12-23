import Testing
@testable import agtermCore

struct DelimitedTextTests {
    private static let bold = "\u{1B}[1m", plain = "\u{1B}[0m"

    @Test(arguments: [
        ("id,name,note\r\n1,\"Smith, J\",\"said \"\"hi\"\"\"\r\n22,\"two\nlines\",x\n",
         ["id  name       note", "1   Smith, J   said \"hi\"", "22  two↵lines  x", ""], [0, 1, 2, 2, 3]),
        ("\u{FEFF}\"a\",b\n# a comment, alone\n\n1,,3", ["a            b", "# a comment   alone", "", "1              3"], [0, 1, 2, 3, 4]),
        ("a,b\n1,\"open\n2,\"Smith, J\"\n3,4", ["a  b", "1  \"open", "2  Smith, J", "3  4"], [0, 1, 2, 3, 4]),
        ("a;b\n\"1;5\";2,50", ["a    b", "1;5  2,50"], [0, 1, 2]),
        ("\"a;b\"\"\n1,5;2,50", ["\"a   b\"\"", "1,5  2,50"], [0, 1, 2]),
        ("\"Last, First\";\"Qty, pcs\"\nx;1,5", ["Last, First  Qty, pcs", "x            1,5"], [0, 1, 2]),
        ("id,\"size (S; M; L)\"\n1,S", ["id  size (S; M; L)", "1   S"], [0, 1, 2]),
        ("a,b,c\nחיפה,נצרת,1", ["a     b     c", "חיפה\u{200E}  נצרת\u{200E}  1"], [0, 1, 2]),
        ("a,b,c\n\u{202E}1,\"\u{2067}2…\",3", ["a  b   c", "1  2…  3"], [0, 1, 2]),
    ]) func cellsLandInTheirColumns(text: String, rows: [String], starts: [Int]) {
        let laid = DelimitedText.format(text, tabs: false, budget: .max)

        #expect(laid.text == ([Self.bold + rows[0] + Self.plain] + rows.dropFirst()).joined(separator: "\n"))
        #expect(laid.starts == starts)
    }

    @Test func rowsPastTheBudgetStayAsWritten() {
        let text = "a,b\n" + String(repeating: "x", count: 60) + ",1\ny,\"2\n3\"\nz,4"

        let laid = DelimitedText.format(text, tabs: false, budget: text.utf8.count + 80)

        #expect(laid.text.utf8.count <= text.utf8.count + 80)
        #expect(laid.text.hasSuffix("\ny,\"2\n3\"\nz,4"))
        #expect(laid.starts == [0, 1, 2, 3, 4, 5])
    }
}
