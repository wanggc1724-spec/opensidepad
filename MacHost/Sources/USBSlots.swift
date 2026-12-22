/// Which display each USB tablet gets: 0 is the main one, 1 and 2 the extras.
struct USBSlots {
    /// `adb devices` drops a tablet for a moment now and then; its display
    /// must survive that.
    private static let missedPollsAllowed = 2

    private(set) var slots: [String: Int] = [:]
    private var missedPolls: [String: Int] = [:]

    /// Tablets keep their display while plugged in. Tablets beyond
    /// `displayCount` share the first one, as they do with a single display.
    /// `firstSlot` is 1 while the main display takes Wi-Fi.
    mutating func update(devices: [String], firstSlot: Int = 0, displayCount: Int) {
        for serial in slots.keys {
            missedPolls[serial] = devices.contains(serial) ? 0 : missedPolls[serial, default: 0] + 1
        }
        let absent = slots.keys.filter { !devices.contains($0) && missedPolls[$0, default: 0] <= Self.missedPollsAllowed }
        let known = absent.sorted() + devices

        var next: [String: Int] = [:]
        for serial in known {
            if let slot = slots[serial], slot >= firstSlot, slot < displayCount, !next.values.contains(slot) { next[serial] = slot }
        }
        for serial in known where next[serial] == nil {
            next[serial] = (firstSlot..<max(firstSlot, displayCount)).first { !next.values.contains($0) } ?? firstSlot
        }
        slots = next
        missedPolls = missedPolls.filter { next[$0.key] != nil }
    }
}
