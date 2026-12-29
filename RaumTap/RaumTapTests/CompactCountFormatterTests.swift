import Testing
import Foundation
@testable import RaumTap

/// Tests for compact diagnostic counter formatting (display only;
/// underlying counter values remain exact).
struct CompactCountFormatterTests {

    @Test func smallValuesStayExact() {
        #expect(CompactCountFormatter.string(for: 0) == "0")
        #expect(CompactCountFormatter.string(for: 500) == "500")
        #expect(CompactCountFormatter.string(for: 9_999) == "9,999")
    }

    @Test func thousandsUseKSuffix() {
        #expect(CompactCountFormatter.string(for: 10_000) == "10k")
        #expect(CompactCountFormatter.string(for: 10_568) == "10.6k")
        #expect(CompactCountFormatter.string(for: 999_949) == "999.9k")
    }

    @Test func roundingPromotesToNextUnit() {
        #expect(CompactCountFormatter.string(for: 999_999) == "1M")
        #expect(CompactCountFormatter.string(for: 999_999_999) == "1B")
    }

    @Test func millionsUseMSuffix() {
        #expect(CompactCountFormatter.string(for: 1_000_000) == "1M")
        #expect(CompactCountFormatter.string(for: 1_234_567) == "1.2M")
    }

    @Test func billionsUseBSuffix() {
        #expect(CompactCountFormatter.string(for: 1_000_000_000) == "1B")
        #expect(CompactCountFormatter.string(for: 2_500_000_000) == "2.5B")
    }
}
