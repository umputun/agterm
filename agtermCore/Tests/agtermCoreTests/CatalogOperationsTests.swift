import Foundation
import Testing
@testable import agtermCore

@MainActor
struct CatalogOperationsTests {
    private let here = CatalogPosition(epoch: "e1", rev: 0)

    @Test(arguments: [
        (nil, CatalogPosition(epoch: "e1", rev: 3), false),
        (CatalogPosition(epoch: "e1", rev: 7), CatalogPosition(epoch: "e1", rev: 8), false),
        (CatalogPosition(epoch: "e1", rev: 7), CatalogPosition(epoch: "e1", rev: 7), true),
        (CatalogPosition(epoch: "e1", rev: 7), CatalogPosition(epoch: "e1", rev: 2), true),
        (CatalogPosition(epoch: "e2", rev: 0), CatalogPosition(epoch: "e1", rev: 9), true),
        (CatalogPosition(epoch: "e1", rev: 7), nil, true),
    ] as [(CatalogPosition?, CatalogPosition?, Bool)])
    func aDropCoversAnOperationSentAtOrBeforeIt(_ drop: CatalogPosition?, _ sent: CatalogPosition?, _ covered: Bool) {
        var table = CatalogOperationTable()
        if let drop {
            for index in 0...CatalogOperationTable.capacity {
                table.record(CatalogReceipt(opID: "op\(index)", epoch: drop.epoch, outcome: .noop), at: drop)
            }
        }

        #expect(table.mayHaveDropped(since: sent) == covered)
    }

    @Test func theTableIsSavedAndRestoredWithTheStore() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("agts-ops-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AppStore(persistence: PersistenceStore(directory: directory), paneFinalizer: nil, headless: true)
        var table = CatalogOperationTable()
        table.record(CatalogReceipt(opID: "a", epoch: "e1", outcome: .applied, rev: 3), at: here)
        store.catalogOperations = table

        #expect(store.saveChecked())
        let restored = AppStore(persistence: PersistenceStore(directory: directory), paneFinalizer: nil, headless: true)
        restored.restore(from: try PersistenceStore(directory: directory).loadChecked())

        #expect(restored.catalogOperations == table)
    }

    @Test func aMalformedTableDecodesAsNoneAndKeepsTheCatalog() throws {
        let json = #"{"version":1,"workspaces":[],"catalogOperations":{"entries":"nope"}}"#

        let snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8))

        #expect(snapshot.catalogOperations == nil)
        #expect(snapshot.workspaces.isEmpty)
    }
}
