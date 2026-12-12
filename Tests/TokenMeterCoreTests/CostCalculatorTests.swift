import XCTest
@testable import TokenMeterCore

final class CostCalculatorTests: XCTestCase {
    private func makeCalculator() -> CostCalculator {
        let snapshot = PricingSnapshot(
            snapshotVersion: "test",
            source: "litellm",
            models: [
                "claude-opus-4-8": ModelPricing(
                    inputPerMTok: 10.0,
                    outputPerMTok: 100.0,
                    cacheReadPerMTok: 1.0,
                    cacheWrite5mPerMTok: 12.5,
                    cacheWrite1hPerMTok: 20.0
                )
            ]
        )
        return CostCalculator(snapshot: snapshot)
    }

    private func event(
        model: String?,
        input: Int64 = 0,
        output: Int64 = 0,
        cacheRead: Int64 = 0,
        write5m: Int64 = 0,
        write1h: Int64 = 0,
        reported: Int64? = nil,
        tokensReported: Bool = true,
        creditUsage: ProviderCreditUsage? = nil,
        observedAt: Date = Date(timeIntervalSince1970: 0)
    ) -> UsageEvent {
        UsageEvent(
            eventSeq: 1,
            observedAt: observedAt,
            modelName: model,
            dedupeKey: nil,
            inputTokens: input,
            outputTokens: output,
            cacheReadTokens: cacheRead,
            cacheWrite5mTokens: write5m,
            cacheWrite1hTokens: write1h,
            reportedCostUSDMicros: reported,
            tokensReported: tokensReported,
            creditUsage: creditUsage,
            sourceOffset: 0
        )
    }

    private static func utcDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    func testBundledWebModeAliasesUseTheirModelPrices() throws {
        let calculator = try CostCalculator(snapshot: PricingSnapshot.loadBundled())
        let pro = calculator.cost(for: event(model: "chatgpt-web/gpt-5.6-sol-pro", input: 1_000, output: 100))
        let sol = calculator.cost(for: event(model: "gpt-5.6-sol", input: 1_000, output: 100))
        XCTAssertEqual(pro.source, .computed)
        XCTAssertEqual(pro.micros, sol.micros)

        let sunday = Self.utcDate(2026, 9, 13, 14)
        let flash = calculator.cost(for: event(
            model: "deepseek-web/deepseek-v4-flash-think-search", input: 1_000, output: 100, observedAt: sunday
        ))
        XCTAssertEqual(flash.source, .computed)
        XCTAssertEqual(flash.micros, 210)
    }

    private func tieredCalculator() -> CostCalculator {
        // 简化成「input 价不同、其余相同」的 fixture，方便按 input 单价断言档位。
        func tier(_ input: Double) -> RateCard {
            RateCard(inputPerMTok: input, outputPerMTok: 1.0, cacheReadPerMTok: 0.1,
                     cacheWrite5mPerMTok: 0, cacheWrite1hPerMTok: 0)
        }
        let snapshot = PricingSnapshot(
            snapshotVersion: "test",
            source: "litellm",
            models: [
                "deepseek-v4-flash": ModelPricing(
                    inputPerMTok: 0.14,
                    outputPerMTok: 1.0,
                    cacheReadPerMTok: 0.1,
                    cacheWrite5mPerMTok: 0,
                    cacheWrite1hPerMTok: 0,
                    tiered: PeakOffPeakPricing(
                        effectiveAfter: Self.utcDate(2026, 8, 16, 16),
                        peakHoursUTC: [1, 2, 3, 6, 7, 8, 9],
                        peak: tier(0.44),
                        offPeak: tier(0.22)
                    )
                ),
                "deepseek-v4-pro": ModelPricing(
                    inputPerMTok: 0.14,
                    outputPerMTok: 1.0,
                    cacheReadPerMTok: 0.1,
                    cacheWrite5mPerMTok: 0,
                    cacheWrite1hPerMTok: 0,
                    tiered: PeakOffPeakPricing(
                        effectiveAfter: Self.utcDate(2026, 8, 16, 16),
                        peakHoursUTC: [1, 2, 3, 6, 7, 8, 9],
                        peak: tier(0.44),
                        offPeak: tier(0.22)
                    )
                )
            ]
        )
        return CostCalculator(snapshot: snapshot)
    }

