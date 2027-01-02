//
//  Localization.swift
//  MediaFetch
//
//  JSON language-pack localization (v1.2.0).
//
//  Architecture:
//  - `LanguagePack` is an immutable, Sendable value type.
//  - `LocalizationStore` holds the active fallback chain as an immutable
//    snapshot guarded by a lock, so any thread (services, error types,
//    SwiftUI views) can look up strings synchronously.
//  - `LocalizationManager` is the MainActor ObservableObject that owns the
//    pack list, the persisted selection, and import/export/remove.
//  - `LanguagePackValidator` is a pure function: untrusted JSON in,
//    validation report out. Language packs are data only; nothing in a
//    pack is ever executed or rendered as markup.
//

import Foundation
internal import SwiftUI
import Combine

// MARK: - Arguments and values

nonisolated enum LocalizationArgument: Sendable {
    case string(String)
    case int(Int)
    case double(Double)
}

nonisolated enum PluralCategory: String, CaseIterable, Sendable {
    case zero, one, two, few, many, other
}

nonisolated enum LocalizedStringValue: Sendable {
    case text(String)
    case plural([PluralCategory: String])

    /// All placeholder names used by this value (union across plural forms).
    var placeholderNames: Set<String> {
        switch self {
        case .text(let string):
            return LocalizationFormat.placeholderNames(in: string) ?? []
        case .plural(let forms):
            return forms.values.reduce(into: Set<String>()) { result, form in
                result.formUnion(LocalizationFormat.placeholderNames(in: form) ?? [])
            }
        }
    }
}

// MARK: - Plural rules (Unicode CLDR cardinal, integer counts)

/// CLDR cardinal plural selection for non-negative integer counts.
/// The rule table is owned by the app; language packs cannot declare
/// their own rules. Languages not listed here use `other` for every
/// count and produce a warning at import time.
nonisolated enum PluralRules {
    /// Whether v1 implements an exact CLDR rule for this language id.
    static func isSupported(languageID: String) -> Bool {
        rule(for: languageID) != nil
    }

    static func category(languageID: String, count: Int) -> PluralCategory {
        guard count >= 0, let rule = rule(for: languageID) else { return .other }
        return rule(count)
    }

    private static func rule(for languageID: String) -> ((Int) -> PluralCategory)? {
        let id = languageID.lowercased()
        let base = id.split(separator: "-").first.map(String.init) ?? id

        // Region variants whose rule differs from the base language.
        if id == "pt-pt" { return millionsRule(oneIsOne: true) }

        switch base {
        case "zh", "ja", "ko", "id", "ms", "th":
            return { _ in .other }
        case "en", "de", "nl", "sv", "da", "nb", "fi", "et", "el", "tr":
            return { $0 == 1 ? .one : .other }
        case "fr", "pt":
            return millionsRule(oneIsOne: false)
        case "es", "it":
            return millionsRule(oneIsOne: true)
        case "ru", "uk", "be":
            return { n in
                if n % 10 == 1 && n % 100 != 11 { return .one }
                if (2...4).contains(n % 10) && !(12...14).contains(n % 100) { return .few }
                return .many
            }
        case "pl":
            return { n in
                if n == 1 { return .one }
                if (2...4).contains(n % 10) && !(12...14).contains(n % 100) { return .few }
                return .many
            }
        case "cs", "sk":
            return { n in
                if n == 1 { return .one }
                if (2...4).contains(n) { return .few }
                return .other
            }
        case "hr", "sr", "bs":
            return { n in
                if n % 10 == 1 && n % 100 != 11 { return .one }
                if (2...4).contains(n % 10) && !(12...14).contains(n % 100) { return .few }
                return .other
            }
        case "sl":
            return { n in
                switch n % 100 {
                case 1: return .one
                case 2: return .two
                case 3, 4: return .few
                default: return .other
                }
            }
        case "ro":
            return { n in
                if n == 1 { return .one }
                if n == 0 || (2...19).contains(n % 100) { return .few }
                return .other
            }
        case "lt":
            return { n in
                if n % 10 == 1 && !(11...19).contains(n % 100) { return .one }
                if (2...9).contains(n % 10) && !(11...19).contains(n % 100) { return .few }
                return .other
            }
        case "lv":
            return { n in
                if n % 10 == 0 || (11...19).contains(n % 100) { return .zero }
                if n % 10 == 1 && n % 100 != 11 { return .one }
                return .other
            }
        case "he":
            return { n in
                if n == 1 { return .one }
                if n == 2 { return .two }
                if n != 0 && n % 10 == 0 { return .many }
                return .other
            }
        case "ar":
            return { n in
                if n == 0 { return .zero }
                if n == 1 { return .one }
                if n == 2 { return .two }
                if (3...10).contains(n % 100) { return .few }
                if (11...99).contains(n % 100) { return .many }
                return .other
            }
        case "cy":
            return { n in
                switch n {
                case 0: return .zero
                case 1: return .one
                case 2: return .two
                case 3: return .few
                case 6: return .many
                default: return .other
                }
            }
        case "ga":
            return { n in
                if n == 1 { return .one }
                if n == 2 { return .two }
                if (3...6).contains(n) { return .few }
                if (7...10).contains(n) { return .many }
                return .other
            }
        default:
            return nil
        }
    }

    /// fr/pt: `one` covers 0 and 1. es/it/pt-PT: `one` is exactly 1.
    /// All of them use `many` for exact millions.
    private static func millionsRule(oneIsOne: Bool) -> (Int) -> PluralCategory {
        { n in
            if oneIsOne ? n == 1 : (n == 0 || n == 1) { return .one }
            if n != 0 && n % 1_000_000 == 0 { return .many }
            return .other
        }
    }
}

