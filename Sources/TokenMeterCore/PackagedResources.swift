import Foundation

package enum PackagedResources {
    static let core = load("TokenMeter_TokenMeterCore", swiftPM: .module)

    package static func load(_ name: String, swiftPM: @autoclosure () -> Bundle) -> Bundle {
        // SwiftPM toolchains differ in where their generated accessor looks for an installed bundle.
        let url = Bundle.main.resourceURL?.appendingPathComponent(name + ".bundle", isDirectory: true)
        return url.flatMap(Bundle.init(url:)) ?? swiftPM()
    }

    package static func checkLocation(_ bundle: Bundle) throws {
        guard let resources = Bundle.main.resourceURL,
              bundle.bundleURL.deletingLastPathComponent().standardizedFileURL.path == resources.standardizedFileURL.path
        else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: bundle.bundlePath])
        }
    }

    package static func checkCore() throws {
        try checkLocation(core)
        _ = ProviderConfigLoader.defaultConfig()
        try PricingSnapshot.loadBundled().validate(minimumModelCount: PricingSnapshotUpdater.minimumRemoteModelCount)
    }
}