    private func chinaCalendarTieredCalculator() -> CostCalculator {
        // 同上，但带 DeepSeek 的工作日/法定节假日规则。
        func tier(_ input: Double) -> RateCard {
            RateCard(inputPerMTok: input, outputPerMTok: 1.0, cacheReadPerMTok: 0.1,
                     cacheWrite5mPerMTok: 0, cacheWrite1hPerMTok: 0)
        }
        let snapshot = PricingSnapshot(
            snapshotVersion: "test",
            source: "litellm",
            models: [
                "deepseek-v4-flash": ModelPricing(
                    inputPerMTok: 0.14,
                    outputPerMTok: 1.0,
                    cacheReadPerMTok: 0.1,
                    cacheWrite5mPerMTok: 0,
                    cacheWrite1hPerMTok: 0,
                    tiered: PeakOffPeakPricing(
                        effectiveAfter: Self.utcDate(2026, 8, 16, 16),
                        peakHoursUTC: [1, 2, 3, 6, 7, 8, 9],
                        weekdaysOnly: true,
                        holidays: [CalendarDay(year: 2026, month: 10, day: 1)],
                        peak: tier(0.44),
                        offPeak: tier(0.22)
                    )
                )
            ]
        )
        return CostCalculator(snapshot: snapshot)
    }

    private func longContextCalculator() -> CostCalculator {
        let longRate = RateCard(
            inputPerMTok: 10,
            outputPerMTok: 20,
            cacheReadPerMTok: 30,
            cacheWrite5mPerMTok: 40,
            cacheWrite1hPerMTok: 50
        )
        return CostCalculator(snapshot: PricingSnapshot(
            snapshotVersion: "test",
            source: "litellm",
            models: [
                "gpt-6-astra": ModelPricing(
                    inputPerMTok: 1,
                    outputPerMTok: 2,
                    cacheReadPerMTok: 3,
                    cacheWrite5mPerMTok: 4,
                    cacheWrite1hPerMTok: 5,
                    longContext: [LongContextPricing(thresholdTokens: 272_000, rate: longRate)]
                )
            ]
        ))
    }

    func testReportedCostWins() {
        let result = makeCalculator().cost(for: event(model: "claude-opus-4-8", input: 1_000_000, reported: 42))
        XCTAssertEqual(result.micros, 42)
        XCTAssertEqual(result.source, .reported)
    }

    func testComputesFromTokens() {
        // 1M input @ $10 + 1M output @ $100 = $110 = 110_000_000 micros
        let result = makeCalculator().cost(for: event(model: "claude-opus-4-8", input: 1_000_000, output: 1_000_000))
        XCTAssertEqual(result.micros, 110_000_000)
        XCTAssertEqual(result.source, .computed)
    }

    func testMissingTokensNeverBecomeComputedZeroCost() {
        let result = makeCalculator().cost(for: event(
            model: "claude-opus-4-8",
            tokensReported: false
        ))
        XCTAssertNil(result.micros)
        XCTAssertEqual(result.source, .unknown)
    }

    func testPositiveCreditsWithZeroTokensNeverBecomeComputedZeroCost() {
        let result = makeCalculator().cost(for: event(
            model: "claude-opus-4-8",
            creditUsage: ProviderCreditUsage(actualPicos: 250_000_000_000)
        ))
        XCTAssertNil(result.micros)
        XCTAssertEqual(result.source, .unknown)
    }

