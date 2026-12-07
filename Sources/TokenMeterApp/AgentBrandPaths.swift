import Foundation
#if os(macOS)
import TokenMeterCore
#endif

enum AgentBrandAssets {
    struct Asset: Decodable {
        let viewBox: [CGFloat]?
        let paths: [SVGMarkPath]?
        let pngBase64: String?
    }

    static let entries: [String: Asset] = {
        #if os(macOS)
        let bundle = PackagedResources.load("TokenMeter_TokenMeterApp", swiftPM: .module)
        #else
        let bundle = Bundle.main
        #endif
        guard let url = bundle.url(forResource: "agent-brand-assets", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: Asset].self, from: data)) ?? [:]
    }()
}
