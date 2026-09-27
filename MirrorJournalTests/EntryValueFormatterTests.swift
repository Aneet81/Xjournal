import Foundation
import Testing
@testable import MirrorJournal

struct EntryValueFormatterTests {
    @Test func hourWheelContainsWholeAndHalfHours() {
        #expect(EntryValueFormatter.hourValues.contains("0"))
        #expect(EntryValueFormatter.hourValues.contains("1.5"))
        #expect(EntryValueFormatter.hourValues.contains("24"))
    }

    @Test func storedTimeRoundTripsToClockValue() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let day = calendar.date(from: DateComponents(year: 2026, month: 9, day: 26))!
        let parsed = EntryValueFormatter.time(from: "10:30 PM", relativeTo: day, calendar: calendar)

        #expect(calendar.component(.hour, from: parsed) == 22)
        #expect(calendar.component(.minute, from: parsed) == 30)
    }
}
