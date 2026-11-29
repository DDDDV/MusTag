import Foundation
import UniformTypeIdentifiers

enum AudioFormats: String, CaseIterable {
    case mp3, flac, m4a, wav, aiff, ogg, opus, wv, ape, dsf

    var usesAVFoundation: Bool {
        switch self {
        case .mp3, .flac, .m4a, .wav, .aiff: return true
        default: return false
        }
    }

    var extensions: [String] { self == .aiff ? ["aiff", "aif"] : [rawValue] }
    static let fileExtensions = allCases.flatMap(\.extensions)
    private static let byExtension = Dictionary(uniqueKeysWithValues:
        allCases.flatMap { format in format.extensions.map { ($0, format) } })

    static func format(forExtension ext: String) -> Self? { byExtension[ext.lowercased()] }
    static func supports(_ ext: String) -> Bool { format(forExtension: ext) != nil }
    static let names = allCases.map { $0.rawValue.uppercased() }
    static let english = names.joined(separator: ", ")
    static let chinese = names.joined(separator: "、")
    static var summary: String {
        L10n.text("\(allCases.count) audio formats", "\(allCases.count) 种音频格式")
    }
    static let accept = fileExtensions.map { "." + $0 }.joined(separator: ",")
    static let extensionPattern = fileExtensions.joined(separator: "|")
    static var chooseFiles: String {
        L10n.text("Choose \(english) audio files.", "请选择 \(chinese) 音频文件。")
    }
    static let documentTypes = fileExtensions.flatMap { UTType.types(tag: $0, tagClass: .filenameExtension, conformingTo: .audio) }
}
