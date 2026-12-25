import XCTest
@testable import TradeJournal

final class Phase4RegressionTests: XCTestCase {

    func testParseDecimalSupportsLocalizedAndAccountingFormats() {
        XCTAssertEqual(Formatters.parseDecimal("1,5"), Decimal(string: "1.5"))
        XCTAssertEqual(Formatters.parseDecimal("0,123"), Decimal(string: "0.123"))
        XCTAssertEqual(Formatters.parseDecimal("1.234,56"), Decimal(string: "1234.56"))
        XCTAssertEqual(Formatters.parseDecimal("1,234.56"), Decimal(string: "1234.56"))
        XCTAssertEqual(Formatters.parseDecimal("1 234,56"), Decimal(string: "1234.56"))
        XCTAssertEqual(Formatters.parseDecimal("(1,50)"), Decimal(string: "-1.5"))
        XCTAssertEqual(Formatters.parseDecimal("-2,5"), Decimal(string: "-2.5"))
        XCTAssertNil(Formatters.parseDecimal("   "))
        XCTAssertNil(Formatters.parseDecimal("abc"))
    }

    func testForexFactoryMatchesUsesRequestedTimezoneAndIsThreadSafe() {
        let event = ForexFactoryEvent(
            title: "NFP",
            country: "USD",
            dateStr: "2026-04-01T23:30:00-04:00",
            impactRaw: "High"
        )
        let utc = TimeZone(secondsFromGMT: 0)!
        let newYork = TimeZone(identifier: "America/New_York")!
        let losAngeles = TimeZone(identifier: "America/Los_Angeles")!

        XCTAssertTrue(event.matches(dateKey: "2026-04-02", timeZone: utc))
        XCTAssertFalse(event.matches(dateKey: "2026-04-01", timeZone: utc))
        XCTAssertTrue(event.matches(dateKey: "2026-04-01", timeZone: newYork))
        XCTAssertTrue(event.matches(dateKey: "2026-04-01", timeZone: losAngeles))

        let lock = NSLock()
        var failures = 0
        DispatchQueue.concurrentPerform(iterations: 200) { index in
            let timeZone = index % 2 == 0 ? utc : newYork
            let expected = index % 2 == 0 ? "2026-04-02" : "2026-04-01"
            if !event.matches(dateKey: expected, timeZone: timeZone) {
                lock.lock()
                failures += 1
                lock.unlock()
            }
        }
        XCTAssertEqual(failures, 0)
        XCTAssertEqual(ForexFactoryEvent.fastUtcFormatter.timeZone.secondsFromGMT(for: Date()), 0)
    }

    func testFormattersRemainConsistentUnderConcurrentTimezoneAndCurrencyUse() {
        let iso = ISO8601DateFormatter()
        let date = iso.date(from: "2026-04-01T02:00:00Z")!
        let utc = TimeZone(secondsFromGMT: 0)!
        let losAngeles = TimeZone(identifier: "America/Los_Angeles")!
        let amount = Decimal(string: "1234.56")!
        let usdBaseline = Formatters.formatCurrency(amount, currency: "USD")

        let lock = NSLock()
        var failures = 0
        DispatchQueue.concurrentPerform(iterations: 200) { index in
            let isUTC = index % 2 == 0
            let day = Formatters.isoDayString(from: date, timeZone: isUTC ? utc : losAngeles)
            let currency = Formatters.formatCurrency(amount, currency: "USD")
            let expectedDay = isUTC ? "2026-04-01" : "2026-03-31"
            if day != expectedDay || currency != usdBaseline {
                lock.lock()
                failures += 1
                lock.unlock()
            }
        }
        XCTAssertEqual(failures, 0)
    }

    func testExplicitOandaConfigTakesPrecedenceOverStoredCredentials() {
        let config = MarketConnectionConfig(
            binanceEnabled: true,
            oandaApiKey: "  config-oanda-key  ",
            oandaAccountId: "  config-oanda-account  ",
            oandaEnvironment: "practice"
        )
        let resolved = MarketDataService.shared.effectiveOandaCredentials(config: config)
        XCTAssertEqual(resolved?.apiKey, "config-oanda-key")
        XCTAssertEqual(resolved?.accountId, "config-oanda-account")
    }
}
