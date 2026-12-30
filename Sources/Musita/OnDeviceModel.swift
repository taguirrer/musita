#if canImport(FoundationModels)
import FoundationModels
#endif

/// The language model built into macOS 26, which rewrites dictations in a style and sums up replies.
enum OnDeviceModel {
    static var isAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), case .available = SystemLanguageModel.default.availability { return true }
        #endif
        return false
    }
}
