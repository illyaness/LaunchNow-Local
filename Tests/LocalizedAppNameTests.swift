import Foundation

@main
struct LocalizedAppNameTests {
    static func main() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: root) }

        func fixture(_ localizations: [String: String]) throws -> URL {
            let id = UUID().uuidString
            let url = root.appendingPathComponent(id + ".app", isDirectory: true)
            let contents = url.appendingPathComponent("Contents", isDirectory: true)
            let resources = contents.appendingPathComponent("Resources", isDirectory: true)
            try manager.createDirectory(at: resources, withIntermediateDirectories: true)
            let info = ["CFBundleIdentifier": "example.names." + id, "CFBundleDevelopmentRegion": "en",
                        "CFBundlePackageType": "APPL", "CFBundleDisplayName": "", "CFBundleName": "ExamplePro"]
            let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            try plist.write(to: contents.appendingPathComponent("Info.plist"))
            for (language, strings) in localizations {
                let directory = resources.appendingPathComponent(language + ".lproj", isDirectory: true)
                try manager.createDirectory(at: directory, withIntermediateDirectories: false)
                try strings.write(to: directory.appendingPathComponent("InfoPlist.strings"), atomically: true,
                                  encoding: .utf8)
            }
            return url
        }

        let bilingual = try fixture([
            "en": #""CFBundleDisplayName" = "Paint";"#,
            "zh-Hans": #""CFBundleDisplayName" = "绘图"; "CFBundleName" = "画板";"#,
            "zh-Hant": #""CFBundleName" = "繪圖";"#,
            "zh": #""CFBundleName" = "通用";"#
        ])
        for region in ["zh-CN", "zh-Hans-CN", "zh-Hans", "zh-SG"] {
            precondition(localizedAppName(for: bilingual, preferredLanguages: [region, "en-US"]) == "绘图", region)
        }
        precondition(localizedAppName(for: bilingual, preferredLanguages: ["zh-TW", "en"]) == "繪圖")
        precondition(localizedAppName(for: bilingual, preferredLanguages: ["en-US", "zh-CN"]) == "Paint")
        let empty = try fixture([
            "zh-Hans": #""CFBundleDisplayName" = "  "; "CFBundleName" = "文稿";"#,
            "en": #""CFBundleDisplayName" = "Docs";"#
        ])
        precondition(localizedAppName(for: empty, preferredLanguages: ["zh-CN", "en"]) == "文稿")
        let noName = try fixture([
            "zh-Hans": #""CFBundleDisplayName" = "";"#,
            "fr": #""CFBundleName" = "Dessin";"#,
            "en": #""CFBundleName" = "Drawing";"#
        ])
        precondition(localizedAppName(for: noName, preferredLanguages: ["zh-CN", "fr", "en"]) == "Dessin")
        let brand = try fixture([:])
        precondition(localizedAppName(for: brand, preferredLanguages: ["zh-Hans-CN"]) == "ExamplePro")
        print("Localized app names, script and region matching, and fallback tests passed")
    }
}
