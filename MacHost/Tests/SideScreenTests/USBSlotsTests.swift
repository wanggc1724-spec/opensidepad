import XCTest
@testable import SideScreen

final class ExtraDisplayPlacementTests: XCTestCase {
    private let others = [CGRect(x: 0, y: 0, width: 1728, height: 1117), CGRect(x: 1728, y: 0, width: 1920, height: 1200)]
    private let size = CGSize(width: 1920, height: 1200)

    func testNewDisplayGoesToTheRight() {
        XCTAssertEqual(VirtualDisplayManager.originForExtraDisplay(size: size, saved: nil, others: others), CGPoint(x: 3648, y: 0))
    }

    func testSavedPlaceIsUsedOnlyWhenFree() {
        let free = CGPoint(x: 0, y: -1200)
        XCTAssertEqual(VirtualDisplayManager.originForExtraDisplay(size: size, saved: free, others: others), free)
        let taken = CGPoint(x: 1728, y: 0)
        XCTAssertEqual(VirtualDisplayManager.originForExtraDisplay(size: size, saved: taken, others: others), CGPoint(x: 3648, y: 0))
    }
}

final class USBSlotsTests: XCTestCase {
    func testSingleDisplayIsSharedByEveryTablet() {
        var slots = USBSlots()
        slots.update(devices: ["a", "b"], displayCount: 1)
        XCTAssertEqual(slots.slots, ["a": 0, "b": 0])
    }

    func testRaisingTheCountGivesTheSecondTabletItsOwnDisplay() {
        var slots = USBSlots()
        slots.update(devices: ["a", "b"], displayCount: 1)
        slots.update(devices: ["a", "b"], displayCount: 2)
        XCTAssertEqual(slots.slots, ["a": 0, "b": 1])
    }

    func testTabletsBeyondTheCountShareTheMainDisplay() {
        var slots = USBSlots()
        slots.update(devices: ["a", "b", "c"], displayCount: 2)
        XCTAssertEqual(slots.slots, ["a": 0, "b": 1, "c": 0])
    }

    func testMainDisplayIsLeftToWiFi() {
        var slots = USBSlots()
        slots.update(devices: ["a", "b"], firstSlot: 1, displayCount: 3)
        XCTAssertEqual(slots.slots, ["a": 1, "b": 2])
    }

    func testTabletKeepsItsDisplayWhenTheListIsReordered() {
        var slots = USBSlots()
        slots.update(devices: ["a", "b"], displayCount: 2)
        slots.update(devices: ["b", "a"], displayCount: 2)
        XCTAssertEqual(slots.slots, ["a": 0, "b": 1])
    }

    func testShortDropoutKeepsTheDisplayAndUnpluggingFreesIt() {
        var slots = USBSlots()
        slots.update(devices: ["a", "b"], displayCount: 2)
        slots.update(devices: ["a"], displayCount: 2)
        XCTAssertEqual(slots.slots["b"], 1)
        slots.update(devices: ["a"], displayCount: 2)
        slots.update(devices: ["a"], displayCount: 2)
        XCTAssertEqual(slots.slots, ["a": 0])
        slots.update(devices: ["a", "c"], displayCount: 2)
        XCTAssertEqual(slots.slots["c"], 1)
    }
}
