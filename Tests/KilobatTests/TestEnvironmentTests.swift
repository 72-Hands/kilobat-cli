import Foundation
import Testing

@Test func defaultTestEnvironment() {
    #expect(Locale.preferredLanguages.first == "en")
    #expect(Locale.current.identifier == "en_US")
    #expect(1234.5.formatted() == "1,234.5")
    #expect(TimeZone.current.secondsFromGMT() == 0)
    #expect(Calendar.current.timeZone.secondsFromGMT() == 0)
}
