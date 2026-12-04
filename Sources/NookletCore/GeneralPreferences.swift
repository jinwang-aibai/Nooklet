import Foundation

public enum AppLanguage: String, CaseIterable, Codable, Sendable {
    case system
    case simplifiedChinese = "zh-Hans"
    case english = "en"

    public func resolved(preferredLanguages: [String] = Locale.preferredLanguages) -> Self {
        guard self == .system else { return self }
        for identifier in preferredLanguages {
            switch Locale(identifier: identifier).language.languageCode?.identifier {
            case "zh": return .simplifiedChinese
            case "en": return .english
            default: continue
            }
        }
        return .simplifiedChinese
    }
}

public struct GeneralPreferences: Codable, Equatable, Sendable {
    public enum Theme: String, CaseIterable, Codable, Sendable {
        case system, black, white, custom
    }

    public enum InterfaceStyle: String, CaseIterable, Codable, Sendable {
        case classic, liquidGlass
    }

    public var interfaceStyle: InterfaceStyle = .classic
    public var language: AppLanguage = .system
    public var theme: Theme = .system
    public var customColor: UInt32 = 0x1656C8

    public init() {}

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        language = try values.decode(AppLanguage.self, forKey: .language)
        theme = try values.decode(Theme.self, forKey: .theme)
        customColor = try values.decode(UInt32.self, forKey: .customColor)
        interfaceStyle = try values.decodeIfPresent(InterfaceStyle.self, forKey: .interfaceStyle) ?? .classic
    }
}
