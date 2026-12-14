import Foundation
import Testing

func localizedNumber(_ text: String, locale: Locale = .current) -> String {
    let decimal = locale.decimalSeparator ?? "."
    let grouping = locale.groupingSeparator ?? ","
    return text.replacing(/\d{1,3}(?:,\d{3})+(?:\.\d+)?|\d+\.\d+/) { match in
        String(match.output).map { $0 == "," ? grouping : $0 == "." ? decimal : String($0) }.joined()
    }
}

struct LocalizedNumberTests {
    @Test func keepsUSFormatting() {
        let us = Locale(identifier: "en_US")
        #expect(localizedNumber("5,700 kbps, 2.1 Mbps, 3.0% and 1,234.5 GB.", locale: us) == "5,700 kbps, 2.1 Mbps, 3.0% and 1,234.5 GB.")
    }

    @Test func swapsSeparatorsForGermanRegion() {
        let de = Locale(identifier: "en_DE")
        #expect(localizedNumber("5,700 kbps, 2.1 Mbps, 3.0% and 1,234.5 GB.", locale: de) == "5.700 kbps, 2,1 Mbps, 3,0% and 1.234,5 GB.")
    }

    @Test func leavesWordsAndPlainIntegersAlone() {
        let de = Locale(identifier: "en_DE")
        #expect(localizedNumber("Pause it, and 20 days. Then 8 GB.", locale: de) == "Pause it, and 20 days. Then 8 GB.")
    }
}
