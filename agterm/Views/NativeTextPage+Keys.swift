import AppKit

extension NativeTextPage {
    // the keys text.js takes outside its fields; a key the page has no use for goes on to the text view
    func key(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.isDisjoint(with: [.command, .control, .option]), let key = event.characters else { return false }
        // the cancel key confirms on its second press, and any other key takes the question back
        if !HtmlOverlayWebView.cancels(event) { review?.model.disarm() }
        if review?.key(key) == true { return true }
        switch key {
        case "/": focusSearch()
        case "n" where !query.isEmpty: jump(forward: true)
        case "N" where !query.isEmpty: jump(forward: false)
        case "]" where !blocks.isEmpty: moveChange(forward: true)
        case "[" where !blocks.isEmpty: moveChange(forward: false)
        case "]" where markdown && sections?.isEmpty == false: moveHeading(forward: true)
        case "[" where markdown && sections?.isEmpty == false: moveHeading(forward: false)
        case "f" where listsParts && sections?.isEmpty != true: toggleList(.parts)
        case "w" where !markdown: toggleWrap()
        case "e" where expandable: toggleExpand()
        default: return follower != nil && logKey(key)
        }
        return true
    }
}
