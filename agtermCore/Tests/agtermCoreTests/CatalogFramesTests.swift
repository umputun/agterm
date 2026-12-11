import Foundation
import Testing
@testable import agtermCore

struct CatalogFramesTests {
    @Test func anOversizedSnapshotGoesAsChunksAppliedOnlyAtTheirCommit() throws {
        let sessions = (0..<1500).map { CatalogFixture.session(name: "session \($0) " + String(repeating: "x", count: 100)) }
        let big = CatalogFixture.snapshot([CatalogWorkspace(id: UUID(), name: "w", sessions: sessions)])

        let frames = try CatalogCodec.snapshotFrames(big)
        var chunks = CatalogChunks()
        var assembled: CatalogSnapshot?
        for frame in frames {
            let line = try CatalogCodec.encode(frame)
            switch try CatalogCodec.decode(line.dropLast()) {
            case .chunk(let index, let data): try chunks.add(index: index, data: data)
            case .commit(let epoch, let rev, let count): assembled = try chunks.commit(epoch: epoch, rev: rev, chunks: count)
            default: Issue.record("unexpected frame")
            }
        }

        #expect(frames.count > 2)
        #expect(assembled == big)
    }

    @Test func anUnknownKindDecodesAsUnknown() throws {
        let line = Data(#"{"kind":"session.teleported","epoch":"e1","rev":3,"id":"x"}"#.utf8)

        #expect(try CatalogCodec.decode(line) == .unknown(kind: "session.teleported", epoch: "e1", rev: 3))
    }

    @Test func statusTimesAreAdvertisedOnlyWhenSetAndOlderVersionsDecodeWithout() throws {
        let advertised = CatalogVersions(server: "1.2.3", protocolVersion: 1, catalog: 1, statusSince: true)
        let older = Data(#"{"server":"1.0.0","protocol":1,"catalog":1}"#.utf8)

        #expect(try JSONDecoder().decode(CatalogVersions.self, from: JSONEncoder().encode(advertised)).statusSince == true)
        #expect(try JSONDecoder().decode(CatalogVersions.self, from: older).statusSince == nil)
        #expect(!String(decoding: try JSONEncoder().encode(CatalogFixture.versions), as: UTF8.self).contains("statusSince"))
    }
}
