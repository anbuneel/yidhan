import Foundation

/// JSON text written the way the web writes it, so an export from the phone has the same
/// bytes as one from `exportNotesToJSON` (`JSON.stringify(data, null, 2)`).
///
/// Foundation's `JSONEncoder` cannot do this: it escapes `/`, puts a space before the
/// colon when pretty-printing, and its key order is not fixed. So the export writes its
/// own text.
enum WebJSON {
    /// A string as `JSON.stringify` writes it: `"` and `\` escaped, the five short
    /// escapes (`\b \t \n \f \r`), every other control character below U+0020 as
    /// `\u00XX` in lowercase hex, and everything else as it is, in UTF-8. `/`, U+007F,
    /// U+2028 and U+2029 are not escaped. A Swift string cannot hold a lone surrogate, so
    /// the `\udXXX` case of `JSON.stringify` never arises.
    ///
    /// Only bytes below 0x80 are ever escaped, and in UTF-8 those are never part of a
    /// longer sequence, so the bytes are copied as they are. Composed and decomposed text
    /// stay exactly as stored.
    static func appendString(_ value: String, to out: inout [UInt8]) {
        out.append(0x22)
        for byte in value.utf8 {
            switch byte {
            case 0x22: out.append(contentsOf: [0x5C, 0x22])
            case 0x5C: out.append(contentsOf: [0x5C, 0x5C])
            case 0x08: out.append(contentsOf: [0x5C, 0x62])
            case 0x09: out.append(contentsOf: [0x5C, 0x74])
            case 0x0A: out.append(contentsOf: [0x5C, 0x6E])
            case 0x0C: out.append(contentsOf: [0x5C, 0x66])
            case 0x0D: out.append(contentsOf: [0x5C, 0x72])
            case 0x00..<0x20:
                out.append(contentsOf: Array("\\u00".utf8))
                out.append(hexDigit(byte >> 4))
                out.append(hexDigit(byte & 0x0F))
            default:
                out.append(byte)
            }
        }
        out.append(0x22)
    }

    static func string(_ value: String) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(value.utf8.count + 2)
        appendString(value, to: &out)
        return out
    }

    private static func hexDigit(_ value: UInt8) -> UInt8 {
        value < 10 ? 0x30 + value : 0x61 + value - 10
    }
}

/// A date as `Date.prototype.toISOString()` writes it: UTC, milliseconds, `Z`, for
/// example `2026-12-13T09:05:03.120Z`.
///
/// JavaScript dates hold whole milliseconds, and a timestamp read from the server keeps
/// only the milliseconds (`new Date("…12.123456+00:00")` is `…12.123Z`). So the date is
/// cut, not rounded, to the millisecond, after rounding away the floating-point noise
/// below a microsecond.
public enum WebTimestamp {
    public static func string(_ date: Date) -> String {
        let micros = (date.timeIntervalSince1970 * 1_000_000).rounded()
        let millis = Int64((micros / 1000).rounded(.down))
        return string(millisecondsSince1970: millis)
    }

    static func string(millisecondsSince1970 millis: Int64) -> String {
        let msPerDay: Int64 = 86_400_000
        var days = millis / msPerDay
        var rest = millis % msPerDay
        if rest < 0 {
            rest += msPerDay
            days -= 1
        }
        let (year, month, day) = civil(fromDays: days)
        let hour = rest / 3_600_000
        let minute = (rest / 60_000) % 60
        let second = (rest / 1000) % 60
        let milli = rest % 1000
        return "\(pad(year, 4))-\(pad(month, 2))-\(pad(day, 2))T\(pad(hour, 2)):\(pad(minute, 2)):\(pad(second, 2)).\(pad(milli, 3))Z"
    }

    /// Days since 1970-01-01 to a proleptic Gregorian date (Howard Hinnant's
    /// `civil_from_days`).
    private static func civil(fromDays days: Int64) -> (Int64, Int64, Int64) {
        let z = days + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
        let y = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        return (m <= 2 ? y + 1 : y, m, d)
    }

    private static func pad(_ value: Int64, _ width: Int) -> String {
        let digits = String(value)
        return digits.count >= width ? digits : String(repeating: "0", count: width - digits.count) + digits
    }
}