    func testThirdPartyHostedPriceNeverShadowsOfficialPrice() {
        // azure/fireworks 托管键在白名单外，归一后必须保留斜杠、不撞官方裸键。
        // 回归：azure_ai/deepseek-v4-pro（$1.74）曾按字典序抢先覆盖官方 $0.435，
        // 整月用量被按 4 倍计费。
        let snapshot = PricingSnapshot(
            snapshotVersion: "test",
            source: "litellm",
            models: [
                "azure_ai/deepseek-v4-pro": ModelPricing(
                    inputPerMTok: 1.74, outputPerMTok: 3.48, cacheReadPerMTok: 0.174,
                    cacheWrite5mPerMTok: 0, cacheWrite1hPerMTok: 0
                ),
                "fireworks_ai/deepseek-v4-pro": ModelPricing(
                    inputPerMTok: 1.74, outputPerMTok: 3.48, cacheReadPerMTok: 0.145,
                    cacheWrite5mPerMTok: 0, cacheWrite1hPerMTok: 0
                ),
                "deepseek-v4-pro": ModelPricing(
                    inputPerMTok: 0.435, outputPerMTok: 0.87, cacheReadPerMTok: 0.003625,
                    cacheWrite5mPerMTok: 0, cacheWrite1hPerMTok: 0
                ),
            ]
        )
        let calculator = CostCalculator(snapshot: snapshot)
        // 1M input 按官方 $0.435 计，而不是托管价 $1.74。
        let result = calculator.cost(for: event(model: "deepseek-v4-pro", input: 1_000_000))
        XCTAssertEqual(result.micros, 435_000)
        XCTAssertEqual(result.source, .computed)
    }

    func testPricingKeyCanonicalStripsOnlyWhitelistedPrefixes() {
        // 白名单前缀剥掉；第三方托管前缀保留斜杠（防冒充官方价）。
        XCTAssertEqual(CostCalculator.pricingKeyCanonical("deepseek/deepseek-v4-pro"), "deepseek-v4-pro")
        XCTAssertEqual(CostCalculator.pricingKeyCanonical("azure_ai/deepseek-v4-pro"), "azure_ai/deepseek-v4-pro")
        XCTAssertEqual(CostCalculator.pricingKeyCanonical("fireworks_ai/deepseek-v4-pro"), "fireworks_ai/deepseek-v4-pro")
        XCTAssertEqual(CostCalculator.pricingKeyCanonical("omniroute/cx/gpt-5.5"), "gpt-5.5")
        XCTAssertEqual(CostCalculator.pricingKeyCanonical("claude-3-opus-20240229"), "claude-3-opus")
        XCTAssertEqual(CostCalculator.pricingKeyCanonical("gpt-5.5-xhigh"), "gpt-5.5")
        XCTAssertEqual(CostCalculator.pricingKeyCanonical("gpt-5.6-sol-fast"), "gpt-5.6-sol-fast")
        XCTAssertEqual(CostCalculator.pricingKeyCanonical("grok-4-fast"), "grok-4-fast")
        XCTAssertEqual(CostCalculator.pricingKeyCanonical("xai/grok-4.7"), "grok-4.7")
        XCTAssertEqual(CostCalculator.pricingKeyCanonical("vertex_ai/xai/grok-4.7"), "grok-4.7")
        // -build 不在索引归一里剥。专属价要留在自己的键上，查价时才回退。
        XCTAssertEqual(CostCalculator.pricingKeyCanonical("xai/grok-4.7-build"), "grok-4.7-build")
        XCTAssertEqual(CostCalculator.pricingKeyCanonical("grok-4.7-build-fast"), "grok-4.7-build-fast")
    }

    func testCacheTiersArePricedSeparately() {
        // 1M cacheRead @ $1 + 1M write5m @ $12.5 + 1M write1h @ $20 = $33.5
        let result = makeCalculator().cost(for: event(
            model: "claude-opus-4-8", cacheRead: 1_000_000, write5m: 1_000_000, write1h: 1_000_000
        ))
        XCTAssertEqual(result.micros, 33_500_000)
    }

