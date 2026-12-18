import Foundation

enum InterfaceText {
    static let displayName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
        ?? ProcessInfo.processInfo.processName
    static let isSimplifiedChinese = Bundle.main.preferredLocalizations.first == "zh-Hans"

    // Only labels are translated. Scanning, search and saved preferences use the original path.
    static func folderLabel(_ path: String) -> String {
        guard isSimplifiedChinese else { return path }
        switch path {
        case "/Applications": return NSLocalizedString("ApplicationsFolder", comment: "")
        case NSHomeDirectory() + "/Applications": return NSLocalizedString("UserApplicationsFolder", comment: "")
        case "/System/Applications": return NSLocalizedString("SystemApplicationsFolder", comment: "")
        case "/System/Cryptexes/App/System/Applications":
            return NSLocalizedString("ExtraSystemApplicationsFolder", comment: "")
        default: return path
        }
    }

    static func errorDetail(_ error: Error) -> String {
        guard isSimplifiedChinese else { return error.localizedDescription }
        // Avoid exposing untranslated framework errors or file paths in a Chinese alert.
        let failure = error as NSError
        if failure.domain == NSCocoaErrorDomain {
            switch CocoaError.Code(rawValue: failure.code) {
            case .fileReadNoSuchFile, .fileNoSuchFile:
                return NSLocalizedString("BackupMissing", comment: "")
            case .fileReadCorruptFile, .fileReadUnsupportedScheme:
                return NSLocalizedString("LayoutInvalid", comment: "")
            case .fileWriteFileExists: return NSLocalizedString("BackupExists", comment: "")
            case .fileReadNoPermission, .fileWriteNoPermission, .fileWriteVolumeReadOnly:
                return NSLocalizedString("StorageAccess", comment: "")
            case .fileWriteOutOfSpace: return NSLocalizedString("StorageFull", comment: "")
            default: break
            }
        } else if failure.domain == NSPOSIXErrorDomain {
            switch Int32(clamping: failure.code) {
            case EBUSY: return NSLocalizedString("BackupBusy", comment: "")
            case ENOSPC: return NSLocalizedString("StorageFull", comment: "")
            case EACCES, EPERM, EROFS: return NSLocalizedString("StorageAccess", comment: "")
            case EEXIST: return NSLocalizedString("BackupExists", comment: "")
            case ENOENT: return NSLocalizedString("BackupMissing", comment: "")
            default: break
            }
        }
        return String(format: NSLocalizedString("StorageFailureCode", comment: ""), failure.code)
    }
}
