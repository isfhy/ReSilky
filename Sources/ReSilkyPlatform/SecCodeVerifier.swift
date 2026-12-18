// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import ReSilkyCore
import Security

public struct SecCodeVerifier: CodeSignatureVerifying {
    public init() {}

    public func verifyRunningProcess(pid: Int32) -> CodeSignatureInfo? {
        guard pid > 0 else { return nil }
        let attrs = [kSecGuestAttributePid: NSNumber(value: pid)] as CFDictionary
        var guestCode: SecCode?
        let copyStatus = SecCodeCopyGuestWithAttributes(nil, attrs, [], &guestCode)
        guard copyStatus == errSecSuccess, let guestCode else {
            return nil
        }
        return evaluateSecCode(guestCode)
    }

    public func verifyBundleOnDisk(at url: URL) -> CodeSignatureInfo? {
        var staticCode: SecStaticCode?
        let status = SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode)
        guard status == errSecSuccess, let staticCode else {
            return nil
        }
        return evaluateSecStaticCode(staticCode)
    }

    private func evaluateSecCode(_ code: SecCode) -> CodeSignatureInfo? {
        let validStatus = SecCodeCheckValidity(code, [], nil)
        guard validStatus == errSecSuccess else {
            return CodeSignatureInfo(isValid: false, isApplePlatform: false, signingIdentifier: nil, teamIdentifier: nil)
        }

        let isApple = checkAppleAnchor(code: code)
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess,
              let staticCode else {
            return CodeSignatureInfo(isValid: true, isApplePlatform: isApple, signingIdentifier: nil, teamIdentifier: nil)
        }

        var infoDict: CFDictionary?
        let infoFlags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(staticCode, infoFlags, &infoDict) == errSecSuccess,
              let dict = infoDict as? [String: Any] else {
            return CodeSignatureInfo(isValid: true, isApplePlatform: isApple, signingIdentifier: nil, teamIdentifier: nil)
        }

        let signingID = dict[kSecCodeInfoIdentifier as String] as? String
        let teamID = dict[kSecCodeInfoTeamIdentifier as String] as? String
        return CodeSignatureInfo(
            isValid: true,
            isApplePlatform: isApple,
            signingIdentifier: signingID,
            teamIdentifier: teamID
        )
    }

    private func evaluateSecStaticCode(_ staticCode: SecStaticCode) -> CodeSignatureInfo? {
        let validStatus = SecStaticCodeCheckValidity(staticCode, [], nil)
        guard validStatus == errSecSuccess else {
            return CodeSignatureInfo(isValid: false, isApplePlatform: false, signingIdentifier: nil, teamIdentifier: nil)
        }

        let isApple = checkAppleAnchor(staticCode: staticCode)
        var infoDict: CFDictionary?
        let infoFlags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(staticCode, infoFlags, &infoDict) == errSecSuccess,
              let dict = infoDict as? [String: Any] else {
            return CodeSignatureInfo(isValid: true, isApplePlatform: isApple, signingIdentifier: nil, teamIdentifier: nil)
        }

        let signingID = dict[kSecCodeInfoIdentifier as String] as? String
        let teamID = dict[kSecCodeInfoTeamIdentifier as String] as? String
        return CodeSignatureInfo(
            isValid: true,
            isApplePlatform: isApple,
            signingIdentifier: signingID,
            teamIdentifier: teamID
        )
    }

    private func checkAppleAnchor(code: SecCode) -> Bool {
        var req: SecRequirement?
        guard SecRequirementCreateWithString("anchor apple" as CFString, [], &req) == errSecSuccess,
              let req else {
            return false
        }
        return SecCodeCheckValidity(code, [], req) == errSecSuccess
    }

    private func checkAppleAnchor(staticCode: SecStaticCode) -> Bool {
        var req: SecRequirement?
        guard SecRequirementCreateWithString("anchor apple" as CFString, [], &req) == errSecSuccess,
              let req else {
            return false
        }
        return SecStaticCodeCheckValidity(staticCode, [], req) == errSecSuccess
    }
}
