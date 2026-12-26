import Foundation

enum HTMLText {
    static let defaultExcerptLimit = 280

    static func excerpt(from raw: String?, limit: Int = defaultExcerptLimit) -> String? {
        guard let raw else { return nil }
        return clip(decodeEntities(stripTags(raw)), limit: limit)
    }

    /// Collapses whitespace and clips length without HTML tag or entity processing.
    static func plainExcerpt(from raw: String?, limit: Int = defaultExcerptLimit) -> String? {
        guard let raw else { return nil }
        return clip(raw, limit: limit)
    }

    private static func clip(_ raw: String, limit: Int) -> String? {
        let collapsed = raw
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !collapsed.isEmpty else { return nil }
        guard collapsed.count > limit else { return collapsed }
        let end = collapsed.index(collapsed.startIndex, offsetBy: limit)
        let clipped = String(collapsed[..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
        return clipped.isEmpty ? nil : clipped
    }

    static func stripTags(_ raw: String) -> String {
        var output = ""
        output.reserveCapacity(raw.count)
        var inTag = false
        for character in raw {
            if character == "<" {
                inTag = true
                output.append(" ")
                continue
            }
            if character == ">" {
                inTag = false
                continue
            }
            if !inTag {
                output.append(character)
            }
        }
        return output
    }

    static func decodeEntities(_ raw: String) -> String {
        var output = ""
        output.reserveCapacity(raw.count)
        var index = raw.startIndex
        while index < raw.endIndex {
            if raw[index] == "&", let decoded = decodeEntity(in: raw, startingAt: index) {
                output.append(decoded.value)
                index = decoded.end
                continue
            }
            output.append(raw[index])
            index = raw.index(after: index)
        }
        return output
    }

    private static func decodeEntity(
        in raw: String,
        startingAt start: String.Index
    ) -> (value: Character, end: String.Index)? {
        let afterAmp = raw.index(after: start)
        guard afterAmp < raw.endIndex else { return nil }
        guard let semicolon = raw[afterAmp...].firstIndex(of: ";") else { return nil }
        let body = String(raw[afterAmp..<semicolon])
        guard !body.isEmpty, body.count <= 10 else { return nil }
        let end = raw.index(after: semicolon)

        if body.first == "#" {
            let digits = body.dropFirst()
            let scalarValue: UInt32?
            if digits.first == "x" || digits.first == "X" {
                scalarValue = UInt32(digits.dropFirst(), radix: 16)
            } else {
                scalarValue = UInt32(digits, radix: 10)
            }
            guard let scalarValue, let scalar = Unicode.Scalar(scalarValue) else { return nil }
            return (Character(scalar), end)
        }

        switch body.lowercased() {
        case "amp": return ("&", end)
        case "lt": return ("<", end)
        case "gt": return (">", end)
        case "quot": return ("\"", end)
        case "apos": return ("'", end)
        case "nbsp": return (" ", end)
        default: return nil
        }
    }
}
