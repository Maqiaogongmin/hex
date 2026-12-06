// Adapted from VoiceKey (https://github.com/J3n5en/voicekey)
// Copyright 2026 VoiceKey contributors, Apache License 2.0.
// Changed for Hex: schemas `hex` / `hex_t9`, no nine-key typo session until a later stage, and
// the data comes from `ChineseRimeResources`.

import Foundation
import Rime

enum PinyinLayout: Equatable {
    /// 26-key full pinyin.
    case qwerty
    /// Nine-key: digits 2–9, `'` starts a new syllable.
    case t9

    var schema: String { self == .qwerty ? "hex" : "hex_t9" }
}

struct PinyinCandidate: Equatable {
    let text: String
    /// On nine-key, the candidate's pinyin ("ni hao"); empty on 26-key.
    let comment: String
}

/// One field's pinyin composition. Main-thread only, like the Rime session it wraps.
@MainActor
final class PinyinSession {
    let layout: PinyinLayout
    private let engine: PinyinEngine
    private var id: RimeSessionId = 0
    private var generation = -1

    /// Rime's raw input; on nine-key a picked pinyin appears as letters plus `'`.
    private(set) var input = ""
    /// The part of the composition already chosen.
    private(set) var confirmed = ""
    /// The still-open part, with syllables separated by spaces.
    private(set) var pending = ""
    private(set) var candidates: [PinyinCandidate] = []
    private(set) var pageIndex = 0
    private(set) var isLastPage = true
    private var pageSize = 5
    /// Nine-key's pinyin hints for the first open digit run, longest first.
    private(set) var pinyinOptions: [String] = []
    /// The open part's pinyin: picked syllables and the rest guessed from the first candidate.
    private(set) var preedit: (picked: [String], guess: [String]) = ([], [])
    private var t9OpenPreedit = ""
    private var openStart = 0

    var isComposing: Bool { !input.isEmpty }
    var composition: String { confirmed + pending }