// MARK: - Placeholder formatting

nonisolated enum LocalizationFormat {
    /// Placeholder names in a template, or `nil` if braces are unbalanced.
    /// `{{` and `}}` are literal-brace escapes.
    static func placeholderNames(in template: String) -> Set<String>? {
        var names: Set<String> = []
        var index = template.startIndex
        while index < template.endIndex {
            let character = template[index]
            if character == "{" {
                let next = template.index(after: index)
                if next < template.endIndex && template[next] == "{" {
                    index = template.index(after: next)
                    continue
                }
                guard let close = template[index...].firstIndex(of: "}") else { return nil }
                let name = String(template[template.index(after: index)..<close])
                guard isValidPlaceholderName(name) else { return nil }
                names.insert(name)
                index = template.index(after: close)
            } else if character == "}" {
                let next = template.index(after: index)
                guard next < template.endIndex && template[next] == "}" else { return nil }
                index = template.index(after: next)
            } else {
                index = template.index(after: index)
            }
        }
        return names
    }

    static func isValidPlaceholderName(_ name: String) -> Bool {
        guard let first = name.first, first.isLetter else { return false }
        return name.allSatisfy { $0.isLetter || $0.isNumber }
    }

    /// Substitutes `{name}` placeholders. Missing arguments are left as-is
    /// (never crashes); numbers are formatted with the given locale.
    static func format(
        _ template: String,
        arguments: [String: LocalizationArgument],
        locale: Locale
    ) -> String {
        var result = ""
        var index = template.startIndex
        while index < template.endIndex {
            let character = template[index]
            if character == "{" {
                let next = template.index(after: index)
                if next < template.endIndex && template[next] == "{" {
                    result.append("{")
                    index = template.index(after: next)
                    continue
                }
                guard let close = template[index...].firstIndex(of: "}") else {
                    result.append(contentsOf: template[index...])
                    break
                }
                let name = String(template[template.index(after: index)..<close])
                if let argument = arguments[name] {
                    result.append(render(argument, locale: locale))
                } else {
                    result.append("{\(name)}")
                }
                index = template.index(after: close)
            } else if character == "}" {
                let next = template.index(after: index)
                if next < template.endIndex && template[next] == "}" {
                    result.append("}")
                    index = template.index(after: next)
                } else {
                    result.append(character)
                    index = next
                }
            } else {
                result.append(character)
                index = template.index(after: index)
            }
        }
        return result
    }

    private static func render(_ argument: LocalizationArgument, locale: Locale) -> String {
        switch argument {
        case .string(let value):
            return value
        case .int(let value):
            return value.formatted(.number.locale(locale))
        case .double(let value):
            return value.formatted(.number.locale(locale))
        }
    }
}

// MARK: - Language pack

nonisolated struct LanguagePack: Sendable, Identifiable {
    let id: String
    let name: String
    let englishName: String?
    let direction: String
    let fallbackID: String?
    let version: String
    let author: String
    let packDescription: String?
    let homepage: String?
    let minAppVersion: String?
    let isBuiltIn: Bool
    let strings: [String: LocalizedStringValue]

    var locale: Locale { Locale(identifier: id) }
}

// MARK: - Store (thread-safe snapshot)

