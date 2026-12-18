import Foundation

public func localizedAppName(for bundleURL: URL) -> String {
    localizedAppName(for: bundleURL, preferredLanguages: Locale.preferredLanguages)
}

func localizedAppName(for bundleURL: URL, preferredLanguages: [String]) -> String {
    let filename = bundleURL.deletingPathExtension().lastPathComponent
    guard let bundle = Bundle(url: bundleURL) else { return filename }
    if let special = specialCaseNameIfAny(for: bundle) { return special }

    // Let Foundation match regions and scripts (e.g. zh-CN → zh-Hans, zh-TW → zh-Hant).
    // A localization may contain UI resources but no app name. In that case try
    // the next preferred language without assuming that English is always second.
    let available = bundle.localizations
    let preferences = preferredLanguages + [bundle.developmentLocalization, "en"].compactMap { $0 }
    var tried = Set<String>()
    for start in preferences.indices {
        let matches = Bundle.preferredLocalizations(from: available, forPreferences: Array(preferences[start...]))
        for language in matches where tried.insert(language).inserted {
            guard let url = bundle.url(forResource: "InfoPlist", withExtension: "strings",
                                       subdirectory: nil, localization: language),
                  let data = try? Data(contentsOf: url),
                  let values = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
            else { continue }
            if let name = displayName(in: values) { return name }
        }
    }

    if let name = displayName(in: bundle.localizedInfoDictionary) ?? displayName(in: bundle.infoDictionary) {
        return name
    }
    if let name = try? bundleURL.resourceValues(forKeys: [.localizedNameKey]).localizedName, !name.isEmpty {
        return name
    }
    let filesystemName = FileManager.default.displayName(atPath: bundleURL.path)
    return filesystemName.isEmpty ? filename : filesystemName
}

private func displayName(in info: [String: Any]?) -> String? {
    for key in ["CFBundleDisplayName", "CFBundleName"] {
        if let name = info?[key] as? String, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return name
        }
    }
    return nil
}

private func specialCaseNameIfAny(for bundle: Bundle) -> String? {
    guard let bid = bundle.bundleIdentifier else { return nil }
    switch bid {
    case "io.github.illyaness.LaunchNowLocal":
        // 1.9.3 has no localized bundle name. Distinguish it from the Chinese build
        // without changing the installed app or the path used to save its position.
        guard bundle.infoDictionary?["CFBundleShortVersionString"] as? String == "1.9.3" else { return nil }
        return NSLocalizedString("PreviousLocalVersion", value: "LaunchNow Local", comment: "")
    case "com.apple.Safari":
        return NSLocalizedString("Safari", comment: "Safari")
    case "com.apple.iWork.Pages":
        return NSLocalizedString("Pages", comment: "Pages")
    case "com.apple.iWork.Numbers":
        return NSLocalizedString("Numbers", comment: "Numbers")
    case "com.apple.iWork.Keynote":
        return NSLocalizedString("Keynote", comment: "Keynote")
    default:
        return nil
    }
}
