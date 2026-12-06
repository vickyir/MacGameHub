import Foundation

/// Which bridge slot (the game's Player 1–4) each controller gets.
///
/// A Bluetooth pad that drops for a moment comes back to macOS as a new controller. Windows would give
/// it its player back, and so does this:
/// - when a controller leaves, its slot is held for ``holdTime``: the game sees a pad at rest, and the
///   next controller of the same kind gets the slot, so a short drop never reaches the game;
/// - when the new controller arrives before the old one leaves (a GuliKit pad did this mid-match and
///   landed in slot 1, Player 2, while PES kept waiting for Player 1), it moves into the old slot.
public struct ControllerSlots<ID: Hashable> {
    public enum Departure: Equatable {
        /// Show a pad at rest in `slot`, then call ``release(slot:token:)`` after ``holdTime``.
        case hold(slot: Int, token: Int)
        /// The controller `id`, which had just arrived, takes the slot over.
        case move(ID, from: Int, to: Int)
    }

    /// How long a slot waits for its controller to come back.
    public static var holdTime: TimeInterval { 5 }
    /// How soon after a controller arrives another of its kind may leave for it to count as a reconnect.
    public static var reconnectWindow: TimeInterval { 30 }

    private struct Entry {
        var slot: Int
        let kind: String
        let since: Date
    }

    private let count: Int
    private var entries: [ID: Entry] = [:]
    private var held: [Int: (kind: String, token: Int)] = [:]
    private var tokens = 0

    public init(count: Int = ControllerBridge.slotCount) {
        self.count = count
    }

    public func slot(of id: ID) -> Int? {
        entries[id]?.slot
    }

    /// The slot for a controller that connected: one held for its kind, else the lowest free one.
    /// Nil when every slot is taken. `kind` tells controllers apart, e.g. vendor name and category.
    public mutating func attach(_ id: ID, kind: String, at now: Date = Date()) -> Int? {
        if let slot = entries[id]?.slot { return slot }
        let taken = Set(entries.values.map(\.slot)).union(held.keys)
        guard let slot = held.filter({ $0.value.kind == kind }).keys.min()
            ?? (0..<count).first(where: { !taken.contains($0) }) else { return nil }
        held[slot] = nil
        entries[id] = Entry(slot: slot, kind: kind, since: now)
        return slot
    }

    /// What becomes of the slot of a controller that disconnected; nil if it had none.
    public mutating func detach(_ id: ID, at now: Date = Date()) -> Departure? {
        guard let gone = entries.removeValue(forKey: id) else { return nil }
        let returning = entries
            .filter { $0.value.slot > gone.slot && $0.value.kind == gone.kind
                && now.timeIntervalSince($0.value.since) < Self.reconnectWindow }
            .min { $0.value.slot < $1.value.slot }
        if let (other, entry) = returning {
            entries[other]?.slot = gone.slot
            return .move(other, from: entry.slot, to: gone.slot)
        }
        tokens += 1
        held[gone.slot] = (gone.kind, tokens)
        return .hold(slot: gone.slot, token: tokens)
    }

    /// Ends a hold nobody came back for. True when the slot should now read as disconnected.
    public mutating func release(slot: Int, token: Int) -> Bool {
        guard held[slot]?.token == token else { return false }
        held[slot] = nil
        return true
    }
}