/// Holds the active fallback chain as one immutable snapshot.
/// The lock is held only to copy or replace the snapshot reference;
/// formatting happens after unlocking. `@unchecked Sendable` is safe
/// because every stored property is accessed under `lock` and the
/// snapshot itself is an immutable value type.
nonisolated final class LocalizationStore: @unchecked Sendable {
    private let lock = NSLock()
    private var chain: [LanguagePack] = []
    private var activeLanguageID: String = "zh-Hant"

    func install(chain: [LanguagePack], activeLanguageID: String) {
        lock.lock()
        self.chain = chain
        self.activeLanguageID = activeLanguageID
        lock.unlock()
    }

    var currentLanguageID: String {
        lock.lock()
        defer { lock.unlock() }
        return activeLanguageID
    }

    var currentLocale: Locale {
        Locale(identifier: currentLanguageID)
    }

    func string(_ key: String, arguments: [String: LocalizationArgument] = [:]) -> String {
        lock.lock()
        let snapshot = chain
        lock.unlock()

        for pack in snapshot {
            guard let value = pack.strings[key] else { continue }
            switch value {
            case .text(let template):
                return LocalizationFormat.format(template, arguments: arguments, locale: pack.locale)
            case .plural(let forms):
                let template: String?
                if case .int(let count)? = arguments["count"] {
                    let category = PluralRules.category(languageID: pack.id, count: count)
                    template = forms[category] ?? forms[.other]
                } else {
                    template = forms[.other]
                }
                if let template {
                    return LocalizationFormat.format(template, arguments: arguments, locale: pack.locale)
                }
            }
        }
        return key
    }
}

/// Global entry point for string lookup from any isolation domain.
nonisolated enum L10n {
    static let store = LocalizationStore()

    static func string(_ key: String, _ arguments: [String: LocalizationArgument] = [:]) -> String {
        store.string(key, arguments: arguments)
    }
}

// MARK: - Validation

nonisolated struct LanguagePackValidationReport: Sendable {
    var pack: LanguagePack?
    var errors: [String] = []
    var warnings: [String] = []
    var droppedKeys: [String] = []
    /// Fraction of reference keys present (0...1); 1 when no reference.
    var coverage: Double = 1

    var isAcceptable: Bool { pack != nil && errors.isEmpty }
}