    func testGPT63AstraPricesTheWholeRequestAcrossTheContextBoundary() {
        func price(_ factor: Double) -> ModelPricing {
            let long = RateCard(inputPerMTok: 16 * factor, outputPerMTok: 60 * factor,
                                cacheReadPerMTok: 0.8 * factor, cacheWrite5mPerMTok: 20 * factor,
                                cacheWrite1hPerMTok: 20 * factor)
            return ModelPricing(inputPerMTok: 8 * factor, outputPerMTok: 40 * factor,
                                cacheReadPerMTok: 0.4 * factor, cacheWrite5mPerMTok: 10 * factor,
                                cacheWrite1hPerMTok: 10 * factor,
                                longContext: [LongContextPricing(thresholdTokens: 272_000, rate: long)])
        }
        let calculator = CostCalculator(snapshot: PricingSnapshot(
            snapshotVersion: "test", source: "litellm",
            models: ["gpt-6.3-astra": price(1), "gpt-6.3-astra-fast": price(2)]
        ))
        for (model, multiplier) in [("gpt-6.3-astra", Int64(1)), ("openai-codex/gpt-6.3-astra-fast", 2)] {
            let atLimit = event(model: model, input: 22_000, output: 100, cacheRead: 250_000)
            let above = event(model: model, input: 22_001, output: 100, cacheRead: 250_000)
            XCTAssertEqual(calculator.cost(for: atLimit).micros, 280_000 * multiplier, model)
            XCTAssertEqual(calculator.cost(for: above).micros, 558_016 * multiplier, model)
        }
    }

    func testLongContextUsesCompleteInputAndSwitchesOnlyAboveThreshold() {
        let calculator = longContextCalculator()

        let atThreshold = calculator.cost(for: event(
            model: "gpt-6-astra", input: 100_000, output: 1_000_000, cacheRead: 172_000
        ))
        XCTAssertEqual(atThreshold.micros, 2_616_000, "272K 整仍用基础价")

        let aboveThreshold = calculator.cost(for: event(
            model: "gpt-6-astra", input: 100_000, output: 1_000_000, cacheRead: 173_000
        ))
        XCTAssertEqual(aboveThreshold.micros, 26_190_000, "缓存命中也属于单次输入长度")
    }

    func testLongContextThresholdIncludesCacheWrites() {
        let result = longContextCalculator().cost(for: event(
            model: "gpt-6-astra", input: 100_000, cacheRead: 100_000,
            write5m: 72_001, write1h: 0
        ))

        XCTAssertEqual(result.micros, 6_880_040)
    }

    func testResolvesViaNormalizedName() {
        let result = makeCalculator().cost(for: event(model: "anthropic/claude-opus-4-8-20260101", input: 1_000_000))
        XCTAssertEqual(result.micros, 10_000_000)
        XCTAssertEqual(result.source, .computed)
    }

    func testDoesNotFallBackToFamilyPricing() {
        // fixture 里没有 claude-opus-4-9。真实快照里 opus 家族价格跨度 3 倍、
        // gpt-5 家族跨度 100 倍。借一个价格算出来的金额会被标成 computed，
        // 用户看到精确到分的数字却无从分辨它来自哪个模型。宁可说不知道。
        let result = makeCalculator().cost(for: event(model: "claude-opus-4-9", input: 1_000_000))
        XCTAssertNil(result.micros)
        XCTAssertEqual(result.source, .unknown)
    }

    func testUnknownModelYieldsNilNotZero() {
        let result = makeCalculator().cost(for: event(model: "some-unlisted-model", input: 1_000_000))
        XCTAssertNil(result.micros)
        XCTAssertEqual(result.source, .unknown)
    }

    func testNilModelNameYieldsUnknown() {
        let result = makeCalculator().cost(for: event(model: nil, input: 1_000_000))
        XCTAssertNil(result.micros)
        XCTAssertEqual(result.source, .unknown)
    }

    private func fastAwareCalculator() -> CostCalculator {
        func card(_ input: Double, _ output: Double) -> ModelPricing {
            ModelPricing(
                inputPerMTok: input, outputPerMTok: output,
                cacheReadPerMTok: input * 0.1, cacheWrite5mPerMTok: input * 1.25,
                cacheWrite1hPerMTok: input * 2.0
            )
        }
        let snapshot = PricingSnapshot(
            snapshotVersion: "test",
            source: "litellm",
            models: [
                "gpt-5.6-sol": card(5.0, 30.0),
                "gpt-5.6-sol-fast": card(8.0, 40.0),
                "gpt-5.6-luna-fast": card(0.40, 2.40),
                "grok-4-fast": card(0.20, 0.50)
            ]
        )
        return CostCalculator(snapshot: snapshot)
    }

