// Adapted from VoiceKey (https://github.com/J3n5en/voicekey)
// Copyright 2026 VoiceKey contributors, Apache License 2.0.
// Changed for Hex: the syllable hints are read from `ChineseRimeResources`.

import Foundation

enum T9 {
    private static let keys: [Character: Character] = {
        var map: [Character: Character] = [:]
        for (digit, letters) in zip("23456789", ["abc", "def", "ghi", "jkl", "mno", "pqrs", "tuv", "wxyz"]) {
            for letter in letters { map[letter] = digit }
        }
        return map
    }()

    static func digits(_ pinyin: String) -> String {
        String(pinyin.compactMap { keys[$0] })
    }

    /// Restores digits to letters from the candidates' pinyin comments: whole syllables,
    /// half-typed tails, initials, and one-key corrections.
    static func spell(_ run: String, _ syllables: inout ArraySlice<String>) -> [String] {
        var out: [String] = []
        var rest = Substring(run)
        while let digit = rest.first {
            if let pinyin = syllables.first {
                let digits = digits(pinyin)
                if rest.hasPrefix(digits)
                    || (rest.count >= digits.count && zip(rest, digits).filter { $0 != $1 }.count == 1) {
                    out.append(pinyin)
                    rest = rest.dropFirst(digits.count)
                    syllables.removeFirst()
                    continue
                }
                if digits.hasPrefix(rest) {
                    out.append(String(pinyin.prefix(rest.count)))
                    rest = ""
                    syllables.removeFirst()
                    continue
                }
                if digits.first == digit {
                    out.append(String(pinyin.prefix(1)))
                    rest = rest.dropFirst()
                    syllables.removeFirst()
                    continue
                }
            }
            out.append(firstLetter[digit].map(String.init) ?? String(digit))
            rest = rest.dropFirst()
        }
        return out
    }

    /// How many digit keys a candidate's comment must change to match the input; nil when the
    /// candidate does not cover the input's start.
    static func typos(_ comment: String, _ input: ArraySlice<Character>) -> Int? {
        typos(comment.split(separator: " ").map(String.init)[...], input)
    }

    private static func typos(_ syllables: ArraySlice<String>, _ input: ArraySlice<Character>) -> Int? {
        let input = input.drop { $0 == "'" }
        guard !input.isEmpty else { return 0 }
        guard let syllable = syllables.first else { return nil }
        func match(_ length: Int, _ allowed: Int) -> (used: Int, rest: ArraySlice<Character>)? {
            var used = 0
            var index = input.startIndex
            for letter in syllable.prefix(length) {
                guard index < input.endIndex, input[index] != "'" else { break }
                if input[index] != letter, input[index] != keys[letter] {
                    if input[index].isLetter { return nil }
                    used += 1
                }
                index += 1
            }
            return used <= allowed ? (used, input[index...]) : nil
        }
        let initial = ["zh", "ch", "sh"].contains(String(syllable.prefix(2)))
            || "dtngkhrzcs".contains(syllable.prefix(1)) && ["ou", "ong"].contains(syllable.dropFirst())
            ? [1, 2] : [1]
        var best: Int?
        for (length, allowed) in [(syllable.count, 1)] + initial.map({ ($0, 0) }) where length <= syllable.count {
            guard let matched = match(length, allowed),
                  let rest = typos(syllables.dropFirst(), matched.rest) else { continue }
            best = min(best ?? .max, matched.used + rest)
        }
        return best
    }

    private static let firstLetter: [Character: Character] = Dictionary(keys.map { ($0.value, $0.key) }) { min($0, $1) }

    /// Every syllable of the 8,105-character table, by character frequency (RimeData/syllables.txt).
    private static let syllables: [(pinyin: String, digits: String)] = {
        let url = ChineseRimeResources.rimeDataURL?.appendingPathComponent("syllables.txt")
        let text = url.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        return text.split(separator: "\n").map { (String($0), digits(String($0))) }
    }()

    /// The syllables a digit run can start, longest first and by frequency within a length, then
    /// the initial letters the run's first digit can still be.
    static func options(_ run: String) -> [String] {
        guard let first = run.first else { return [] }
        let full = syllables.enumerated()
            .filter { run.hasPrefix($0.element.digits) }
            .sorted { ($0.element.digits.count, -$0.offset) > ($1.element.digits.count, -$1.offset) }
            .map(\.element.pinyin)
        let initials = keys.filter { $0.value == first }.map { String($0.key) }.sorted()
        return full + initials.filter { !full.contains($0) }
    }
}

/// The pieces of a nine-key input: digits, picked pinyin (letters plus `'`), and separators.
enum T9Token: Equatable {
    case digits(String)
    case pick(String)
    case separator

    static func parse(_ input: String) -> [T9Token] {
        var tokens: [T9Token] = []
        var characters = Array(input)[...]
        while let character = characters.first {
            if character == "'" {
                tokens.append(.separator)
                characters = characters.dropFirst()
            } else if character.isNumber {
                let run = characters.prefix { $0.isNumber }
                tokens.append(.digits(String(run)))
                characters = characters.dropFirst(run.count)
            } else {
                let run = characters.prefix { $0.isLetter }
                tokens.append(.pick(String(run)))
                characters = characters.dropFirst(run.count)
                if characters.first == "'" { characters = characters.dropFirst() }
            }
        }
        return tokens
    }

    static func join(_ tokens: [T9Token]) -> String {
        tokens.map {
            switch $0 {
            case .digits(let digits): return digits
            case .pick(let pinyin): return pinyin + "'"
            case .separator: return "'"
            }
        }.joined()
    }
}
