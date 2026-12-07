import XCTest
@testable import TokenMeterCore

final class UsageFormatterTests: XCTestCase {
    func testDailyTokenLabelsContainOneUnit() {
        XCTAssertEqual(UsageFormatter.compactTokens(0), "0")
        XCTAssertEqual(UsageFormatter.compactTokens(775), "775")
        XCTAssertEqual(UsageFormatter.compactTokens(3_400), "3.40K")
        XCTAssertEqual(UsageFormatter.compactTokens(335_963), "335.96K")
        XCTAssertEqual(UsageFormatter.compactTokens(1_000_000), "1M")
        XCTAssertEqual(UsageFormatter.compactTokens(521_319_916), "521.3M")
        XCTAssertEqual(UsageFormatter.compactTokens(2_398_499_879), "2398.5M")
        XCTAssertEqual(UsageFormatter.compactTokens(2_000_000_000), "2000M")
    }

    func testAggregatedTokenLabelsScaleAcrossDays() {
        XCTAssertEqual(UsageFormatter.compactTokensAggregated(521_319_916), "521.32M")
        XCTAssertEqual(UsageFormatter.compactTokensAggregated(2_398_499_879), "2.40B")
        XCTAssertEqual(UsageFormatter.compactTokensAggregated(1_254_200_000_000), "1.25T")
    }

    func testCreditAmountsShowTwoDecimalsAndKeepSmallMovementsVisible() {
        XCTAssertEqual(UsageFormatter.creditAmount("100.125"), "100.13")
        XCTAssertEqual(UsageFormatter.creditAmount("1,234.56789"), "1,234.57")
        XCTAssertEqual(UsageFormatter.creditAmount("0"), "0")
        XCTAssertEqual(UsageFormatter.creditAmount("0.009"), "<0.01")
        XCTAssertEqual(UsageFormatter.creditAmount("-0.009"), ">-0.01")
        XCTAssertEqual(UsageFormatter.creditAmount("0.01"), "0.01")
    }
}