    func testFastModelUsesItsOwnRateNotStandard() {
        let calc = fastAwareCalculator()
        let fast = calc.cost(for: event(model: "gpt-5.6-sol-fast", input: 1_000_000))
        XCTAssertEqual(fast.micros, 8_000_000)
        XCTAssertEqual(fast.source, .computed)
        let standard = calc.cost(for: event(model: "gpt-5.6-sol", input: 1_000_000))
        XCTAssertEqual(standard.micros, 5_000_000)
    }

    func testOpenCodeLunaFastComputesWhenUnreported() {
        let result = fastAwareCalculator().cost(for: event(model: "gpt-5.6-luna-fast", input: 1_000_000))
        XCTAssertEqual(result.micros, 400_000)
        XCTAssertEqual(result.source, .computed)
    }

    func testGrokFastKeepsItsOwnPrice() {
        let result = fastAwareCalculator().cost(for: event(model: "grok-4-fast", input: 1_000_000))
        XCTAssertEqual(result.micros, 200_000)
    }

    func testUnknownFastSuffixStaysUnknown() {
        // 禁止剥 -fast 去借 gpt-5.6-sol。没登记的 Fast 身份就是不知道。
        let result = fastAwareCalculator().cost(for: event(model: "gpt-5.6-terra-fast", input: 1_000_000))
        XCTAssertNil(result.micros)
        XCTAssertEqual(result.source, .unknown)
    }

    func testCanonicalCollisionResolvesToLexicographicallyFirstKey() {
        // 三组撞名，每组四个原始 key，只有字典序最小的那个价格独特。
        //
        // 用三组而不是一组，是为了让这个测试真的守得住 init 里的 sorted(by:)。
        // 去掉 sorted 后，Swift 字典的迭代顺序随进程哈希种子变化，单组撞名
        // 只有 1/4 概率选错，测试有 25% 概率放过。三组同时蒙对的概率是
        // (1/4)^3 ≈ 1.6%，测试会以 98.4% 的概率变红。
        func priced(_ input: Double) -> ModelPricing {
            ModelPricing(inputPerMTok: input, outputPerMTok: 0, cacheReadPerMTok: 0,
                         cacheWrite5mPerMTok: 0, cacheWrite1hPerMTok: 0)
        }
        let snapshot = PricingSnapshot(snapshotVersion: "test", source: "litellm", models: [
            "alpha-1": priced(1), "alpha-1-20240101": priced(90),
            "vertex_ai/alpha-1": priced(91), "zai/alpha-1": priced(92),

            "beta-2": priced(2), "beta-2-20240101": priced(93),
            "vertex_ai/beta-2": priced(94), "zai/beta-2": priced(95),

            "gamma-3": priced(3), "gamma-3-20240101": priced(96),
            "vertex_ai/gamma-3": priced(97), "zai/gamma-3": priced(98)
        ])
        let calculator = CostCalculator(snapshot: snapshot)

        XCTAssertEqual(calculator.cost(for: event(model: "alpha-1", input: 1_000_000)).micros, 1_000_000)
        XCTAssertEqual(calculator.cost(for: event(model: "beta-2", input: 1_000_000)).micros, 2_000_000)
        XCTAssertEqual(calculator.cost(for: event(model: "gamma-3", input: 1_000_000)).micros, 3_000_000)
    }

