// SPDX-License-Identifier: GPL-3.0-only

import Foundation

public enum AppVersionComparator {
    private struct ParsedSemVer {
        let major: Int
        let minor: Int
        let patch: Int
        let prerelease: [String]
    }

    private static func parse(_ raw: String) -> ParsedSemVer? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("v") || s.hasPrefix("V") {
            s.removeFirst()
        }
        if let plusIdx = s.firstIndex(of: "+") {
            s = String(s[..<plusIdx])
        }
        guard !s.isEmpty else { return nil }

        let corePart: String
        let prereleasePart: [String]
        if let dashIdx = s.firstIndex(of: "-") {
            corePart = String(s[..<dashIdx])
            let preStr = String(s[s.index(after: dashIdx)...])
            prereleasePart = preStr.isEmpty ? [] : preStr.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        } else {
            corePart = s
            prereleasePart = []
        }

        let nums = corePart.split(separator: ".", omittingEmptySubsequences: false)
        guard !nums.isEmpty, nums.count <= 3 else { return nil }
        var parsedNums: [Int] = []
        for token in nums {
            guard !token.isEmpty, token.allSatisfy(\.isNumber), let val = Int(token) else {
                return nil
            }
            parsedNums.append(val)
        }
        while parsedNums.count < 3 {
            parsedNums.append(0)
        }
        return ParsedSemVer(
            major: parsedNums[0],
            minor: parsedNums[1],
            patch: parsedNums[2],
            prerelease: prereleasePart
        )
    }

    private static func comparePrerelease(_ lhs: [String], _ rhs: [String]) -> Int {
        if lhs.isEmpty && rhs.isEmpty { return 0 }
        if lhs.isEmpty { return 1 }   // Stable release > any pre-release with same core
        if rhs.isEmpty { return -1 }  // Pre-release < stable release with same core

        let count = max(lhs.count, rhs.count)
        for idx in 0..<count {
            if idx >= lhs.count { return -1 }
            if idx >= rhs.count { return 1 }
            let a = lhs[idx]
            let b = rhs[idx]
            if a == b { continue }
            let aNum = (!a.isEmpty && a.allSatisfy(\.isNumber)) ? Int(a) : nil
            let bNum = (!b.isEmpty && b.allSatisfy(\.isNumber)) ? Int(b) : nil
            switch (aNum, bNum) {
            case (let av?, let bv?):
                return av < bv ? -1 : 1
            case (_?, nil):
                return -1 // SemVer: numeric identifiers have lower precedence than non-numeric
            case (nil, _?):
                return 1
            case (nil, nil):
                return a.compare(b, options: .literal) == .orderedAscending ? -1 : 1
            }
        }
        return 0
    }

    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        guard let lhs = parse(candidate), let rhs = parse(current) else {
            return false
        }
        let corePairs = [(lhs.major, rhs.major), (lhs.minor, rhs.minor), (lhs.patch, rhs.patch)]
        for (a, b) in corePairs where a != b {
            return a > b
        }
        return comparePrerelease(lhs.prerelease, rhs.prerelease) > 0
    }
}
