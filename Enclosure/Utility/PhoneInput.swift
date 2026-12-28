import Foundation

/// Cleans what someone types or pastes into the phone number field.
/// "+91 84858 87185", "0091…" or "+994…" carry their own country code: that code picks the
/// country and is cut from the number, so the app never sends "+994+918485887185".
enum PhoneInput {
    struct Result {
        let number: String          // digits only, no country code
        let country: FlagModel?     // set when the text carried a country code
    }

    static func normalize(_ raw: String, currentCode: String, countries: [FlagModel]) -> Result {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var digits = trimmed.filter(\.isNumber)
        let hasPlus = trimmed.hasPrefix("+")
        let hasIntl = hasPlus || digits.hasPrefix("00")
        guard hasIntl else { return Result(number: digits, country: nil) }
        if !hasPlus { digits.removeFirst(2) }

        // the country picked on screen wins when its code fits (+1 is US and Canada and more)
        let current = currentCode.filter(\.isNumber)
        if !current.isEmpty, digits.hasPrefix(current) {
            return Result(number: String(digits.dropFirst(current.count)), country: nil)
        }
        // otherwise the longest code from the country list
        let match = countries
            .filter { !$0.country_c_code.isEmpty && digits.hasPrefix($0.country_c_code) }
            .max { $0.country_c_code.count < $1.country_c_code.count }
        if let match {
            return Result(number: String(digits.dropFirst(match.country_c_code.count)), country: match)
        }
        return Result(number: digits, country: nil)
    }
}
