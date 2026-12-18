/// paletteSearchKeys gives one built-in palette row's search keys: the title plus the subtitle, which
/// carries the workspace and detail a user searches by. Caller-supplied pickers rank through `pickRank`
/// and never match a subtitle; `callerSupplied` keeps the label-only keys for existing callers.
public func paletteSearchKeys(title: String, subtitle: String?, callerSupplied: Bool) -> [String] {
    guard !callerSupplied, let subtitle else { return [title] }
    return [title, subtitle]
}
