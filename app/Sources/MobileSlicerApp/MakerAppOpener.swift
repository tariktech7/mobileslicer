#if os(iOS)
import EngineClient
import UIKit

@MainActor
extension MakerApp {
    /// Directly where the maker allows it, otherwise through the App Store. False if iOS refused everything.
    func open() async -> Bool {
        for link in universalLinks where await UIApplication.shared.open(link, options: [.universalLinksOnly: true]) { return true }
        return await UIApplication.shared.open(store)
    }
}
#endif
