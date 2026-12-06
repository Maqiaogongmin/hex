import Foundation

/// Finds the committed Rime data in whichever bundle the shared keyboard code is built into:
/// the app (`HEXMobile`), the keyboard extension (`HEXKeyboard`), or the test bundle.
///
/// The Rime data is copied as a folder reference named `RimeData`, so its `build/` folder keeps
/// the layout `prebuilt_data_dir` expects. `Bundle.module` is SwiftPM-only and does not exist
/// here.
enum ChineseRimeResources {
    private final class BundleToken {}

    static var rimeDataURL: URL? {
        for bundle in [Bundle(for: BundleToken.self), .main] {
            if let url = bundle.url(forResource: "RimeData", withExtension: nil),
               FileManager.default.fileExists(atPath: url.appendingPathComponent("VERSION").path) {
                return url
            }
            if let url = bundle.resourceURL?.appendingPathComponent("RimeData"),
               FileManager.default.fileExists(atPath: url.appendingPathComponent("VERSION").path) {
                return url
            }
        }
        return nil
    }
}
