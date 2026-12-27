import XCTest
@testable import TradeJournal

final class ForecastLabTests: XCTestCase {
    private let scope = ForecastLab.Scope(account: "a", symbol: "X", provider: "test")
    private let start = Date(timeIntervalSince1970: 1)
    private let end = Date(timeIntervalSince1970: 4500)

    private func bar(_ i: Int, open: Decimal = 100, high: Decimal = 101,
                     low: Decimal = 99, close: Decimal = 101) -> MarketBar {
        MarketBar(timestamp: Int64(i) * ForecastLab.step, open: open, high: high, low: low, close: close, volume: 1)
    }

    private func trial(buy: Bool = true, cost: Decimal = 0) -> ForecastLab.Trial {
        let signal = ForecastLab.Signal(direction: buy ? "BUY" : "SELL", entry: 100,
                                        stopLoss: buy ? 98 : 102, takeProfit1: buy ? 104 : 96)
        return .init(scope: scope, model: "M", issued: start, signal: signal, costBps: cost)
    }

    private func candles(_ first: MarketBar) -> [Int64: MarketBar] {
        Dictionary(uniqueKeysWithValues: [first, bar(2), bar(3), bar(4)].map { ($0.timestamp, $0) })
    }

    func testClosedBarsAndRoundTripCost() {
        var row = trial(cost: 10)
        let data = candles(bar(1, high: 105))
        row.settle(data, now: end.addingTimeInterval(-1))
        XCTAssertEqual(row.outcome, .pending)
        row.settle(data, now: end)
        XCTAssertEqual(row.outcome, .target)
        XCTAssertEqual(row.netR, Decimal(string: "1.95"))
        XCTAssertEqual(row.favorableR, 2)
    }

    func testAmbiguousOrderingAndMissingDataDoNotCount() {
        var row = trial()
        row.settle([:], now: end)
        XCTAssertEqual(row.outcome, .missing)
        row.settle(candles(bar(1, high: 105, low: 97)), now: end)
        XCTAssertEqual(row.outcome, .ambiguous)
        XCTAssertNil(row.netR)
        var mid = trial()
        mid.settle(candles(bar(1, open: 101, high: 105)), now: end)
        XCTAssertEqual(mid.outcome, .ambiguous)
    }

    func testShortStopTimeoutAndGap() {
        var short = trial(buy: false)
        short.settle(candles(bar(1, high: 103)), now: end)
        XCTAssertEqual(short.netR, -1)
        var timeout = trial()
        timeout.settle(candles(bar(1)), now: end)
        XCTAssertEqual(timeout.outcome, .timeout)
        XCTAssertEqual(timeout.netR, Decimal(string: "0.5"))
        var gap = trial()
        var data = candles(bar(1))
        data[2 * ForecastLab.step] = bar(2, open: 96, low: 95)
        gap.settle(data, now: end)
        XCTAssertEqual(gap.netR, -2)
    }

    func testNoFillAndInvalidDirection() {
        var row = trial()
        let bars = (1...4).map { bar($0, open: 102, high: 104, low: 101) }
        row.settle(Dictionary(uniqueKeysWithValues: bars.map { ($0.timestamp, $0) }), now: end)
        XCTAssertEqual(row.outcome, .unfilled)
        XCTAssertNil(row.netR)
        XCTAssertNil(ForecastLab.Signal.parse(#"{"direction":"SELL","entry":100,"stopLoss":99,"takeProfit1":90}"#))
        XCTAssertNotNil(ForecastLab.Signal.parse(#"{"direction":"FLAT"}"#))
    }

    func testOverlapCostAndAccountIsolation() {
        var row = trial()
        row.settle(candles(bar(1)), now: end)
        let rows = Array(repeating: row, count: 40)
        let stats = ForecastLab.stats(rows, scope: scope, cost: 0)
        XCTAssertEqual(stats.first?.returns.count, 1)
        XCTAssertEqual(stats.first?.weight, 1)
        XCTAssertTrue(ForecastLab.stats(rows, scope: scope, cost: 1).isEmpty)
        XCTAssertTrue(ForecastLab.stats(rows, scope: .init(account: "b", symbol: "X", provider: "test"), cost: 0).isEmpty)
    }

    func testWeightRequiresThirtyResolvedFillsAndIsBounded() {
        var row = trial()
        row.settle(candles(bar(1, high: 105)), now: end)
        let first = ForecastLab.Stats(model: "M", sample: Array(repeating: row, count: 29))
        XCTAssertEqual(first.weight, 1)
        let mature = ForecastLab.Stats(model: "M", sample: Array(repeating: row, count: 30))
        XCTAssertEqual(mature.weight, 1.25)
    }

    func testAnaloguesExcludeOpenBarAndFuturePrices() {
        let bars = (1...20).map { bar($0) }
        let now = Date(timeIntervalSince1970: 21 * 900)
        let history = ForecastLab.history(bars + [bar(21, high: 500, close: 500)], now: now)
        XCTAssertEqual(history.total, 1)
        XCTAssertEqual(history.up, 1)
        XCTAssertEqual(ForecastLab.history(bars, now: now.addingTimeInterval(-1)).total, 0)
    }
    func testSupportUsesOnlyValidatedForecasts() {
        let buy = #"{"direction":"BUY","entry":100,"stopLoss":98,"takeProfit1":104}"#
        let replies = [("a", buy), ("b", "BUY"), ("c", ForecastLab.abstain(vi: true))]
        let summary = ForecastLab.support(replies, weights: ["a": 1.25])
        XCTAssertTrue(summary.contains("BUY 1.25"))
        XCTAssertTrue(summary.contains("FLAT 1.00"))
    }
}
