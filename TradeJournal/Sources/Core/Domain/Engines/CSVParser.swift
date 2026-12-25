import Foundation

/// Robust RFC 4180 compliant CSV parser supporting quoted strings and delimiter splitting
public enum CSVParser {
    
    public static func parse(_ text: String, delimiter: Character? = nil) -> [[String]] {
        var cleanedText = text
        if cleanedText.hasPrefix("\u{FEFF}") {
            cleanedText.removeFirst()
        }
        let effectiveDelimiter = delimiter ?? detectDelimiter(in: cleanedText)
        var rows: [[String]] = []
        var currentRow: [String] = []
        var currentField = ""
        var insideQuotes = false
        
        let chars = Array(cleanedText)
        var i = 0
        let count = chars.count
        
        while i < count {
            let char = chars[i]
            
            if char == "\"" {
                if insideQuotes && i + 1 < count && chars[i + 1] == "\"" {
                    // Escaped double quote inside quoted field ("")
                    currentField.append("\"")
                    i += 1
                } else {
                    insideQuotes.toggle()
                }
            } else if char == effectiveDelimiter && !insideQuotes {
                currentRow.append(currentField.trimmingCharacters(in: .whitespaces))
                currentField = ""
            } else if (char == "\r" || char == "\n") && !insideQuotes {
                // Consume trailing LF on CRLF windows line endings
                if char == "\r" && i + 1 < count && chars[i + 1] == "\n" {
                    i += 1
                }
                currentRow.append(currentField.trimmingCharacters(in: .whitespaces))
                currentField = ""
                
                // Exclude empty rows
                if !currentRow.allSatisfy({ $0.isEmpty }) {
                    rows.append(currentRow)
                }
                currentRow = []
            } else {
                currentField.append(char)
            }
            i += 1
        }
        
        if !currentField.isEmpty || !currentRow.isEmpty {
            currentRow.append(currentField.trimmingCharacters(in: .whitespaces))
            if !currentRow.allSatisfy({ $0.isEmpty }) {
                rows.append(currentRow)
            }
        }
        
        return rows
    }

    /// Detects the delimiter from the first non-empty line (comma, semicolon, tab or pipe).
    public static func detectDelimiter(in text: String) -> Character {
        let candidates: [Character] = [",", ";", "\t", "|"]
        var counts: [Character: Int] = [:]
        var insideQuotes = false
        var sawContent = false

        for char in text {
            if char == "\"" {
                insideQuotes.toggle()
                continue
            }
            if insideQuotes { continue }
            if char == "\n" || char == "\r" {
                if sawContent { break }
                continue
            }
            if !char.isWhitespace { sawContent = true }
            if candidates.contains(char) {
                counts[char, default: 0] += 1
            }
        }

        return candidates.max { (counts[$0] ?? 0) < (counts[$1] ?? 0) }.flatMap {
            (counts[$0] ?? 0) > 0 ? $0 : nil
        } ?? ","
    }
}
