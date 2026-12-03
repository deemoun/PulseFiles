// Copyright (c) 2026 Dmitry Yarygin
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import PulseFilesUtilities

package enum QuickSearchMatchMode: String, Codable, CaseIterable {
    case fuzzy
    case contains
    case prefix
    case suffix
    case prefixOrSuffix
}

package enum QuickSearchPresentation: String, Codable, CaseIterable {
    case filterMatches
    case showAllAndHighlightMatches
}

/// A match expressed in the original string, so callers can decorate text
/// without replacing its spelling or performing another lookup.
package struct QuickSearchMatch: Equatable {
    package let ranges: [Range<String.Index>]
}

package enum QuickSearchMatcher {
    package static func match(_ query: String, in candidate: String, mode: QuickSearchMatchMode) -> QuickSearchMatch? {
        match(characters(query), in: candidate, mode: mode)
    }

    package static func filter(_ items: [FileItem], query: String, mode: QuickSearchMatchMode) -> [FileItem] {
        let needle = characters(query)
        return items.filter { indexes(for: needle, in: characters($0.filename), mode: mode) != nil }
    }

    private static func match(_ needle: [String], in candidate: String, mode: QuickSearchMatchMode) -> QuickSearchMatch? {
        guard let offsets = indexes(for: needle, in: characters(candidate), mode: mode) else { return nil }
        return QuickSearchMatch(ranges: coalescedRanges(for: offsets, in: candidate))
    }

    private static func indexes(for needle: [String], in haystack: [String], mode: QuickSearchMatchMode) -> [Int]? {
        guard !needle.isEmpty else { return [] }
        guard !haystack.isEmpty else { return nil }

        let indexes: [Int]?
        switch mode {
        case .fuzzy:
            indexes = fuzzyIndexes(needle, in: haystack)
        case .contains:
            indexes = contiguousIndexes(needle, in: haystack, positions: 0...max(0, haystack.count - needle.count))
        case .prefix:
            indexes = contiguousIndexes(needle, in: haystack, positions: 0...0)
        case .suffix:
            let start = haystack.count - needle.count
            indexes = start >= 0 ? contiguousIndexes(needle, in: haystack, positions: start...start) : nil
        case .prefixOrSuffix:
            let suffixStart = haystack.count - needle.count
            indexes = contiguousIndexes(needle, in: haystack, positions: 0...0)
                ?? (suffixStart >= 0 ? contiguousIndexes(needle, in: haystack, positions: suffixStart...suffixStart) : nil)
        }
        return indexes
    }

    private static let foldingLocale = Locale(identifier: "en_US_POSIX")
    private static let asciiFolded = (UInt8(0)..<128).map {
        String(UnicodeScalar($0)).folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: foldingLocale)
    }

    private static func characters(_ value: String) -> [String] {
        value.map { character in
            if let byte = character.asciiValue, byte >= 32, byte < 127 {
                return asciiFolded[Int(byte)]
            }
            return String(character).folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: foldingLocale)
        }
    }

    private static func fuzzyIndexes(_ needle: [String], in haystack: [String]) -> [Int]? {
        var result: [Int] = []
        var cursor = 0
        for character in needle {
            guard let found = haystack[cursor...].firstIndex(of: character) else { return nil }
            result.append(found)
            cursor = found + 1
        }
        return result
    }

    private static func contiguousIndexes(_ needle: [String], in haystack: [String], positions: ClosedRange<Int>) -> [Int]? {
        guard needle.count <= haystack.count else { return nil }
        for start in positions {
            let range = start..<(start + needle.count)
            if haystack[range].elementsEqual(needle) { return Array(range) }
        }
        return nil
    }

    private static func coalescedRanges(for offsets: [Int], in value: String) -> [Range<String.Index>] {
        guard let first = offsets.first else { return [] }
        var groups: [[Int]] = [[first]]
        for offset in offsets.dropFirst() {
            if offset == groups[groups.count - 1].last! + 1 { groups[groups.count - 1].append(offset) }
            else { groups.append([offset]) }
        }
        return groups.map { group in
            let lower = value.index(value.startIndex, offsetBy: group[0])
            let upper = value.index(value.startIndex, offsetBy: group.last! + 1)
            return lower..<upper
        }
    }
}
