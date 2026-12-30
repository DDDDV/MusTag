import Foundation
import Security

/// Remove the retired provider's settings without ever reading its credential.
enum LegacyRecognitionCleanup {
    static func run(preferences: UserDefaults = .standard,
                    delete: (CFDictionary) -> OSStatus = SecItemDelete) {
        let completed = "didRemoveLegacyRecognitionCredential"
        guard !preferences.bool(forKey: completed) else { return }
        preferences.removeObject(forKey: "recognitionProvider")
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "MusTag.AcoustID",
            kSecAttrAccount as String: "application-key",
            kSecAttrSynchronizable as String: false
        ]
        let status = delete(query as CFDictionary)
        // Retry on a later launch if the keychain was unavailable.
        if status == errSecSuccess || status == errSecItemNotFound {
            preferences.set(true, forKey: completed)
        }
    }

    // Older library indexes persisted localized errors alongside editable drafts.
    static func isObsoleteNotice(_ message: String) -> Bool {
        message.hasPrefix("AcoustID ") || message.hasPrefix("The AcoustID ") ||
        message.hasPrefix("Best similarity is below ") || message.hasPrefix("最高相似度低于 ") ||
        message.hasPrefix("Several matches share the highest similarity.") || message.hasPrefix("存在多个最高相似度匹配") ||
        message.hasPrefix("No match found. Try another recognition provider") || message.hasPrefix("未找到匹配，可切换识别服务") ||
        message == "Cannot start fingerprinting." || message == "无法开始计算指纹。" ||
        message == "Fingerprint calculation failed." || message == "指纹计算失败。" ||
        message == "This file did not produce a usable audio fingerprint." || message == "此文件无法生成有效音频指纹。"
    }
}
