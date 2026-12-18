// SPDX-License-Identifier: GPL-3.0-only

import Foundation

public enum RuleTier: String, Sendable, Equatable, Decodable, Comparable {
    case safe
    case optional
    case repair

    private var rank: Int {
        switch self {
        case .safe: return 0
        case .optional: return 1
        case .repair: return 2
        }
    }

    public static func < (lhs: RuleTier, rhs: RuleTier) -> Bool {
        lhs.rank < rhs.rank
    }
}

public enum AdapterKind: String, Sendable, Equatable, Decodable {
    case statelessSigtermRespawn = "stateless_sigterm_respawn"
    case gracefulQuitReopen = "graceful_quit_reopen"
    case synologyFailClosedQuit = "synology_fail_closed_quit"
}

public struct RuleOSRequirement: Sendable, Equatable, Decodable {
    public let min: String

    public init(min: String) {
        self.min = min
    }
}

public struct RuleProcessSpec: Sendable, Equatable, Decodable {
    public let role: String
    public let relExec: String?
    public let exactSystemPath: String?
    public let signingId: String?
    public let onRefresh: ProcessRefreshAction

    public init(
        role: String,
        relExec: String? = nil,
        exactSystemPath: String? = nil,
        signingId: String? = nil,
        onRefresh: ProcessRefreshAction
    ) {
        self.role = role
        self.relExec = relExec
        self.exactSystemPath = exactSystemPath
        self.signingId = signingId
        self.onRefresh = onRefresh
    }
}

public struct RuleIdentity: Sendable, Equatable, Decodable {
    public let bundleId: String
    public let altBundleIds: [String]?
    public let teamId: String?
    public let applePlatform: Bool?
    public let processes: [RuleProcessSpec]

    public init(
        bundleId: String,
        altBundleIds: [String]? = nil,
        teamId: String? = nil,
        applePlatform: Bool? = nil,
        processes: [RuleProcessSpec]
    ) {
        self.bundleId = bundleId
        self.altBundleIds = altBundleIds
        self.teamId = teamId
        self.applePlatform = applePlatform
        self.processes = processes
    }

    public var isApplePlatform: Bool {
        applePlatform == true
    }

    public var allBundleIDs: [String] {
        [bundleId] + (altBundleIds ?? [])
    }
}

public struct RuleI18nEntry: Sendable, Equatable, Decodable {
    public let name: String
    public let subtitle: String
    public let impactNote: String

    public init(name: String, subtitle: String, impactNote: String) {
        self.name = name
        self.subtitle = subtitle
        self.impactNote = impactNote
    }
}

public struct TargetRule: Sendable, Equatable, Decodable {
    public let id: String
    public let adapterId: AdapterKind
    public let tier: RuleTier
    public let defaultChecked: Bool
    public let alwaysShow: Bool
    public let os: RuleOSRequirement
    public let identity: RuleIdentity
    public let guards: [String]
    public let thresholdMB: Int
    public let i18n: [String: RuleI18nEntry]

    public init(
        id: String,
        adapterId: AdapterKind,
        tier: RuleTier,
        defaultChecked: Bool,
        alwaysShow: Bool,
        os: RuleOSRequirement,
        identity: RuleIdentity,
        guards: [String],
        thresholdMB: Int,
        i18n: [String: RuleI18nEntry]
    ) {
        self.id = id
        self.adapterId = adapterId
        self.tier = tier
        self.defaultChecked = defaultChecked
        self.alwaysShow = alwaysShow
        self.os = os
        self.identity = identity
        self.guards = guards
        self.thresholdMB = thresholdMB
        self.i18n = i18n
    }

    public var zhI18n: RuleI18nEntry {
        i18n["zh-Hans"] ?? RuleI18nEntry(name: id, subtitle: "", impactNote: "")
    }

    public var zhHantI18n: RuleI18nEntry {
        i18n["zh-Hant"] ?? zhI18n
    }

    public var enI18n: RuleI18nEntry {
        i18n["en"] ?? zhI18n
    }
}

public struct RuleCatalog: Sendable, Equatable, Decodable {
    public let schemaVersion: Int
    public let targets: [TargetRule]

    public init(schemaVersion: Int, targets: [TargetRule]) {
        self.schemaVersion = schemaVersion
        self.targets = targets
    }
}

public enum RuleValidationError: Error, Sendable, Equatable, CustomStringConvertible {
    case invalidJSON(String)
    case duplicateJSONKey(String)
    case forbiddenField(String)
    case unsupportedSchemaVersion(Int)
    case duplicateTargetID(String)
    case invalidField(String)
    case hardcodedProtectionConflict(targetID: String, reason: String)
    case privilegeEscalationAttempt(targetID: String, reason: String)

