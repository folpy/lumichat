import Foundation

/// Dekóduje textový soubor (TXT/CSV apod.) bez ohledu na to, v jakém kódování ho systém uložil.
/// Důležité: UTF-16 se zkouší jen s BOM (nebo když data jasně vypadají jako UTF-16 s nulovými bajty) –
/// jinak by se běžný Windows-1250 soubor „přečetl“ jako UTF-16 a vznikly by čínské znaky.
public enum TextFileDecoder {
    public static func decode(_ data: Data) -> String? {
        if data.isEmpty { return "" }
        if let text = String(data: data, encoding: .utf8) {
            return stripBOM(text)
        }
        let prefix = [UInt8](data.prefix(2))
        if prefix == [0xFF, 0xFE] || prefix == [0xFE, 0xFF] {
            if let text = String(data: data, encoding: .utf16) {
                return stripBOM(text)
            }
        }
        if let utf16Encoding = utf16EncodingWithoutBOM(data),
           let text = String(data: data, encoding: utf16Encoding) {
            return stripBOM(text)
        }
        for encoding in [String.Encoding.windowsCP1250, .isoLatin2, .windowsCP1252, .isoLatin1] {
            if let text = String(data: data, encoding: encoding) {
                return stripBOM(text)
            }
        }
        return nil
    }

    private static func utf16EncodingWithoutBOM(_ data: Data) -> String.Encoding? {
        guard data.count >= 4, data.count % 2 == 0 else { return nil }
        let bytes = [UInt8](data.prefix(64))
        var zeroEven = 0
        var zeroOdd = 0
        var pairs = 0
        for index in stride(from: 0, to: bytes.count - 1, by: 2) {
            if bytes[index] == 0 { zeroEven += 1 }
            if bytes[index + 1] == 0 { zeroOdd += 1 }
            pairs += 1
        }
        // V UTF-16 ASCII textu je každý druhý bajt nula; v běžném 8bitovém textu téměř nikdy.
        let threshold = max(1, pairs / 4)
        if zeroOdd >= threshold && zeroOdd > zeroEven * 2 { return .utf16LittleEndian }
        if zeroEven >= threshold && zeroEven > zeroOdd * 2 { return .utf16BigEndian }
        return nil
    }

    private static func stripBOM(_ text: String) -> String {
        if text.unicodeScalars.first?.value == 0xFEFF {
            return String(text.unicodeScalars.dropFirst())
        }
        return text
    }
}
