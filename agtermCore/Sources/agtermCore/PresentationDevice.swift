import Foundation
import Observation

/// PresentationDevice is what a viewer's hello says it is; it proves nothing about the key that connected. A device
/// marks the viewer as a phone, whose lead alone does not count as viewing and whose in-use report is ignored.
public enum PresentationDevice: String, Sendable {
    case iphone
    case android

    public var displayName: String {
        switch self {
        case .iphone: "iPhone"
        case .android: "Android"
        }
    }
}

/// PresentationLeadDevices names the device of the viewer leading each of a session's panes, keyed by the pane's
/// uuidString; a pane led from a Mac is left out. Always a full replacement.
public struct PresentationLeadDevices: Codable, Equatable, Sendable {
    public var panes: [String: String]

    public init(panes: [String: String] = [:]) {
        self.panes = panes
    }

    init(_ devices: [UUID: PresentationDevice]) {
        panes = Dictionary(uniqueKeysWithValues: devices.map { ($0.key.uuidString, $0.value.rawValue) })
    }

    /// devices leaves out a device this build does not know.
    public var devices: [UUID: PresentationDevice] {
        panes.reduce(into: [:]) { result, entry in
            guard let pane = UUID(uuidString: entry.key), let device = PresentationDevice(rawValue: entry.value) else { return }
            result[pane] = device
        }
    }
}

/// LeadDeviceBook is, per session this host serves, the device of the viewer leading each pane. Observed, so a cover
/// follows a lead report that arrives after the role it names.
@Observable
@MainActor
public final class LeadDeviceBook {
    public static let shared = LeadDeviceBook()

    private var sessions: [UUID: [UUID: PresentationDevice]] = [:]

    func set(_ devices: [UUID: PresentationDevice], session: UUID) {
        guard sessions[session] ?? [:] != devices else { return }
        sessions[session] = devices.isEmpty ? nil : devices
    }

    func device(session: UUID, pane: UUID) -> PresentationDevice? { sessions[session]?[pane] }
}

extension Session {
    /// leadDevice is the device of the viewer leading `pane`, nil for a Mac, for none, and while this Mac leads it.
    @MainActor
    public func leadDevice(ofPane pane: UUID?) -> PresentationDevice? {
        guard let pane, ZmxLeadBook.shared.role(pane: pane) != .leader else { return nil }
        guard let state = remotePresentation else { return LeadDeviceBook.shared.device(session: id, pane: pane) }
        // a catalog row's scratch keeps the origin's identity and is in no binding
        return state.leadDevices[state.binding.remotePane(forLocal: pane) ?? pane]
    }
}
