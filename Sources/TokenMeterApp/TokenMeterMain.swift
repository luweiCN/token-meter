import AppKit
import TokenMeterCore

@main
@MainActor
enum TokenMeterMain {
    static func main() throws {
        if CommandLine.arguments.dropFirst().elementsEqual(["_check-resources"]) {
            try PackagedResources.checkCore()
            try PackagedResources.checkLocation(MonthHeatmapBand.resourceBundle)
            _ = MonthHeatmapBand.band(for: 1)
            return
        }

        let app = NSApplication.shared
        let delegate = AppDelegate()

        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