    /// What the candidate bar shows as the open pinyin. Nine-key's Rime input is digits, so it
    /// is read back as syllables (`ni hao`) from the picked syllables and the first candidate's
    /// comment; the 26-key bar keeps Rime's own letters. `confirmed` is what a partial candidate
    /// pick already settled (Chinese, or the picked syllables) and leads the bar.
    var displayPreedit: String {
        guard isComposing else { return "" }
        guard layout == .t9 else { return composition }
        var parts = confirmed
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: " ")
            .map(String.init)
        if !t9OpenPreedit.isEmpty {
            parts.append(t9OpenPreedit)
        }
        let text = parts.filter { !$0.isEmpty }.joined(separator: " ")
        // A candidate with no reading leaves the open digits: show them rather than nothing.
        return text.isEmpty ? String(Array(input)[openStart...]) : text
    }

    init(engine: PinyinEngine, layout: PinyinLayout) {
        self.engine = engine
        self.layout = layout
    }

    private var api: RimeApi { engine.api }
    private var sid: RimeSessionId { engine.session(&id, generation: &generation, schema: layout.schema) }

    /// A key: 26-key takes a–z and `'`, nine-key takes 2–9 and `'`; `'` never repeats or starts.
    /// True when the session took it, so punctuation can fall through to the caller.
    @discardableResult
    func type(_ key: Character) -> Bool {
        let accepted: Bool
        switch layout {
        case .qwerty:
            accepted = key.isASCII && (key.isLowercase || key == "'")
        case .t9:
            accepted = ("2"..."9").contains(key) || key == "'"
        }
        guard accepted, !(key == "'" && (input.isEmpty || input.last == "'")) else { return false }
        setInput(input + String(key))
        return true
    }

    @discardableResult
    func typeLetter(_ key: Character) -> Bool {
        guard layout == .t9, key.isASCII, key.isLetter else { return false }
        setInput(input + String(key).lowercased())
        return true
    }

    /// Takes back the last key. On nine-key a picked pinyin returns to digits, and deleting all
    /// digits opens the last chosen word again. False when nothing is composing.
    @discardableResult
    func deleteBackward() -> Bool {
        guard isComposing else { return false }
        guard layout == .t9 else {
            setInput(String(input.dropLast()))
            return true
        }
        var tokens = T9Token.parse(input)
        switch tokens.removeLast() {
        case .separator:
            break
        case .digits(let digits):
            if digits.count > 1 { tokens.append(.digits(String(digits.dropLast()))) }
        case .pick(let pinyin):
            let digits = T9.digits(pinyin).dropLast()
            if !digits.isEmpty { tokens.append(.digits(String(digits))) }
        }
        setInput(T9Token.join(tokens))
        return true
    }

    /// Picks the candidate on the current page; returns text once the whole composition is done.
    func select(_ index: Int) -> String? {
        guard index >= 0, index < candidates.count else { return nil }
        if layout == .t9 {
            return select(absolute: pageIndex * pageSize + index)
        }
        _ = api.select_candidate_on_current_page(sid, index)
        return refresh()
    }

    /// Picks a candidate by its absolute index across pages.
    func select(absolute index: Int) -> String? {
        guard isComposing, index >= 0 else { return nil }
        _ = api.select_candidate(sid, index)
        return refresh()
    }

    /// Reads up to `limit` candidates from `start` across pages without changing the page.
    func candidates(from start: Int, limit: Int) -> [PinyinCandidate] {
        guard isComposing, limit > 0, start >= 0 else { return [] }
        var iterator = RimeCandidateListIterator()
        guard api.candidate_list_from_index(sid, &iterator, Int32(start)) else { return [] }
        defer { api.candidate_list_end(&iterator) }
        var out: [PinyinCandidate] = []
        while out.count < limit, api.candidate_list_next(&iterator) {
            let candidate = iterator.candidate
            out.append(
                PinyinCandidate(
                    text: String(cString: candidate.text),
                    comment: candidate.comment.map { String(cString: $0) } ?? ""
                )
            )
        }
        return out
    }

    /// Commits the letters as they are, without choosing words. Only an explicit "type what I
    /// typed" action uses this; punctuation, return and space go through `confirmAll`.
    func commitRaw() -> String {
        let open = layout == .t9
            ? (preedit.picked + preedit.guess).joined()
            : String(Array(input)[openStart...]).replacingOccurrences(of: "'", with: "")
        let text = confirmed + open
        clear()
        return text
    }

    func clear() {
        api.clear_composition(sid)
        _ = refresh()
    }

    @discardableResult
    func nextPage() -> Bool { changePage(backward: false) }

    @discardableResult
    func previousPage() -> Bool { changePage(backward: true) }

    private func changePage(backward: Bool) -> Bool {
        guard isComposing, backward ? pageIndex > 0 : !isLastPage else { return false }
        if layout == .t9 {
            let target = pageIndex + (backward ? -1 : 1)
            let page = candidates(from: target * pageSize, limit: pageSize)
            guard !page.isEmpty else { return false }
            pageIndex = target
            candidates = page
            isLastPage = candidates(from: (target + 1) * pageSize, limit: 1).isEmpty
            return true
        }
        _ = api.change_page(sid, backward)
        _ = refresh()
        return true
    }

    /// Nine-key: replaces the first open digit run with `pinyin`, narrowing the candidates.
    func pickPinyin(_ pinyin: String) {
        guard layout == .t9, pinyinOptions.contains(pinyin), let run = firstDigitRun() else { return }
        let characters = Array(input)
        let end = run.lowerBound + T9.digits(pinyin).count
        let separator = end < characters.count && characters[end] == "'" ? "" : "'"
        setInput(String(characters[..<run.lowerBound]) + pinyin + separator + String(characters[end...]))
    }

    private func setInput(_ string: String) {
        if string.isEmpty {
            let took = api.set_input(sid, "")
            let still = api.get_input(sid).map { String(cString: $0) } ?? ""
            if !took || !still.isEmpty { api.clear_composition(sid) }
        } else {
            _ = api.set_input(sid, string)
        }
        _ = refresh()
        if isComposing, pending.isEmpty, !confirmed.isEmpty {
            _ = api.process_key(sid, 0xff08, 0)
            _ = refresh()
        }
    }

    /// Reads Rime's state back and returns anything it committed.
    private func refresh() -> String? {
        let session = sid
        var commit = RimeCommit()
        commit.data_size = Int32(MemoryLayout<RimeCommit>.size - MemoryLayout<Int32>.size)
        var committed: String?
        if api.get_commit(session, &commit) {
            committed = commit.text.map { String(cString: $0) }
            _ = api.free_commit(&commit)
        }
        input = api.get_input(session).map { String(cString: $0) } ?? ""
        confirmed = ""
        pending = ""
        candidates = []
        pageIndex = 0
        isLastPage = true
        openStart = 0
        preedit = ([], [])
        t9OpenPreedit = ""
        var context = RimeContext()
        context.data_size = Int32(MemoryLayout<RimeContext>.size - MemoryLayout<Int32>.size)
        if !input.isEmpty, api.get_context(session, &context) {
            let bytes = Array((context.composition.preedit.map { String(cString: $0) } ?? "").utf8)
            let selection = min(max(Int(context.composition.sel_start), 0), bytes.count)
            confirmed = String(decoding: bytes[..<selection], as: UTF8.self)
            pending = String(decoding: bytes[selection...], as: UTF8.self)
            let menu = context.menu
            candidates = (0..<Int(menu.num_candidates)).map {
                let candidate = menu.candidates[$0]
                return PinyinCandidate(
                    text: String(cString: candidate.text),
                    comment: candidate.comment.map { String(cString: $0) } ?? ""
                )
            }
            pageIndex = Int(menu.page_no)
            pageSize = max(1, Int(menu.page_size))
            isLastPage = menu.is_last_page || candidates.isEmpty
            _ = api.free_context(&context)
            openStart = Self.openStart(input: input, pending: pending)
        }
        pinyinOptions = layout == .t9 ? firstDigitRun().map { T9.options(String(Array(input)[$0])) } ?? [] : []
        if !input.isEmpty {
            if layout == .t9 {
                let built = t9Preedit()
                preedit = (built.picked, built.guess)
                t9OpenPreedit = built.display
            } else {
                preedit = ([], pending.split { $0 == " " || $0 == "'" }.map(String.init))
            }
        }
        return committed
    }

    private func t9Preedit() -> (picked: [String], guess: [String], display: String) {
        var syllables = (candidates.first?.comment ?? "").split(separator: " ").map(String.init)[...]
        var picked: [String] = []
        var guess: [String] = []
        var display = ""
        for token in T9Token.parse(String(Array(input)[openStart...])) {
            switch token {
            case .pick(let pinyin):
                picked.append(pinyin)
                if syllables.first == pinyin { syllables.removeFirst() }
                if !display.isEmpty, !display.hasSuffix("'") { display.append(" ") }
                display.append(pinyin)
            case .digits(let digits):
                let spelled = T9.spell(digits, &syllables)
                guess += spelled
                let chunk = spelled.joined(separator: " ")
                if !chunk.isEmpty {
                    if !display.isEmpty, !display.hasSuffix("'") { display.append(" ") }
                    display.append(chunk)
                }
            case .separator:
                if !display.isEmpty, !display.hasSuffix("'") {
                    display.append("'")
                }
            }
        }
        return (picked, guess, display)
    }

    /// Aligns the open part with the end of the input by counting letters and digits backwards.
    static func openStart(input: String, pending: String) -> Int {
        var needed = pending.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.count
        let characters = Array(input)
        var index = characters.count
        while index > 0, needed > 0 {
            index -= 1
            if characters[index].isLetter || characters[index].isNumber { needed -= 1 }
        }
        return index
    }

    /// The first digit run in the open part, skipping picked pinyin.
    private func firstDigitRun() -> Range<Int>? {
        let characters = Array(input)
        guard let start = characters[openStart...].firstIndex(where: \.isNumber) else { return nil }
        let end = characters[start...].firstIndex { !$0.isNumber } ?? characters.count
        return start..<end
    }
}