nonisolated enum LanguagePackValidator {
    static let supportedSchemaVersion = 1
    static let maxFileBytes = 2 * 1024 * 1024
    static let maxKeys = 5000
    static let maxValueCharacters = 2000
    static let maxKeyCharacters = 120
    static let builtInIDs: Set<String> = ["zh-Hant", "en"]
    static let reservedIDs: Set<String> = ["system", "und"]

    /// Validates untrusted language-pack data. Structural problems reject
    /// the whole pack; per-string problems drop that key (it will fall
    /// back) and are reported as warnings.
    ///
    /// - Parameters:
    ///   - reference: the English reference pack used for coverage and
    ///     placeholder consistency; `nil` when validating built-ins.
    ///   - allowBuiltInID: true only when loading the app's own packs.
    static func validate(
        data: Data,
        reference: LanguagePack?,
        isBuiltIn: Bool,
        appVersion: String
    ) -> LanguagePackValidationReport {
        var report = LanguagePackValidationReport()

        guard data.count <= maxFileBytes else {
            report.errors.append(L10n.string("languagePack.error.tooLarge"))
            return report
        }
        guard let text = String(data: data, encoding: .utf8) else {
            report.errors.append(L10n.string("languagePack.error.notUTF8"))
            return report
        }
        guard let parsed = try? JSONSerialization.jsonObject(with: data),
              let root = parsed as? [String: Any] else {
            report.errors.append(L10n.string("languagePack.error.notJSONObject"))
            return report
        }

        // schemaVersion: strict integer (JSON true is not 1).
        guard let schemaRaw = root["schemaVersion"], isInteger(schemaRaw),
              let schemaVersion = (schemaRaw as? NSNumber)?.intValue else {
            report.errors.append(L10n.string("languagePack.error.invalidSchemaVersion"))
            return report
        }
        if schemaVersion > supportedSchemaVersion {
            report.errors.append(L10n.string("languagePack.error.schemaTooNew", ["version": .int(schemaVersion)]))
            return report
        }
        if schemaVersion < supportedSchemaVersion {
            report.warnings.append(L10n.string("languagePack.warning.schemaOld", ["version": .int(schemaVersion)]))
        }

        guard let language = root["language"] as? [String: Any],
              let rawID = language["id"] as? String,
              let name = language["name"] as? String, !name.isEmpty, name.count <= 60 else {
            report.errors.append(L10n.string("languagePack.error.missingLanguage"))
            return report
        }
        guard isAcceptableMetadata(name) else {
            report.errors.append(metadataError("language.name"))
            return report
        }
        if let englishName = language["englishName"] as? String, !isAcceptableMetadata(englishName) {
            report.errors.append(metadataError("language.englishName"))
            return report
        }
        guard let id = normalizedLanguageID(rawID) else {
            report.errors.append(L10n.string("languagePack.error.invalidLanguageID", ["id": .string(rawID)]))
            return report
        }
        if reservedIDs.contains(id) {
            report.errors.append(L10n.string("languagePack.error.reservedLanguageID", ["id": .string(id)]))
            return report
        }
        if !isBuiltIn && builtInIDs.contains(id) {
            report.errors.append(L10n.string("languagePack.error.overridesBuiltIn", ["id": .string(id)]))
            return report
        }

        let direction = (language["direction"] as? String) ?? "ltr"
        guard direction == "ltr" || direction == "rtl" else {
            report.errors.append(L10n.string("languagePack.error.invalidDirection"))
            return report
        }

        var fallbackID: String?
        if let rawFallback = language["fallback"] as? String {
            if let normalized = normalizedLanguageID(rawFallback), normalized != id {
                fallbackID = normalized
            } else {
                report.warnings.append(L10n.string("languagePack.warning.invalidFallback"))
            }
        } else if !isBuiltIn {
            fallbackID = "en"
        }

        guard let packInfo = root["pack"] as? [String: Any],
              let version = packInfo["version"] as? String, isVersionString(version),
              let author = packInfo["author"] as? String, !author.isEmpty, author.count <= 80 else {
            report.errors.append(L10n.string("languagePack.error.missingPackInfo"))
            return report
        }
        guard isAcceptableMetadata(author) else {
            report.errors.append(metadataError("pack.author"))
            return report
        }
        let packDescription = packInfo["description"] as? String
        if let packDescription, packDescription.count > 300 {
            report.errors.append(L10n.string("languagePack.error.descriptionTooLong"))
            return report
        }
        if let packDescription, !isAcceptableMetadata(packDescription) {
            report.errors.append(metadataError("pack.description"))
            return report
        }
        var homepage = packInfo["homepage"] as? String
        if let value = homepage, !isAcceptableMetadata(value) {
            report.errors.append(metadataError("pack.homepage"))
            return report
        }
        if let value = homepage, !value.hasPrefix("https://") {
            report.warnings.append(L10n.string("languagePack.warning.homepageNotHTTPS"))
            homepage = nil
        }
        let minAppVersion = packInfo["minAppVersion"] as? String
        if let minAppVersion, !isAcceptableMetadata(minAppVersion) {
            report.errors.append(metadataError("pack.minAppVersion"))
            return report
        }
        if let minAppVersion, compareVersions(minAppVersion, appVersion) == .orderedDescending {
            report.warnings.append(L10n.string("languagePack.warning.minAppVersion", ["version": .string(minAppVersion)]))
        }

        guard let rawStrings = root["strings"] as? [String: Any] else {
            report.errors.append(L10n.string("languagePack.error.missingStrings"))
            return report
        }
        guard rawStrings.count <= maxKeys else {
            report.errors.append(L10n.string("languagePack.error.tooManyKeys", ["max": .int(maxKeys)]))
            return report
        }

        for duplicate in duplicateStringKeys(in: text) {
            report.warnings.append(L10n.string("languagePack.warning.duplicateKey", ["key": .string(duplicate)]))
        }

        var strings: [String: LocalizedStringValue] = [:]
        for (key, rawValue) in rawStrings {
            guard isValidKey(key) else {
                report.droppedKeys.append(key)
                report.warnings.append(L10n.string("languagePack.warning.invalidKey", ["key": .string(key)]))
                continue
            }
            guard let value = parseValue(rawValue) else {
                report.droppedKeys.append(key)
                report.warnings.append(L10n.string("languagePack.warning.invalidValue", ["key": .string(key)]))
                continue
            }
            if let reference, let referenceValue = reference.strings[key],
               value.placeholderNames != referenceValue.placeholderNames {
                report.droppedKeys.append(key)
                report.warnings.append(L10n.string("languagePack.warning.placeholderMismatch", ["key": .string(key)]))
                continue
            }
            if let reference, reference.strings[key] == nil {
                report.warnings.append(L10n.string("languagePack.warning.unknownKey", ["key": .string(key)]))
                continue
            }
            strings[key] = value
        }

        if let reference, !reference.strings.isEmpty {
            let present = reference.strings.keys.filter { strings[$0] != nil }.count
            report.coverage = Double(present) / Double(reference.strings.count)
            if report.coverage < 0.8 {
                report.warnings.append(L10n.string("languagePack.warning.lowCoverage"))
            }
        }

        if !PluralRules.isSupported(languageID: id),
           strings.values.contains(where: { if case .plural = $0 { return true }; return false }) {
            report.warnings.append(L10n.string("languagePack.warning.pluralUnsupported"))
        }

        report.pack = LanguagePack(
            id: id,
            name: name,
            englishName: language["englishName"] as? String,
            direction: direction,
            fallbackID: fallbackID,
            version: version,
            author: author,
            packDescription: packDescription,
            homepage: homepage,
            minAppVersion: minAppVersion,
            isBuiltIn: isBuiltIn,
            strings: strings
        )
        return report
    }

    // MARK: Helpers

    private static func isInteger(_ value: Any) -> Bool {
        guard let number = value as? NSNumber else { return false }
        // Bool bridges to NSNumber with objCType "c".
        guard String(cString: number.objCType) != "c" else { return false }
        // JSON floating-point numbers such as `1.0` or `1e0` bridge to a
        // floating NSNumber even when their value is whole; reject them.
        guard !CFNumberIsFloatType(number) else { return false }
        return number.doubleValue == Double(number.intValue)
    }

    static func isVersionString(_ value: String) -> Bool {
        let parts = value.split(separator: ".")
        return parts.count == 3 && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
    }

    static func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let a = lhs.split(separator: ".").map { Int($0) ?? 0 }
        let b = rhs.split(separator: ".").map { Int($0) ?? 0 }
        for index in 0..<max(a.count, b.count) {
            let x = index < a.count ? a[index] : 0
            let y = index < b.count ? b[index] : 0
            if x != y { return x < y ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    /// BCP 47 structural validation + canonical casing.
    /// Returns `nil` for malformed or unknown language subtags.
    static func normalizedLanguageID(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.count <= 35 else { return nil }
        let subtags = trimmed.split(separator: "-").map(String.init)
        guard let language = subtags.first,
              (2...3).contains(language.count),
              language.allSatisfy({ $0.isLetter && $0.isASCII }) else { return nil }
        let knownLanguages = Set(Locale.LanguageCode.isoLanguageCodes.map(\.identifier))
        guard knownLanguages.contains(language.lowercased()) else { return nil }

        var normalized = [language.lowercased()]
        for subtag in subtags.dropFirst() {
            if subtag.count == 4 && subtag.allSatisfy({ $0.isLetter && $0.isASCII }) {
                normalized.append(subtag.prefix(1).uppercased() + subtag.dropFirst().lowercased())
            } else if (subtag.count == 2 && subtag.allSatisfy({ $0.isLetter && $0.isASCII }))
                        || (subtag.count == 3 && subtag.allSatisfy(\.isNumber)) {
                normalized.append(subtag.uppercased())
            } else {
                return nil
            }
        }
        return normalized.joined(separator: "-")
    }

    private static func isValidKey(_ key: String) -> Bool {
        guard key.count <= maxKeyCharacters else { return false }
        let segments = key.split(separator: ".", omittingEmptySubsequences: false)
        guard segments.count >= 2 else { return false }
        return segments.allSatisfy { segment in
            guard let first = segment.first, first.isLowercase, first.isASCII else { return false }
            return segment.allSatisfy { $0.isLetter || $0.isNumber }
        }
    }

    private static func parseValue(_ raw: Any) -> LocalizedStringValue? {
        if let string = raw as? String {
            guard isAcceptableText(string) else { return nil }
            return .text(string)
        }
        if let object = raw as? [String: Any] {
            var forms: [PluralCategory: String] = [:]
            for (name, rawForm) in object {
                guard let category = PluralCategory(rawValue: name),
                      let form = rawForm as? String,
                      isAcceptableText(form) else { return nil }
                forms[category] = form
            }
            guard forms[.other] != nil else { return nil }
            // Placeholder sets must agree across forms.
            let sets = forms.values.map { LocalizationFormat.placeholderNames(in: $0) }
            guard sets.allSatisfy({ $0 != nil }),
                  Set(sets.compactMap { $0 }).count <= 1 else { return nil }
            return .plural(forms)
        }
        return nil
    }

    private static func isAcceptableText(_ string: String) -> Bool {
        guard string.count <= maxValueCharacters else { return false }
        guard !hasForbiddenCharacters(string, allowingWhitespace: true) else { return false }
        guard LocalizationFormat.placeholderNames(in: string) != nil else { return false }
        return true
    }

    /// Rejects control characters (C0, DEL, C1) and bidi override/isolate
    /// characters. Translation strings may contain newline and tab; metadata
    /// fields are single-line and may not contain any control characters.
    private static func hasForbiddenCharacters(_ string: String, allowingWhitespace: Bool) -> Bool {
        for scalar in string.unicodeScalars {
            if scalar.value == 0x0A || scalar.value == 0x09 {
                if allowingWhitespace { continue }
                return true
            }
            if scalar.value < 0x20 || scalar.value == 0x7F || (0x80...0x9F).contains(scalar.value) {
                return true
            }
            if (0x202A...0x202E).contains(scalar.value) || (0x2066...0x2069).contains(scalar.value) {
                return true
            }
        }
        return false
    }

    private static func isAcceptableMetadata(_ string: String) -> Bool {
        !hasForbiddenCharacters(string, allowingWhitespace: false)
    }

    private static func metadataError(_ field: String) -> String {
        L10n.string("languagePack.error.invalidMetadata", ["field": .string(field)])
    }

    /// Lexical scan for duplicate keys inside the top-level `strings`
    /// object (JSONSerialization silently keeps the last value).
    static func duplicateStringKeys(in text: String) -> [String] {
        // Tokenize into strings and structural characters.
        var tokens: [String] = []
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            if character == "\"" {
                var value = ""
                var cursor = text.index(after: index)
                while cursor < text.endIndex {
                    let current = text[cursor]
                    if current == "\\" {
                        let escaped = text.index(after: cursor)
                        guard escaped < text.endIndex else { break }
                        value.append(text[escaped])
                        cursor = text.index(after: escaped)
                    } else if current == "\"" {
                        break
                    } else {
                        value.append(current)
                        cursor = text.index(after: cursor)
                    }
                }
                tokens.append("S:" + value)
                index = cursor < text.endIndex ? text.index(after: cursor) : cursor
            } else if "{}[]:,".contains(character) {
                tokens.append(String(character))
                index = text.index(after: index)
            } else {
                index = text.index(after: index)
            }
        }

        // Find "strings" : { ... } and collect keys at its first level.
        var duplicates: [String] = []
        var seen: Set<String> = []
        var position = 0
        while position + 2 < tokens.count {
            if tokens[position] == "S:strings" && tokens[position + 1] == ":" && tokens[position + 2] == "{" {
                var depth = 1
                var cursor = position + 3
                var expectingKey = true
                while cursor < tokens.count && depth > 0 {
                    let token = tokens[cursor]
                    if token == "{" || token == "[" {
                        depth += 1
                        expectingKey = false
                    } else if token == "}" || token == "]" {
                        depth -= 1
                    } else if depth == 1 && expectingKey && token.hasPrefix("S:") {
                        let key = String(token.dropFirst(2))
                        if seen.contains(key) && !duplicates.contains(key) {
                            duplicates.append(key)
                        }
                        seen.insert(key)
                        expectingKey = false
                    } else if depth == 1 && token == "," {
                        expectingKey = true
                    }
                    cursor += 1
                }
                break
            }
            position += 1
        }
        return duplicates
    }
}

// MARK: - Manager

@MainActor
final class LocalizationManager: ObservableObject {
    @Published private(set) var packs: [LanguagePack] = []
    /// Persisted selection: "system" or a BCP 47 language id.
    @Published private(set) var selectedID: String
    /// Language actually in effect after system resolution.
    @Published private(set) var activeID: String = "zh-Hant"
    /// Bumped on every language change so views reading `L10n` redraw.
    @Published private(set) var revision: Int = 0
    /// Set when the selected external pack was missing or invalid at load.
    @Published private(set) var loadWarning: String?

    private let defaults: UserDefaults
    /// File each loaded external pack came from (normally `<id>.json`, but
    /// hand-copied files may use another name).
    private var externalPackFiles: [String: URL] = [:]
    private static let selectionKey = "selectedLanguageID"

    var locale: Locale { Locale(identifier: activeID) }
    var referencePack: LanguagePack? { packs.first { $0.id == "en" } }
    var externalPacks: [LanguagePack] { packs.filter { !$0.isBuiltIn } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let saved = defaults.string(forKey: Self.selectionKey) {
            selectedID = saved
        } else {
            // First run of v1.2.0 (new install or upgrade): keep
            // Traditional Chinese instead of switching suddenly.
            selectedID = "zh-Hant"
            defaults.set(selectedID, forKey: Self.selectionKey)
        }
        reloadPacks()
        applySelection()
    }

    // MARK: Loading

    static var languagesDirectory: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return support.appendingPathComponent("MediaFetch/Languages", isDirectory: true)
    }

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.2.0"
    }

    func reloadPacks() {
        var loaded: [LanguagePack] = []
        for id in ["zh-Hant", "en"] {
            if let pack = loadBuiltInPack(id: id) {
                loaded.append(pack)
            }
        }
        let reference = loaded.first { $0.id == "en" }

        let directory = Self.languagesDirectory
        let files = ((try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil
        )) ?? [])
            .filter { $0.pathExtension.lowercased() == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        // Two files may declare the same language id; keep one pack per id
        // (preferring the canonical `<id>.json` written by import) so the
        // Settings picker never receives duplicate identifiers.
        var externalByID: [String: (pack: LanguagePack, file: URL)] = [:]
        for file in files {
            guard !Self.fileExceedsLimit(file),
                  let data = try? Data(contentsOf: file) else { continue }
            let report = LanguagePackValidator.validate(
                data: data, reference: reference, isBuiltIn: false, appVersion: appVersion
            )
            guard let pack = report.pack else { continue }
            let canonical = "\(pack.id).json"
            if let existing = externalByID[pack.id] {
                if file.lastPathComponent == canonical,
                   existing.file.lastPathComponent != canonical {
                    externalByID[pack.id] = (pack, file)
                }
            } else {
                externalByID[pack.id] = (pack, file)
            }
        }
        externalPackFiles = [:]
        for id in externalByID.keys.sorted() {
            guard let entry = externalByID[id] else { continue }
            loaded.append(entry.pack)
            externalPackFiles[id] = entry.file
        }
        packs = loaded
    }

    /// Checks a file's size on disk before reading it into memory.
    nonisolated private static func fileExceedsLimit(_ url: URL) -> Bool {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
            return false
        }
        return size > LanguagePackValidator.maxFileBytes
    }

    private func loadBuiltInPack(id: String) -> LanguagePack? {
        // The synchronized group may flatten resource subfolders, so look
        // the file up by name instead of assuming a Languages/ subfolder.
        let url = Bundle.main.url(forResource: id, withExtension: "json", subdirectory: "Languages")
            ?? Bundle.main.url(forResource: id, withExtension: "json")
        guard let url, !Self.fileExceedsLimit(url), let data = try? Data(contentsOf: url) else { return nil }
        return LanguagePackValidator.validate(
            data: data, reference: nil, isBuiltIn: true, appVersion: appVersion
        ).pack
    }

    // MARK: Selection

    func select(_ id: String) {
        selectedID = id
        defaults.set(id, forKey: Self.selectionKey)
        applySelection()
    }

    /// Resolves "system" against available packs using the user's
    /// preferred languages, exact tag first, then progressively shorter.
    func resolveSystemLanguage(preferred: [String] = Locale.preferredLanguages) -> String {
        let available = Set(packs.map(\.id))
        for candidate in preferred {
            var parts = candidate.split(separator: "-").map(String.init)
            while !parts.isEmpty {
                let tag = parts.joined(separator: "-")
                if let normalized = LanguagePackValidator.normalizedLanguageID(tag),
                   available.contains(normalized) {
                    return normalized
                }
                parts.removeLast()
            }
        }
        return "en"
    }

    private func applySelection() {
        loadWarning = nil
        var resolved = selectedID == "system" ? resolveSystemLanguage() : selectedID
        var fellBack = false
        if !packs.contains(where: { $0.id == resolved }) {
            // Selected external pack missing/invalid: fall back to
            // Traditional Chinese, keep the stored selection so restoring
            // the file re-activates it.
            fellBack = true
            resolved = "zh-Hant"
        }
        activeID = resolved
        L10n.store.install(chain: fallbackChain(startingAt: resolved), activeLanguageID: resolved)
        if fellBack {
            // Resolve the warning after installing the fallback chain so a
            // cold start never surfaces the raw localization key.
            loadWarning = L10n.string("settings.language.missingPackWarning")
        }
        revision += 1
    }

    /// A Picker needs a selection tag that exists in its list. When the
    /// stored external pack is missing, keep it in `selectedID` so restoring
    /// the file re-activates it, but show the fallback language that is
    /// actually active instead of leaving the Picker blank.
    nonisolated static func pickerSelectionID(
        selectedID: String,
        activeID: String,
        availableIDs: [String]
    ) -> String {
        let available = Set(availableIDs)
        if selectedID == "system" || available.contains(selectedID) {
            return selectedID
        }
        if available.contains(activeID) {
            return activeID
        }
        return availableIDs.first ?? "system"
    }

    var pickerSelectionID: String {
        Self.pickerSelectionID(selectedID: selectedID, activeID: activeID, availableIDs: packs.map(\.id))
    }

    /// Selected pack → declared fallback(s) → English (terminal).
    /// Cycle-safe via a visited set and a depth cap.
    func fallbackChain(startingAt id: String) -> [LanguagePack] {
        var chain: [LanguagePack] = []
        var visited: Set<String> = []
        var current: String? = id
        while let currentID = current, chain.count < 4, !visited.contains(currentID) {
            visited.insert(currentID)
            guard let pack = packs.first(where: { $0.id == currentID }) else { break }
            chain.append(pack)
            current = pack.fallbackID
        }
        if !visited.contains("en"), let english = packs.first(where: { $0.id == "en" }) {
            chain.append(english)
        }
        return chain
    }

    // MARK: Import / export / remove

    /// Reads a candidate pack file once and returns both the validation
    /// report and the exact bytes that were validated, so the import sheet
    /// never re-reads a file that could have changed in between.
    nonisolated static func readImportFile(
        at url: URL,
        reference: LanguagePack?,
        appVersion: String
    ) -> (report: LanguagePackValidationReport, data: Data?) {
        if fileExceedsLimit(url) {
            var report = LanguagePackValidationReport()
            report.errors.append(L10n.string("languagePack.error.tooLarge"))
            return (report, nil)
        }
        guard let data = try? Data(contentsOf: url) else {
            var report = LanguagePackValidationReport()
            report.errors.append(L10n.string("languagePack.error.unreadableFile"))
            return (report, nil)
        }
        let report = LanguagePackValidator.validate(
            data: data, reference: reference, isBuiltIn: false, appVersion: appVersion
        )
        return (report, data)
    }

    /// Validates a candidate pack file without installing it. The returned
    /// data is the exact bytes validated and should be passed to `install`.
    func validateImport(at url: URL) -> (report: LanguagePackValidationReport, data: Data?) {
        Self.readImportFile(at: url, reference: referencePack, appVersion: appVersion)
    }

    /// Installs a previously validated pack atomically. The file name is
    /// derived from the validated language id, never from the source name.
    @discardableResult
    func install(_ pack: LanguagePack, sourceData: Data) throws -> URL {
        let directory = Self.languagesDirectory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent("\(pack.id).json")
        try sourceData.write(to: destination, options: [.atomic])
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o644], ofItemAtPath: destination.path
        )
        reloadPacks()
        applySelection()
        return destination
    }


    /// Coverage of a pack against the English reference (1.0 for built-ins).
    func coverage(for pack: LanguagePack) -> Double {
        guard let reference = referencePack, !reference.strings.isEmpty else { return 1 }
        let present = reference.strings.keys.filter { pack.strings[$0] != nil }.count
        return Double(present) / Double(reference.strings.count)
    }

    /// Serializes a pack back to the JSON language-pack format for export.
    func exportData(for pack: LanguagePack) -> Data? { Self.exportData(for: pack) }

    nonisolated static func exportData(for pack: LanguagePack) -> Data? {
        var language: [String: Any] = [
            "id": pack.id, "name": pack.name, "direction": pack.direction
        ]
        if let englishName = pack.englishName { language["englishName"] = englishName }
        if let fallbackID = pack.fallbackID { language["fallback"] = fallbackID }
        var packInfo: [String: Any] = ["version": pack.version, "author": pack.author]
        if let packDescription = pack.packDescription { packInfo["description"] = packDescription }
        if let homepage = pack.homepage { packInfo["homepage"] = homepage }
        if let minAppVersion = pack.minAppVersion { packInfo["minAppVersion"] = minAppVersion }
        var strings: [String: Any] = [:]
        for (key, value) in pack.strings {
            switch value {
            case .text(let text): strings[key] = text
            case .plural(let forms):
                strings[key] = Dictionary(uniqueKeysWithValues: forms.map { ($0.key.rawValue, $0.value) })
            }
        }
        let root: [String: Any] = [
            "schemaVersion": 1, "language": language, "pack": packInfo, "strings": strings
        ]
        return try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
    }

    /// A translator template: every reference key with its English text,
    /// ready to rename and translate. See LANGUAGE_PACKS.md.
    func templateData() -> Data? {
        guard let reference = referencePack else { return nil }
        let template = LanguagePack(
            id: "ja", name: "日本語", englishName: "Japanese", direction: "ltr",
            fallbackID: "en", version: "1.0.0", author: "Your Name",
            packDescription: nil, homepage: nil, minAppVersion: nil,
            isBuiltIn: false, strings: reference.strings
        )
        return exportData(for: template)
    }

    func removeExternalPack(id: String) throws {
        let directory = Self.languagesDirectory
        let files = ((try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil
        )) ?? []).filter { $0.pathExtension.lowercased() == "json" }
        let reference = referencePack
        var removed = false
        for file in files {
            let matches: Bool
            if file == externalPackFiles[id] || file.lastPathComponent == "\(id).json" {
                matches = true
            } else {
                guard !Self.fileExceedsLimit(file),
                      let data = try? Data(contentsOf: file) else { continue }
                let report = LanguagePackValidator.validate(
                    data: data, reference: reference, isBuiltIn: false, appVersion: appVersion
                )
                matches = report.pack?.id == id
            }
            if matches {
                try FileManager.default.removeItem(at: file)
                removed = true
            }
        }
        guard removed else { throw CocoaError(.fileNoSuchFile) }
        if selectedID == id {
            selectedID = "system"
            defaults.set(selectedID, forKey: Self.selectionKey)
        }
        reloadPacks()
        applySelection()
    }
}
