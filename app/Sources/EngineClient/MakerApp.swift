import Foundation

/// The printer maker's own iPhone app, for everything it can do beyond this app, like printing from anywhere.
public struct MakerApp: Equatable, Sendable {
    /// Name in the App Store
    public let name: String
    /// Fits on a narrow button
    public let shortName: String
    public let storeID: Int
    /// The app's identifier in the App Store. iOS opens an installed app with it.
    public let bundleID: String
    /// Web addresses the maker reserved for the app (its apple-app-site-association file). iOS opens the app with them, never a website.
    /// The app decides which of the maker's hosts it accepts, so all of them are tried in order.
    public let universalLinks: [URL]

    /// Works for every app: the store page shows "Open" when the app is installed and "Get" when not.
    public var store: URL { URL(string: "https://apps.apple.com/app/id\(storeID)")! }

    init(_ name: String, short: String, storeID: Int, bundleID: String, universalLinks: [String] = []) {
        self.name = name
        shortName = short
        self.storeID = storeID
        self.bundleID = bundleID
        self.universalLinks = universalLinks.compactMap(URL.init(string:))
    }

    /// The scheme bambu-handy:// known from other projects is refused by iOS (seen on an iPhone on 27.12.2026).
    public static let bambu = MakerApp("Bambu Handy", short: "Handy", storeID: 1_625_671_285, bundleID: "bbl.intl.bambulab.com", universalLinks: [
        "https://bambulab.com/en/bambuhandy/applink/", "https://www.bambulab.com/en/bambuhandy/applink/",
        "https://bambulab.cn/en/bambuhandy/applink/"
    ])

    /// Beginnings of Orca's model names. Makers that name the supported printers in the App Store get only those.
    /// Checked in the App Store on 27.12.2026.
    private static let others: [(models: [String], app: MakerApp)] = [
        (["Prusa "], MakerApp("Prusa", short: "Prusa", storeID: 6_477_531_937, bundleID: "com.prusa3d.connect")),
        (["Anycubic Kobra 2 Pro", "Anycubic Kobra 2 Plus", "Anycubic Kobra 2 Max", "Anycubic Kobra 3", "Anycubic Kobra S1", "Anycubic Kobra X"],
         MakerApp("Anycubic", short: "Anycubic", storeID: 1_662_443_263, bundleID: "com.zongwei.ACCloud.en", universalLinks: ["https://cloud-universe.anycubic.com/download/"])),
        (["Creality "], MakerApp("Creality Cloud", short: "Creality", storeID: 1_577_663_728, bundleID: "com.creality.cxsw.global")),
        (["Elegoo Centauri 2", "Elegoo Centauri Carbon 2"], MakerApp("ELEGOO Matrix", short: "Matrix", storeID: 6_745_138_636, bundleID: "com.elegoo.matrix")),
        (["Flashforge "], MakerApp("Flash Studio", short: "Flash", storeID: 6_756_779_254, bundleID: "com.flashforge.flashstudio", universalLinks: ["https://www.voxelshare.com/"])),
        (["Snapmaker "], MakerApp("Snapmaker", short: "Snapmaker", storeID: 6_670_739_251, bundleID: "com.snapmaker.lavaapp")),
        (["Qidi "], MakerApp("QIDI Maker", short: "QIDI", storeID: 6_757_949_896, bundleID: "qdt.intl.qidimaker.com")),
        (["Anker "], MakerApp("Anker Make", short: "Anker", storeID: 1_596_719_700, bundleID: "com.anker.AnkerMake")),
        (["Raise3D "], MakerApp("RaiseCloud", short: "RaiseCloud", storeID: 1_454_781_553, bundleID: "com.raise3d.raise"))
    ]

    /// nil when the model is unknown or its maker has no app, like most Klipper kits.
    public static func app(forModel model: String?) -> MakerApp? {
        guard let model else { return nil }
        if model.hasPrefix("Bambu Lab ") { return bambu }
        return others.first { $0.models.contains { model.hasPrefix($0) } }?.app
    }
}
