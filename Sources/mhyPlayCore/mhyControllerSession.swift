import Combine
import Foundation
import notify

// A one-launch diagnostic, not an input channel. The game reports its own
// GameController enumeration, which can differ from the launcher's.
@MainActor
package final class mhyControllerSession: ObservableObject {
    package struct Snapshot: Equatable {
        package let initial, connected, extended, connections, disconnections, activations: Int

        // See ControllerFocus.m. Zero (no report yet) is not a report of zero devices.
        init?(_ state: UInt64) {
            guard state >> 48 == 1 else { return nil }
            func count(_ shift: Int) -> Int { Int((state >> shift) & 0xff) }
            initial = count(40)
            connected = count(32)
            extended = count(24)
            connections = count(16)
            disconnections = count(8)
            activations = count(0)
        }
    }

    let id = UUID()
    @Published package private(set) var snapshot: Snapshot?
    private var registration = NOTIFY_TOKEN_INVALID

    package init?(_ game: mhyInstalledGame) {
        guard mhyPlayTools.supports("MHYNativeControllers", in: game) else { return nil }
        let key = "mhy.controller." + id.uuidString
        let result = notify_register_dispatch(key, &registration, .main) { [weak self] token in
            var state: UInt64 = 0
            guard notify_get_state(token, &state) == NOTIFY_STATUS_OK, let value = Snapshot(state) else { return }
            self?.snapshot = value
        }
        guard result == NOTIFY_STATUS_OK else { return nil }
    }

    deinit {
        if registration != NOTIFY_TOKEN_INVALID { notify_cancel(registration) }
    }
}