    func testResolvesGlmThroughZaiPrefix() {
        // OpenCode 上报裸 glm-4.6；快照 key 是 zai/glm-4.6
        let snapshot = PricingSnapshot(snapshotVersion: "test", source: "litellm", models: [
            "zai/glm-4.6": ModelPricing(inputPerMTok: 0.6, outputPerMTok: 2.2, cacheReadPerMTok: 0.11,
                                        cacheWrite5mPerMTok: 0, cacheWrite1hPerMTok: 1.2)
        ])
        let result = CostCalculator(snapshot: snapshot).cost(for: event(model: "glm-4.6", input: 1_000_000))
        XCTAssertEqual(result.micros, 600_000)
        XCTAssertEqual(result.source, .computed)
    }

    func testFreeCacheWriteCostsNothing() {
        // glm-4.6 的 cacheWrite5m 是 0，不是「未知」
        let snapshot = PricingSnapshot(snapshotVersion: "test", source: "litellm", models: [
            "zai/glm-4.6": ModelPricing(inputPerMTok: 0.6, outputPerMTok: 2.2, cacheReadPerMTok: 0.11,
                                        cacheWrite5mPerMTok: 0, cacheWrite1hPerMTok: 1.2)
        ])
        let result = CostCalculator(snapshot: snapshot).cost(for: event(model: "glm-4.6", write5m: 10_000_000))
        XCTAssertEqual(result.micros, 0)
        XCTAssertEqual(result.source, .computed, "免费不等于未知")
    }

    func testReasoningTokensAreNotPricedSeparately() {
        // reasoning 已包含在 output 里，不得再计一次
        let withReasoning = UsageEvent(
            eventSeq: 1,
            observedAt: Date(timeIntervalSince1970: 0),
            modelName: "claude-opus-4-8",
            dedupeKey: nil,
            outputTokens: 1_000_000,
            reasoningTokens: 500_000,
            sourceOffset: 0
        )
        XCTAssertEqual(makeCalculator().cost(for: withReasoning).micros, 100_000_000)
    }

    func testReportedZeroCostIsReportedNotRecomputed() {
        // omp/OpenCode 在套餐制下可能上报 0。0 是一个事实，不是缺失。
        let result = makeCalculator().cost(for: event(model: "claude-opus-4-8", input: 1_000_000, reported: 0))
        XCTAssertEqual(result.micros, 0)
        XCTAssertEqual(result.source, .reported)
    }

    func testTieredModelsUseLocalScheduleRegardlessOfProviderReportedCost() {
        let cases: [(model: String, observedAt: Date, expectedMicros: Int64)] = [
            ("opencode-go/deepseek-v4-flash", Self.utcDate(2026, 8, 17, 1, 30), 440_000),
            ("command-code/deepseek-v4-pro", Self.utcDate(2026, 8, 17, 12, 0), 220_000),
            ("deepseek-v4-pro", Self.utcDate(2026, 8, 17, 1, 30), 440_000)
        ]

        for testCase in cases {
            let result = tieredCalculator().cost(for: event(
                model: testCase.model,
                input: 1_000_000,
                reported: 99_000_000,
                observedAt: testCase.observedAt
            ))
            XCTAssertEqual(result.micros, testCase.expectedMicros, testCase.model)
            XCTAssertEqual(result.source, .computed, testCase.model)
        }
    }

    func testTieredUsesBasePriceBeforeEffectiveTime() {
        // 生效前一分钟仍是旧 flat 价；重扫历史数据时旧账不能被算成新价。
        let result = tieredCalculator().cost(for: event(
            model: "deepseek-v4-flash",
            input: 1_000_000,
            observedAt: Self.utcDate(2026, 8, 16, 15, 59)
        ))
        XCTAssertEqual(result.micros, 140_000)
    }

    func testTieredUsesPeakPriceDuringPeakHours() {
        // 北京 9:30 = UTC 01:30，高峰档
        let result = tieredCalculator().cost(for: event(
            model: "deepseek-v4-flash",
            input: 1_000_000,
            observedAt: Self.utcDate(2026, 8, 17, 1, 30)
        ))
        XCTAssertEqual(result.micros, 440_000)
    }

