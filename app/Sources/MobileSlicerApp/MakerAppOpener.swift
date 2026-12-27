#if os(iOS)
import EngineClient
import UIKit

@MainActor
extension MakerApp {
    /// Directly where the maker allows it, otherwise through the App Store. False if iOS refused everything.
    func open() async -> Bool {
        if let scheme, await UIApplication.shared.open(scheme) { return true }
        if let universalLink, await UIApplication.shared.open(universalLink, options: [.universalLinksOnly: true]) { return true }
        return await UIApplication.shared.open(store)
    }
}
#endif
