#if os(iOS)
import EngineClient
import UIKit

@MainActor
extension MakerApp {
    /// Opens the installed app, otherwise its App Store page. False if iOS refused everything.
    func open() async -> Bool {
        if await openInstalled() { return true }
        for link in universalLinks where await UIApplication.shared.open(link, options: [.universalLinksOnly: true]) { return true }
        return await UIApplication.shared.open(store)
    }

    /// Most makers offer no address that opens their app. iOS can do it by identifier, but Apple does not document the call.
    /// That rules out the App Store for this app. Everything is looked up at run time, so if a later iOS drops it, the store page opens instead.
    private func openInstalled() async -> Bool {
        let current = NSSelectorFromString("defaultWorkspace"), open = NSSelectorFromString("openApplicationWithBundleID:")
        guard let type = NSClassFromString("LSApplicationWorkspace") as? NSObject.Type, type.responds(to: current),
              let workspace = type.perform(current)?.takeUnretainedValue() as? NSObject, workspace.responds(to: open),
              let method = workspace.method(for: open) else { return false }
        typealias Open = @convention(c) (NSObject, Selector, NSString) -> ObjCBool
        guard unsafeBitCast(method, to: Open.self)(workspace, open, bundleID as NSString).boolValue else { return false }
        // Trust it only once iOS really leaves this app.
        for _ in 0..<20 {
            if UIApplication.shared.applicationState != .active { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }
}
#endif