    func testTieredUsesOffPeakPriceOutsidePeakHours() {
        // 北京 20:00 = UTC 12:00，空闲档
        let result = tieredCalculator().cost(for: event(
            model: "deepseek-v4-flash",
            input: 1_000_000,
            observedAt: Self.utcDate(2026, 8, 17, 12, 0)
        ))
        XCTAssertEqual(result.micros, 220_000)
    }

    func testTieredEffectiveBoundarySwitchesToTimeOfDay() {
        // 生效时刻本身（北京 8/17 00:00 = UTC 8/16 16:00）已按峰谷计价，
        // 且该小时是空闲档。
        let result = tieredCalculator().cost(for: event(
            model: "deepseek-v4-flash",
            input: 1_000_000,
            observedAt: Self.utcDate(2026, 8, 16, 16, 0)
        ))
        XCTAssertEqual(result.micros, 220_000)
    }

    func testTieredWeekendUsesOffPeakPriceEvenInPeakWindow() {
        // 2026-09-26 周六北京 10:00 = UTC 02:00：小时在高峰窗内，但周末整天空闲。
        let result = chinaCalendarTieredCalculator().cost(for: event(
            model: "deepseek-v4-flash",
            input: 1_000_000,
            observedAt: Self.utcDate(2026, 9, 26, 2, 0)
        ))
        XCTAssertEqual(result.micros, 220_000)
    }

    func testTieredStatutoryHolidayWeekdayUsesOffPeakPrice() {
        // 2026-10-01 国庆（周四）北京 10:00 = UTC 02:00：节假日整天空闲。
        let result = chinaCalendarTieredCalculator().cost(for: event(
            model: "deepseek-v4-flash",
            input: 1_000_000,
            observedAt: Self.utcDate(2026, 10, 1, 2, 0)
        ))
        XCTAssertEqual(result.micros, 220_000)
    }

    func testTieredWorkingDayStillUsesPeakPrice() {
        // 2026-09-24 周四北京 9:30 = UTC 01:30：正常高峰。
        let result = chinaCalendarTieredCalculator().cost(for: event(
            model: "deepseek-v4-flash",
            input: 1_000_000,
            observedAt: Self.utcDate(2026, 9, 24, 1, 30)
        ))
        XCTAssertEqual(result.micros, 440_000)
    }

    func testGrok46PricingKeysResolve() throws {
        let snapshot = try PricingSnapshot.loadBundled()
        let calculator = CostCalculator(snapshot: snapshot)
        let result = calculator.cost(for: event(model: "grok-4.6-build", input: 1_000_000, output: 1_000_000))
        XCTAssertEqual(result.source, .computed)
        XCTAssertEqual(result.micros, 8_000_000)
    }

    func testGrok47BuildUsesSameFlatPriceAsGrok47() throws {
        let snapshot = try PricingSnapshot.loadBundled()
        let calculator = CostCalculator(snapshot: snapshot)
        let build = calculator.cost(for: event(model: "grok-4.7-build", input: 1_000_000, output: 1_000_000))
        let base = calculator.cost(for: event(model: "grok-4.7", input: 1_000_000, output: 1_000_000))
        XCTAssertEqual(build.source, .computed)
        XCTAssertEqual(base.source, .computed)
        XCTAssertEqual(build.micros, 8_000_000)
        XCTAssertEqual(base.micros, build.micros)
        // 超过 200K 仍用这份平价，不改走上游 xai/grok-4.7 的长上下文档。
        let longPrompt = calculator.cost(for: event(model: "grok-4.7-build", input: 300_000))
        XCTAssertEqual(longPrompt.source, .computed)
        XCTAssertEqual(longPrompt.micros, 600_000)
    }

