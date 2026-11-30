import Foundation
import TokenMeterCore

enum AgentBrandAssets {
    struct Asset: Decodable {
        let viewBox: [CGFloat]?
        let paths: [SVGMarkPath]?
        let pngBase64: String?
    }

    // T3 Code 的产品标由菜单栏与桌面额度报告共用。
    static let entries: [String: Asset] = {
        let bundle = PackagedResources.load("TokenMeter_TokenMeterApp", swiftPM: .module)
        guard let url = bundle.url(forResource: "agent-brand-assets", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: Asset].self, from: data)) ?? [:]
    }()
}
