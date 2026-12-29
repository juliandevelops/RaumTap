import Foundation

/// Display-only compact formatting for large diagnostic counters.
///
/// Values below 10,000 stay exact (with grouping separator); larger values
/// are scaled with k/M/B suffixes and one decimal place. The underlying
/// counter values remain exact everywhere else (snapshot, diagnostics
/// export) — this only affects how numbers are rendered in the UI.
enum CompactCountFormatter {

    static func string(for value: UInt64) -> String {
        guard value >= 10_000 else {
            return grouped(value)
        }

        var divisor: Double = 1_000
        var suffix = "k"
        if value >= 1_000_000 {
            divisor = 1_000_000
            suffix = "M"
        }
        if value >= 1_000_000_000 {
            divisor = 1_000_000_000
            suffix = "B"
        }

        var scaledValue = Double(value) / divisor
        // Rounding can spill into the next unit (999,999 -> "1000k");
        // promote to the larger unit instead.
        if scaledValue >= 999.95, suffix != "B" {
            divisor *= 1_000
            suffix = suffix == "k" ? "M" : "B"
            scaledValue = Double(value) / divisor
        }

        var text = String(format: "%.1f", scaledValue)
        if text.hasSuffix(".0") {
            text.removeLast(2)
        }
        return text + suffix
    }

    private static func grouped(_ value: UInt64) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        // UI strings are English (project convention), so grouping follows
        // en_US regardless of the system locale.
        formatter.locale = Locale(identifier: "en_US")
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }
}