    func testGrokBuildSuffixUsesBaseCatalogPriceWithoutADedicatedKey() {
        let long = LongContextPricing(
            thresholdTokens: 200_000,
            rate: RateCard(inputPerMTok: 4, outputPerMTok: 12, cacheReadPerMTok: 1, cacheWrite5mPerMTok: nil, cacheWrite1hPerMTok: nil)
        )
        let snapshot = PricingSnapshot(
            snapshotVersion: "test",
            source: "litellm",
            models: [
                "xai/grok-4.9": ModelPricing(
                    inputPerMTok: 2, outputPerMTok: 6, cacheReadPerMTok: 0.5,
                    cacheWrite5mPerMTok: nil, cacheWrite1hPerMTok: nil, longContext: [long]
                ),
                "xai/grok": ModelPricing(
                    inputPerMTok: 1, outputPerMTok: 1, cacheReadPerMTok: 0,
                    cacheWrite5mPerMTok: 0, cacheWrite1hPerMTok: 0
                ),
            ]
        )
        let calculator = CostCalculator(snapshot: snapshot)
        let build = calculator.cost(for: event(model: "grok-4.9-build", input: 1_000_000, output: 1_000_000))
        let base = calculator.cost(for: event(model: "xai/grok-4.9", input: 1_000_000, output: 1_000_000))
        XCTAssertEqual(build.source, .computed)
        XCTAssertEqual(base.source, .computed)
        XCTAssertEqual(build.micros, base.micros)
        XCTAssertEqual(build.micros, 16_000_000)

        let fast = calculator.cost(for: event(model: "grok-4.9-build-fast", input: 1_000_000))
        XCTAssertEqual(fast.source, .unknown)
        let product = calculator.cost(for: event(model: "grok-build", input: 1_000_000))
        XCTAssertEqual(product.source, .unknown)
    }

    func testDedicatedGrokBuildPriceWinsOverTheBaseCard() {
        let snapshot = PricingSnapshot(
            snapshotVersion: "test",
            source: "litellm",
            models: [
                "xai/grok-4.9": ModelPricing(
                    inputPerMTok: 2, outputPerMTok: 6, cacheReadPerMTok: 0.5,
                    cacheWrite5mPerMTok: 0, cacheWrite1hPerMTok: 0
                ),
                "grok-4.9-build": ModelPricing(
                    inputPerMTok: 9, outputPerMTok: 9, cacheReadPerMTok: 0,
                    cacheWrite5mPerMTok: 0, cacheWrite1hPerMTok: 0
                ),
            ]
        )
        let calculator = CostCalculator(snapshot: snapshot)
        let result = calculator.cost(for: event(model: "grok-4.9-build", input: 1_000_000))
        XCTAssertEqual(result.source, .computed)
        XCTAssertEqual(result.micros, 9_000_000)
    }

    func testAntigravityClaudeEffortUsesBasePrice() {
        let snapshot = PricingSnapshot(snapshotVersion: "test", source: "litellm", models: [
            "anthropic/claude-sonnet-5-5": ModelPricing(
                inputPerMTok: 2, outputPerMTok: 10, cacheReadPerMTok: 0.2,
                cacheWrite5mPerMTok: 2.5, cacheWrite1hPerMTok: 4
            ),
            "mistral": ModelPricing(inputPerMTok: 1, outputPerMTok: 5, cacheReadPerMTok: nil,
                                    cacheWrite5mPerMTok: nil, cacheWrite1hPerMTok: nil)
        ])
        let calculator = CostCalculator(snapshot: snapshot)
        for model in ["agy/claude-sonnet-5-5-low", "claude-sonnet-5-5-medium",
                      "antigravity/claude-sonnet-5-5-tiered-high", "agy/claude-sonnet-5-5-max"] {
            let price = calculator.cost(for: event(model: model, input: 1000, output: 500, cacheRead: 1000, write5m: 100))
            XCTAssertEqual(price.micros, 7450, model)
            XCTAssertEqual(price.source, .computed, model)
        }
        XCTAssertEqual(calculator.cost(for: event(model: "mistral-medium", input: 1000)).source, .unknown)
    }

    func testGrokBuildUsageIsRepricedWhenTheBaseKeyChanges() {
        let affected = CostCalculator.usageKeysAffected(
            by: ["grok-4.7"],
            usedKeys: ["grok-4.7", "grok-4.7-build", "grok-4.7-build-fast", "grok-build", "claude-opus-4-8"]
        )
        XCTAssertEqual(affected, ["grok-4.7", "grok-4.7-build"])
    }
}
