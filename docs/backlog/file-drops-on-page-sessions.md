---
worth: maybe
where: agtermCore/Sources/agtermCore/ControlDispatcher+Companions.swift:pageRowOptions
added: 2026-12-22
---
# page sessions and page companions refuse --file-drops

`--file-drops` lets a loopback `--url` overlay take dropped files with their contents. `--companion` and `--page`
refuse it, because the overlay was all Task Center needed. Supporting them means keeping the option in `PageSnapshot`,
so a restored page takes drops again, and passing it through `HtmlOverlay.init(pageRow:)`. A page row at a loopback
address is refused on a remote host today, so only local rows would gain it.