    public var description: String {
        switch self {
        case .invalidJSON(let detail):
            return "Invalid JSON: \(detail)"
        case .duplicateJSONKey(let key):
            return "Duplicate JSON key detected: \(key)"
        case .forbiddenField(let field):
            return "Forbidden field in rules schema v2: \(field)"
        case .unsupportedSchemaVersion(let ver):
            return "Unsupported schemaVersion: \(ver)"
        case .duplicateTargetID(let id):
            return "Duplicate target id: \(id)"
        case .invalidField(let detail):
            return "Invalid rule field: \(detail)"
        case .hardcodedProtectionConflict(let targetID, let reason):
            return "Rule '\(targetID)' conflicts with hardcoded protection policy: \(reason)"
        case .privilegeEscalationAttempt(let targetID, let reason):
            return "External rule '\(targetID)' attempted privilege escalation: \(reason)"
        }
    }
}

public enum StrictJSONValidator {
    public static let forbiddenFields: Set<String> = [
        "allowFallbackSigterm",
        "execSuffixes",
        "appPaths",
        "overrideProtected",
        "protected"
    ]

    public static func validateNoDuplicateKeysAndForbiddenFields(in data: Data) throws {
        guard let text = String(data: data, encoding: .utf8) else {
            throw RuleValidationError.invalidJSON("Not valid UTF-8")
        }
        var parser = Scanner(scalars: Array(text.unicodeScalars))
        try parser.parseValue()
        parser.skipWhitespace()
        if !parser.isAtEnd {
            throw RuleValidationError.invalidJSON("Trailing characters after root JSON value")
        }
    }

    private struct Scanner {
        let scalars: [UnicodeScalar]
        var index: Int = 0

        var isAtEnd: Bool { index >= scalars.count }

        mutating func skipWhitespace() {
            while index < scalars.count {
                switch scalars[index].value {
                case 0x20, 0x09, 0x0A, 0x0D:
                    index += 1
                default:
                    return
                }
            }
        }

        mutating func parseValue() throws {
            skipWhitespace()
            guard !isAtEnd else {
                throw RuleValidationError.invalidJSON("Unexpected end of input")
            }
            let ch = scalars[index]
            switch ch {
            case "{":
                try parseObject()
            case "[":
                try parseArray()
            case "\"":
                _ = try parseString()
            case "t":
                try expectLiteral("true")
            case "f":
                try expectLiteral("false")
            case "n":
                try expectLiteral("null")
            case "-", "0"..."9":
                try parseNumber()
            default:
                throw RuleValidationError.invalidJSON("Unexpected character '\(ch)' at offset \(index)")
            }
        }

        mutating func parseObject() throws {
            index += 1 // consume '{'
            skipWhitespace()
            var seenKeys = Set<String>()
            if !isAtEnd && scalars[index] == "}" {
                index += 1
                return
            }
            while true {
                skipWhitespace()
                guard !isAtEnd && scalars[index] == "\"" else {
                    throw RuleValidationError.invalidJSON("Expected string key in object at offset \(index)")
                }
                let key = try parseString()
                if StrictJSONValidator.forbiddenFields.contains(key) {
                    throw RuleValidationError.forbiddenField(key)
                }
                if !seenKeys.insert(key).inserted {
                    throw RuleValidationError.duplicateJSONKey(key)
                }
                skipWhitespace()
                guard !isAtEnd && scalars[index] == ":" else {
                    throw RuleValidationError.invalidJSON("Expected ':' after object key '\(key)'")
                }
                index += 1
                try parseValue()
                skipWhitespace()
                guard !isAtEnd else {
                    throw RuleValidationError.invalidJSON("Unterminated object")
                }
                if scalars[index] == "}" {
                    index += 1
                    return
                }
                guard scalars[index] == "," else {
                    throw RuleValidationError.invalidJSON("Expected ',' or '}' in object at offset \(index)")
                }
                index += 1
            }
        }

        mutating func parseArray() throws {
            index += 1 // consume '['
            skipWhitespace()
            if !isAtEnd && scalars[index] == "]" {
                index += 1
                return
            }
            while true {
                try parseValue()
                skipWhitespace()
                guard !isAtEnd else {
                    throw RuleValidationError.invalidJSON("Unterminated array")
                }
                if scalars[index] == "]" {
                    index += 1
                    return
                }
                guard scalars[index] == "," else {
                    throw RuleValidationError.invalidJSON("Expected ',' or ']' in array at offset \(index)")
                }
                index += 1
            }
        }

