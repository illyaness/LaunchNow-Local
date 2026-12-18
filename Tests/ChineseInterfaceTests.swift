import AppKit
import Foundation

@main
struct ChineseInterfaceTests {
    static func main() throws {
        let bundle = Bundle.main
        precondition(InterfaceText.isSimplifiedChinese, "\(bundle.preferredLocalizations)")
        precondition(InterfaceText.displayName == "启动台")
        precondition(bundle.object(forInfoDictionaryKey: "CFBundleName") as? String == "启动台")
        precondition(InterfaceText.folderLabel("/Applications") == "应用程序")
        precondition(InterfaceText.folderLabel("/Custom/Apps") == "/Custom/Apps")
        precondition(InterfaceText.errorDetail(CocoaError(.fileReadNoPermission)).contains("权限"))
        precondition(InterfaceText.errorDetail(POSIXError(.EBUSY)).contains("使用"))
        let unknown = NSError(domain: "Test", code: 422, userInfo: [NSLocalizedDescriptionKey: "Bad request"])
        precondition(InterfaceText.errorDetail(unknown) == "错误代码 422")

        let file = URL(fileURLWithPath: "/Synthetic/Example.app")
        let app = AppInfo(name: "示例", icon: NSImage(size: NSSize(width: 1, height: 1)), url: file)
        precondition(app.id == file.path && app.searchableNames.contains("示例") && app.searchableNames.contains("example"))

        let manager = FileManager.default
        let legacy = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".app")
        let contents = legacy.appendingPathComponent("Contents", isDirectory: true)
        try manager.createDirectory(at: contents, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: legacy) }
        let previous = ["CFBundleIdentifier": "io.github.illyaness.LaunchNowLocal",
                        "CFBundleShortVersionString": "1.9.3", "CFBundleName": "LaunchNow Local",
                        "CFBundlePackageType": "APPL"]
        let info = try PropertyListSerialization.data(fromPropertyList: previous, format: .xml, options: 0)
        try info.write(to: contents.appendingPathComponent("Info.plist"))
        precondition(localizedAppName(for: legacy) == "启动台（旧版）")

        // Catch accidentally untranslated views, including sheets that are usually closed.
        let keyPattern = try NSRegularExpression(pattern: #"NSLocalizedString\(\s*"([^"]+)""#)
        var keys: Set<String> = ["Import", "Export", "AddHiddenApps", "VersionLabel", "BackupPrefix"]
        let sources = try FileManager.default.contentsOfDirectory(atPath: "LaunchNow")
        for file in sources where file.hasSuffix(".swift") {
            let source = try String(contentsOfFile: "LaunchNow/" + file, encoding: .utf8) as NSString
            for match in keyPattern.matches(in: source as String, range: NSRange(location: 0, length: source.length)) {
                keys.insert(source.substring(with: match.range(at: 1)))
            }
        }
        precondition(keys.count > 60)
        for key in keys {
            let text = bundle.localizedString(forKey: key, value: nil, table: nil)
            precondition(text.range(of: #"\p{Han}"#, options: .regularExpression) != nil, "Missing translation for \(key)")
            precondition(!text.contains("LaunchNow"), "Untranslated title in \(key)")
        }
        print("Chinese app name, \(keys.count) UI keys, errors, paths and bilingual search passed")
    }
}
