import Foundation

/// The JSON coding shared by journal lines and IPC messages: sorted keys, unescaped slashes, and dates written
/// `2026-12-08T14:03:12.345+01:00` (ISO 8601 with the time zone's offset, `Z` in UTC).
public enum JSONLines {
    public static func encoder(timeZone: TimeZone) -> JSONEncoder {
        let style: Date.ISO8601FormatStyle = timestampStyle(timeZone: timeZone, fractionalSeconds: true)
        let encoder: JSONEncoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container: any SingleValueEncodingContainer = encoder.singleValueContainer()
            try container.encode(style.format(date))
        }
        return encoder
    }

    /// Reads dates with or without fractional seconds, in any offset.
    public static func decoder(timeZone: TimeZone) -> JSONDecoder {
        let precise: Date.ISO8601FormatStyle = timestampStyle(timeZone: timeZone, fractionalSeconds: true)
        let plain: Date.ISO8601FormatStyle = timestampStyle(timeZone: timeZone, fractionalSeconds: false)
        let decoder: JSONDecoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text: String = try decoder.singleValueContainer().decode(String.self)
            guard let date = (try? precise.parse(text)) ?? (try? plain.parse(text)) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "not an ISO 8601 date"))
            }
            return date
        }
        return decoder
    }

    static func timestampStyle(timeZone: TimeZone, fractionalSeconds: Bool) -> Date.ISO8601FormatStyle {
        Date.ISO8601FormatStyle(dateSeparator: .dash, dateTimeSeparator: .standard, timeSeparator: .colon,
                                timeZoneSeparator: .colon, includingFractionalSeconds: fractionalSeconds, timeZone: timeZone)
    }
}