        mutating func parseString() throws -> String {
            index += 1 // consume opening '"'
            var result = String.UnicodeScalarView()
            while index < scalars.count {
                let ch = scalars[index]
                index += 1
                if ch == "\"" {
                    return String(result)
                }
                if ch.value < 0x20 {
                    throw RuleValidationError.invalidJSON("Unescaped control character in string")
                }
                if ch == "\\" {
                    guard index < scalars.count else {
                        throw RuleValidationError.invalidJSON("Unterminated escape sequence")
                    }
                    let esc = scalars[index]
                    index += 1
                    switch esc {
                    case "\"", "\\", "/":
                        result.append(esc)
                    case "b":
                        result.append(UnicodeScalar(0x08))
                    case "f":
                        result.append(UnicodeScalar(0x0C))
                    case "n":
                        result.append(UnicodeScalar(0x0A))
                    case "r":
                        result.append(UnicodeScalar(0x0D))
                    case "t":
                        result.append(UnicodeScalar(0x09))
                    case "u":
                        let code = try parseHex4()
                        if (0xD800...0xDBFF).contains(code) {
                            // Surrogate pair
                            guard index + 1 < scalars.count,
                                  scalars[index] == "\\",
                                  scalars[index + 1] == "u" else {
                                throw RuleValidationError.invalidJSON("Invalid UTF-16 surrogate pair")
                            }
                            index += 2
                            let low = try parseHex4()
                            guard (0xDC00...0xDFFF).contains(low) else {
                                throw RuleValidationError.invalidJSON("Invalid UTF-16 low surrogate")
                            }
                            let combined = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
                            guard let scalar = UnicodeScalar(combined) else {
                                throw RuleValidationError.invalidJSON("Invalid Unicode scalar")
                            }
                            result.append(scalar)
                        } else if let scalar = UnicodeScalar(code) {
                            result.append(scalar)
                        } else {
                            throw RuleValidationError.invalidJSON("Invalid Unicode code point")
                        }
                    default:
                        throw RuleValidationError.invalidJSON("Invalid escape '\\\(esc)'")
                    }
                } else {
                    result.append(ch)
                }
            }
            throw RuleValidationError.invalidJSON("Unterminated string literal")
        }

        mutating func parseHex4() throws -> UInt32 {
            guard index + 4 <= scalars.count else {
                throw RuleValidationError.invalidJSON("Incomplete \\u escape")
            }
            var value: UInt32 = 0
            for _ in 0..<4 {
                let s = scalars[index]
                index += 1
                value <<= 4
                switch s.value {
                case 0x30...0x39: value |= (s.value - 0x30)
                case 0x41...0x46: value |= (s.value - 0x41 + 10)
                case 0x61...0x66: value |= (s.value - 0x61 + 10)
                default:
                    throw RuleValidationError.invalidJSON("Invalid hex digit '\(s)' in \\u escape")
                }
            }
            return value
        }

        mutating func expectLiteral(_ lit: String) throws {
            for expected in lit.unicodeScalars {
                guard !isAtEnd && scalars[index] == expected else {
                    throw RuleValidationError.invalidJSON("Expected '\(lit)' at offset \(index)")
                }
                index += 1
            }
        }

        mutating func parseNumber() throws {
            if scalars[index] == "-" { index += 1 }
            guard !isAtEnd else { throw RuleValidationError.invalidJSON("Invalid number") }
            if scalars[index] == "0" {
                index += 1
            } else if ("1"..."9").contains(scalars[index]) {
                while index < scalars.count && ("0"..."9").contains(scalars[index]) {
                    index += 1
                }
            } else {
                throw RuleValidationError.invalidJSON("Invalid number at offset \(index)")
            }
            if index < scalars.count && scalars[index] == "." {
                index += 1
                guard index < scalars.count && ("0"..."9").contains(scalars[index]) else {
                    throw RuleValidationError.invalidJSON("Invalid fractional number")
                }
                while index < scalars.count && ("0"..."9").contains(scalars[index]) {
                    index += 1
                }
            }
            if index < scalars.count && (scalars[index] == "e" || scalars[index] == "E") {
                index += 1
                if index < scalars.count && (scalars[index] == "+" || scalars[index] == "-") {
                    index += 1
                }
                guard index < scalars.count && ("0"..."9").contains(scalars[index]) else {
                    throw RuleValidationError.invalidJSON("Invalid exponent in number")
                }
                while index < scalars.count && ("0"..."9").contains(scalars[index]) {
                    index += 1
                }
            }
        }
    }
}
