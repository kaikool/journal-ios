import Foundation
import CryptoKit

/// Ported 1:1 from `apps/web/src/server/ids.ts`.
public enum JournalIds {
    
    public static func newId() -> String {
        var bytes = [UInt8](repeating: 0, count: 9)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
    
    public static func prefixed(_ prefix: String) -> String {
        return "\(prefix)\(newId())"
    }
    
    public static func nowIso() -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: Date())
    }
    
    public static func todayDateString() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }
    
    public static func toPrecision12(_ value: Decimal) -> String {
        let d = NSDecimalNumber(decimal: value).doubleValue
        return toPrecision12Double(d)
    }
    
    private static func toPrecision12Double(_ d: Double) -> String {
        if d == 0 { return "0.00000000000" }
        let sign = d < 0 ? "-" : ""
        let absD = abs(d)
        let exponent = floor(log10(absD))
        let decimals = 11 - Int(exponent)
        if decimals >= 0 && decimals <= 20 {
            return String(format: "%@%0.*f", sign, decimals, absD)
        } else {
            return String(format: "%@%0.11e", sign, absD)
        }
    }
    
    /// Content hash for execution dedup: identical fills insert once per account.
/// Ported 1:1 from `apps/web/src/server/ids.ts` `executionHash`.
    public static func executionHash(
        symbol: String,
        side: String,
        quantity: Decimal,
        price: Decimal,
        executedAt: String,
        importMetadataGroup: String? = nil,
        importMetadataId: String? = nil
    ) -> String {
        var parts: [String] = [
            symbol,
            side,
            toPrecision12(quantity),
            toPrecision12(price),
            executedAt
        ]
        if let id = importMetadataId {
            parts.append(contentsOf: ["history", importMetadataGroup ?? "", id])
        }
        let joined = parts.joined(separator: "|")
        let digest = SHA256.hash(data: Data(joined.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return String(hex.prefix(32))
    }
    
    public static func sha256(_ value: String) -> String {
        let digest = SHA256.hash(data: Data(value.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
    
/// Domain specification matching core web repository
    public static func sha256Hex(_ jsonArray: [Any]) -> String {
        if let data = try? JSONSerialization.data(withJSONObject: jsonArray, options: []) {
            let digest = SHA256.hash(data: data)
            return digest.map { String(format: "%02x", $0) }.joined()
        }
        let items: [String] = jsonArray.map { item in
            if let str = item as? String {
                let escaped = str
                    .replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "\"", with: "\\\"")
                return "\"\(escaped)\""
            } else if let num = item as? NSNumber {
                return num.stringValue
            } else {
                return "\"\(item)\""
            }
        }
        let jsonStr = "[\(items.joined(separator: ","))]"
        let digest = SHA256.hash(data: Data(jsonStr.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
    
/// Domain specification matching core web repository
/// Ported 1:1 from `source-repo/apps/web/src/server/the5ers/journal.ts` `positionIdentity`
    public static func positionIdentity(symbol: String, direction: String, openedAt: String, discriminator: String? = nil) -> String {
        if let disc = discriminator, !disc.isEmpty {
            return sha256Hex([symbol, direction, openedAt, disc])
        } else {
            return sha256Hex([symbol, direction, openedAt])
        }
    }
    
/// Standard Trade key: "the5ers_" + sha256([sourceAccountId, positionIdentity]): "the5ers_" + sha256([sourceAccountId, positionIdentity])
/// Ported 1:1 from `source-repo/apps/web/src/server/the5ers/journal.ts` `journalTradeRow`
    public static func the5ersTradeKey(sourceAccountId: String, positionIdentity: String) -> String {
        return "the5ers_" + sha256Hex([sourceAccountId.cleanAccountId, positionIdentity])
    }
}

extension String {
    public var cleanAccountId: String {
        if hasPrefix("the5ers_") {
            return String(dropFirst(8))
        } else if hasPrefix("ctrader_") {
            return String(dropFirst(8))
        } else if hasPrefix("exness_") {
            return String(dropFirst(7))
        }
        return self
    }
    
    public var the5ersCanonicalId: String {
        hasPrefix("the5ers_") ? self : "the5ers_\(self)"
    }
    
    public var ctraderCanonicalId: String {
        hasPrefix("ctrader_") ? self : "ctrader_\(self)"
    }

    public var exnessCanonicalId: String {
        hasPrefix("exness_") ? self : "exness_\(self)"
    }
    
    public var brokerAccountPrefix: String? {
        if hasPrefix("the5ers_") { return "the5ers_" }
        if hasPrefix("ctrader_") { return "ctrader_" }
        if hasPrefix("exness_") { return "exness_" }
        return nil
    }

    /// Stable identity that preserves the broker namespace so `the5ers_123` and `ctrader_123`
    /// never collapse into the same key.
    public var normalizedAccountIdentity: String {
        if let prefix = brokerAccountPrefix {
            return prefix + cleanAccountId
        }
        return self
    }

    public func isEquivalentAccountId(to other: String) -> Bool {
        if self == other { return true }
        if let lhsPrefix = brokerAccountPrefix, let rhsPrefix = other.brokerAccountPrefix {
            return lhsPrefix == rhsPrefix && cleanAccountId == other.cleanAccountId
        }
        // Legacy unprefixed ids may still alias a single prefixed account, but two
        // different broker-prefixed ids are never equivalent even with the same raw number.
        return cleanAccountId == other.cleanAccountId
    }

    public var isMT5AccountIdentifier: Bool {
        hasPrefix("mt5_") || hasPrefix("mt5-")
    }
}
