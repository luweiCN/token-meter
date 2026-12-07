import AppKit
import XCTest
@testable import TokenMeterApp

final class MenuBarProviderNameTests: XCTestCase {
    func testAntigravityAgentUsesFullProductName() {
        XCTAssertEqual(MenuBarProviderName.label("antigravity-cli"), "Antigravity CLI")
    }

    func testGrokLabel() {
        XCTAssertEqual(MenuBarProviderName.label("grok"), "Grok Build")
    }

    func testBrandAssetsCoverSupportedAgents() {
        let branded = ["claude-code", "codex", "opencode", "grok", "antigravity-cli", "openclaw", "hermes"]
        for id in branded {
            XCTAssertNotNil(AgentBrandIcon.icon(for: id), id)
        }
        let unmarked = ["omp", "reasonix", "dsh", "qwen-code",
                        "qoder-cli", "qoder-desktop", "workbuddy", "gemini-cli", "not-an-agent"]
        for id in unmarked {
            XCTAssertNil(AgentBrandIcon.icon(for: id), id)
        }
    }

    func testSVGPathReadsTheCommandsTheseLogosUse() {
        let square = SVGPathParser.path(from: "M0 0H10V10H0Z")
        XCTAssertEqual(square.boundingRect, CGRect(x: 0, y: 0, width: 10, height: 10))

        let implicit = SVGPathParser.path(from: "M0 0 10 0 10 10 0 10Z")
        XCTAssertEqual(implicit.boundingRect, CGRect(x: 0, y: 0, width: 10, height: 10))

        let relative = SVGPathParser.path(from: "m2 3 h4 v5 h-4 z")
        XCTAssertEqual(relative.boundingRect, CGRect(x: 2, y: 3, width: 4, height: 5))

        let curve = SVGPathParser.path(from: "M0 0c10 0 10 10 0 10")
        XCTAssertEqual(curve.boundingRect.origin.x, 0, accuracy: 0.01)
        XCTAssertEqual(curve.boundingRect.origin.y, 0, accuracy: 0.01)
        XCTAssertGreaterThan(curve.boundingRect.width, 7)
        XCTAssertLessThanOrEqual(curve.boundingRect.width, 10.01)
        XCTAssertEqual(curve.boundingRect.height, 10, accuracy: 0.01)
    }

    func testCopiedBrandPathsStayInsideTheirViewBox() {
        let ids = ["claude-code", "codex", "opencode", "grok", "hermes"]
        for id in ids {
            guard case .vector(let mark) = AgentBrandIcon.icon(for: id) else {
                return XCTFail(id)
            }
            for item in mark.paths {
                let bounds = item.path.boundingRect
                XCTAssertFalse(bounds.isNull || bounds.isEmpty, id)
                XCTAssertTrue(mark.viewBox.intersects(bounds), "\(id) \(bounds) misses \(mark.viewBox)")
                XCTAssertLessThan(bounds.width, mark.viewBox.width * 2 + 32, id)
                XCTAssertLessThan(bounds.height, mark.viewBox.height * 2 + 32, id)
            }
        }

        guard case .vector(let claude) = AgentBrandIcon.icon(for: "claude-code") else {
            return XCTFail("claude")
        }
        XCTAssertEqual(claude.paths[0].fillLight, 0xD97757)
        XCTAssertEqual(claude.paths[0].fillDark, 0xD97757)
        XCTAssertFalse(claude.paths[0].evenOdd)

        guard case .vector(let codex) = AgentBrandIcon.icon(for: "codex") else {
            return XCTFail("codex")
        }
        XCTAssertTrue(codex.paths[0].evenOdd)
        XCTAssertEqual(codex.paths[0].fillDark, 0xFFFFFF)

        guard case .vector(let openCode) = AgentBrandIcon.icon(for: "opencode") else {
            return XCTFail("opencode")
        }
        XCTAssertEqual(openCode.paths.map(\.fillLight), [0xCFCECD, 0x211E1E])
        XCTAssertEqual(openCode.paths.map(\.fillDark), [0x4B4646, 0xF1ECEC])
        let frame = openCode.paths[1].path.boundingRect
        XCTAssertEqual(frame, CGRect(x: 0, y: 0, width: 32, height: 40))
    }

    func testAntigravityMarkIsTheT3ArchImage() {
        guard case .raster(let data) = AgentBrandIcon.icon(for: "antigravity-cli") else {
            return XCTFail("antigravity-cli")
        }
        let image = NSImage(data: data)
        let rep = image?.representations.first
        XCTAssertEqual(rep?.pixelsWide, 128)
        XCTAssertEqual(rep?.pixelsHigh, 128)
    }

    func testOpenClawMarkFillsTheSameSlot() {
        guard case .raster(let data) = AgentBrandIcon.icon(for: "openclaw") else {
            return XCTFail("openclaw")
        }
        let rep = NSBitmapImageRep(data: data)
        let width = rep?.pixelsWide ?? 0
        let height = rep?.pixelsHigh ?? 0
        XCTAssertGreaterThan(width, 0)
        XCTAssertEqual(width, height)
        var minX = width, minY = height, maxX = 0, maxY = 0
        for y in 0..<height {
            for x in 0..<width {
                guard (rep?.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.05 else { continue }
                minX = min(minX, x)
                minY = min(minY, y)
                maxX = max(maxX, x)
                maxY = max(maxY, y)
            }
        }
        XCTAssertLessThan(minX, width / 8)
        XCTAssertLessThan(minY, height / 8)
        XCTAssertGreaterThan(maxX, width * 7 / 8)
        XCTAssertGreaterThan(maxY, height * 7 / 8)
        let mid = width / 2
        XCTAssertGreaterThan(rep?.colorAt(x: mid, y: mid)?.redComponent ?? 0, 0.5)
    }

    func testHermesMarkHasTransparentCornersAndThemeColors() throws {
        guard case .vector(let mark) = AgentBrandIcon.icon(for: "hermes") else {
            return XCTFail("hermes")
        }
        XCTAssertEqual(mark.paths.count, 1)
        let portrait = try XCTUnwrap(mark.paths.first)
        XCTAssertEqual(portrait.fillLight, 0x000000)
        XCTAssertEqual(portrait.fillDark, 0xFFFFFF)
        XCTAssertTrue(portrait.path.contains(CGPoint(x: 12, y: 1.5)))
        XCTAssertLessThan(portrait.path.boundingRect.maxY, 23)
        for x in [0.25, 23.75] {
            for y in [0.25, 23.75] {
                XCTAssertFalse(portrait.path.contains(CGPoint(x: x, y: y)))
            }
        }
    }
}
