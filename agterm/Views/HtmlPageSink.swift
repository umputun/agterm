import Foundation
import agtermCore

/// HtmlPageSink is the model a page reports to: `AppStore` on the Mac, the page model on the phone.
@MainActor
protocol HtmlPageSink: AnyObject {
    /// pageShown is true while page `id` still sits in a slot.
    func pageShown(_ id: UUID) -> Bool
    /// closePageOnRequest closes page `id` for its own `window.close()`; false while the close cannot run yet, which the
    /// page asks again on its next update.
    func closePageOnRequest(_ id: UUID) -> Bool
    func setHtmlLoadState(_ id: UUID, state: HtmlLoadState, error: String?)
    func setHtmlPage(_ id: UUID, _ info: HtmlPageInfo?)
    @discardableResult func setTextSearch(_ id: UUID, query: String) -> Int?
    func setTextSearchReport(_ id: UUID, revision: Int, query: String, matches: Int, current: Int)
    func setTextChangesReport(_ id: UUID, changes: TextChanges?)
    func setTextFilesReport(_ id: UUID, files: TextFiles?)
    func setTextWrap(_ id: UUID, wrapped: Bool)
    func setTextExpand(_ id: UUID, expanded: Bool)
    func setTextLogFollowing(_ id: UUID, following: Bool)
    func setTextLogReport(_ id: UUID, _ report: TextLogReport)
}
