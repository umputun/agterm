import Foundation
import Testing
@testable import agtermCore

struct KeybindTests {
    @Test func chordKeyKeepsTheProducedCharacterOnAnASCIICapableLayout() {
        #expect(chordKey(forKeyCode: 31, produced: "o", layoutIsASCIICapable: true) == "o")
        #expect(chordKey(forKeyCode: 8, produced: "j", layoutIsASCIICapable: true) == "j",
                "Dvorak keeps its own letter positions")
        #expect(chordKey(forKeyCode: 44, produced: "/", layoutIsASCIICapable: true) == "/")
        #expect(chordKey(forKeyCode: 0, produced: "A", layoutIsASCIICapable: true) == "a",
                "the base key is always lowercased")
        #expect(chordKey(forKeyCode: 19, produced: "é", layoutIsASCIICapable: true) == "é",
                "a Latin layout binds what it types, so French cmd+é still fires")
    }

    @Test func chordKeyResolvesAnyNonASCIILayoutByPhysicalPosition() {
        #expect(chordKey(forKeyCode: 31, produced: "щ", layoutIsASCIICapable: false) == "o")
        #expect(chordKey(forKeyCode: 17, produced: "е", layoutIsASCIICapable: false) == "t")
        #expect(chordKey(forKeyCode: 6, produced: "я", layoutIsASCIICapable: false) == "z")
        // Greek types ';' on Q and Hebrew types '/' there, so keeping the produced character leaves a letter
        // chord dead on exactly the layouts this serves.
        #expect(chordKey(forKeyCode: 12, produced: ";", layoutIsASCIICapable: false) == "q", "Greek Q")
        #expect(chordKey(forKeyCode: 12, produced: "/", layoutIsASCIICapable: false) == "q", "Hebrew Q")
        #expect(chordKey(forKeyCode: 13, produced: "'", layoutIsASCIICapable: false) == "w", "Hebrew-PC W")
        // the standard Russian layout re-homes punctuation: '/' types '.'.
        #expect(chordKey(forKeyCode: 44, produced: ".", layoutIsASCIICapable: false) == "/")
    }
}
