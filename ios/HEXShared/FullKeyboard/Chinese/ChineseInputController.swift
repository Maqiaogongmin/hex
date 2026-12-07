// Adapted from VoiceKey's `Composer` (https://github.com/J3n5en/voicekey)
// Copyright 2026 VoiceKey contributors, Apache License 2.0.
// Changed for Hex: the controller owns the engine and session, exposes the composition state to
// the keyboard, and keeps the host snapshot that decides when an outside edit must discard it.

import Foundation

/// The Chinese composition for the current field. The keys and candidates stay local until a
/// commit; punctuation, return and space confirm first, while an outside text or cursor change
/// discards the composition without writing anything into the new field.
@MainActor
final class ChineseInputController {
    enum Layout: Equatable {
        case qwerty
        case t9

        var pinyinLayout: PinyinLayout { self == .t9 ? .t9 : .qwerty }
    }

    struct HostSnapshot: Equatable {
        let before: String
        let after: String?
        let document: UUID?
        let selection: String
    }

    private(set) var layout: Layout = .qwerty
    private var engine: PinyinEngine?
    private var session: PinyinSession?
    private(set) var loadError: PinyinError?
    private var snapshot: HostSnapshot?
    private(set) var stateVersion: UInt64 = 0
    /// Tests pin a throwaway directory so a run never learns into the App Group. The keyboard
    /// leaves it nil and follows `ChineseLearningSettings`.
    var userDirectory: URL?

    /// Called whenever the candidates, preedit or composition state changed.
    var onStateChange: (() -> Void)?

    var isAvailable: Bool { loadError == nil }
    var isComposing: Bool { session?.isComposing == true }
    var candidates: [PinyinCandidate] { session?.candidates ?? [] }
    var pinyinOptions: [String] { session?.pinyinOptions ?? [] }
    var preedit: String { session?.displayPreedit ?? "" }

    var errorDescription: String? {
        switch loadError {
        case .missingData:
            return "Chinese keyboard data is missing"
        case .versionMismatch(let engine, _):
            return "Chinese keyboard data needs librime \(engine)"
        case nil:
            return nil
        }
    }

    /// Loads the engine and session on first use. True when Chinese can compose in this process.
    /// The user directory is resolved once per engine start, not on every key.
    @discardableResult
    func prepare() -> Bool {
        if session != nil { return true }
        if loadError != nil { return false }
        do {
            let engine = try PinyinEngine.start(userDirectory: userDirectory)
            session = PinyinSession(engine: engine, layout: layout.pinyinLayout)
            self.engine = engine
            return true
        } catch let error as PinyinError {
            loadError = error
            stateVersion &+= 1
            return false
        } catch {
            loadError = .missingData
            stateVersion &+= 1
            return false
        }
    }

    /// Settings › Privacy › Learn how I type moved the user directory since this field was
    /// configured: drop the composition and let the next key start on the new one. Called once
    /// per field, not per key.
    func refreshLearningDirectory() {
        guard session != nil, let engine else { return }
        let directory = userDirectory ?? ChineseLearningSettings().userDirectory
        guard engine.userDirectory.standardizedFileURL != directory.standardizedFileURL else { return }
        session?.clear()
        session = nil
        self.engine = nil
        notifyStateChange()
    }

    func setLayout(_ layout: Layout) {
        guard layout != self.layout else { return }
        discard()
        self.layout = layout
        if let engine {
            session = PinyinSession(engine: engine, layout: layout.pinyinLayout)
        } else {
            session = nil
        }
        stateVersion &+= 1
    }

    /// Types a letter (26-key) or digit (nine-key). False when the key is not part of the
    /// composition, so the caller can let punctuation and other keys through.
    @discardableResult
    func type(_ key: Character, host: HostSnapshot) -> Bool {
        guard prepare() else { return false }
        if !isComposing { snapshot = host }
        guard session?.type(key) == true else { return false }
        notifyStateChange()
        return true
    }

    @discardableResult
    func typeLetter(_ key: Character, host: HostSnapshot) -> Bool {
        guard prepare() else { return false }
        if !isComposing { snapshot = host }
        guard session?.typeLetter(key) == true else { return false }
        notifyStateChange()
        return true
    }

    /// Takes back one key. False when there was no composition.
    @discardableResult
    func deleteBackward() -> Bool {
        guard isComposing else { return false }
        let changed = session?.deleteBackward() == true
        if changed { notifyStateChange() }
        if !isComposing { snapshot = nil }
        return changed
    }

    /// Picks a candidate on the current page. Returns the text to commit when the whole
    /// composition is done, nil while it goes on.
    func select(_ index: Int) -> String? {
        guard let session else { return nil }
        if let text = session.select(index) {
            finish(text)
            return text
        }
        notifyStateChange()
        return nil
    }

    /// Picks a candidate by its absolute index across pages.
    func select(absolute index: Int) -> String? {
        guard let session else { return nil }
        if let text = session.select(absolute: index) {
            finish(text)
            return text
        }
        notifyStateChange()
        return nil
    }

    /// Reads up to `limit` candidates from `start` across pages without changing the page.
    func candidates(from start: Int, limit: Int) -> [PinyinCandidate] {
        session?.candidates(from: start, limit: limit) ?? []
    }

    func pickPinyin(_ pinyin: String) {
        session?.pickPinyin(pinyin)
        notifyStateChange()
    }

    /// Confirms every open syllable with its first candidate, as punctuation, return, space and
    /// switching away do. A part without a candidate falls back to its letters.
    func confirmAll() -> String {
        guard let session, session.isComposing else { return "" }
        for _ in 0..<40 where session.isComposing && !session.candidates.isEmpty {
            if let text = session.select(0) {
                finish(text)
                return text
            }
        }
        let text = session.commitRaw()
        finish(text)
        return text
    }

    /// Explicitly commits the letters, not words. The keyboard has no normal path for this; it
    /// exists for a "type what I typed" action and for tests.
    func commitRaw() -> String {
        guard let session, session.isComposing else { return "" }
        let text = session.commitRaw()
        finish(text)
        return text
    }

    /// Nine-key's 分隔 key: splits the open syllable with `'` while composing. True when the
    /// session took it, so the key can do nothing when idle.
    @discardableResult
    func separate() -> Bool {
        guard layout == .t9, let session, session.isComposing else { return false }
        let took = session.type("'")
        if took { notifyStateChange() }
        return took
    }

    /// What nine-key's 1 key types: left `，`, up `。`, right `？`, down `！`.
    nonisolated static let idleMarks = ["，", "。", "？", "！"]
    nonisolated static let idleMarksLabel = idleMarks.joined()

    nonisolated static let emoticons: [String] = [
        // 经典开心与笑脸
        "^_^", "(｡ì _ í｡)", "^ ^", "^-^", "(^^)", "(^ ^)", "(^-^)", "(^_^)",
        "^o^", "(o^^o)", "(^_^)a", "(^_^)v", "(*^^*)", "(*^_^*)", "(*^__^*)",
        "(^_^*)", "O(∩_∩)O", "o(^▽^)o", "(≧▽≦)", "(●'◡'●)", "(^ω^)", "(◠‿◠)",
        "(*≧ω≦)", "(✿◠‿◠)", "ヾ(≧▽≦*)o", "ヽ(✿ﾟ▽ﾟ)ノ", "٩(˃̶͈̀௰˂̶͈́)و",
        "(*^▽^*)", "(≧∇≦)ﾉ", "(★ω★)", "o(*^＠^*)o", "φ(゜▽゜*)♪", "ヽ(•̀ω•́)ゝ",
        "(☆▽☆)", "(*ﾟ▽ﾟ*)", "(/≧▽≦)/", "o(*￣▽￣*)ブ", "(o´▽`o)", "(˘▾˘)",
        "╰(*°▽°*)╯", "٩(◕‿◕｡)۶", "(*ﾟ∀ﾟ*)", "(*^ｰ^)", "(^o^)/", "(*^^)v",
        "(*ˉ︶ˉ*)", "ヽ(●´∀`●)ﾉ", "ヾ(^▽^*)))", "☆*:.｡.o(≧▽≦)o.｡.:*☆", "ヾ(Ő∀Ő๑)ﾉ",
        // 西式经典
        ":)", ":(", ":-)", "=)", "=(", ";-)", ":-|", ":-(", ":-D", ":D",
        ":-P", ":P", ";P", "XD", "xD", "<3", "</3", "|-|",
        // 卖萌、可爱与贴贴
        "(｡･ω･｡)", "(｡♥‿♥｡)", "(๑•̀ㅂ•́)و✧", "(づ｡◕‿‿◕｡)づ", "(ﾉ◕ヮ◕)ﾉ*:･ﾟ✧",
        "ʕ•ᴥ•ʔ", "(⁎⁍̴̛ᴗ⁍̴̛⁎)", "(^_−)−☆", "(^_-)", "(^_-)-☆", "(^_-)db(-_^)",
        "(・∀・)", "(´▽｀)", "(´・ω・`)", "(￣▽￣)", "(*￣︶￣)", "(=^･ω･^=)",
        "(=^･ｪ･^=)", "♪(^∇^*)", "(*^o^*)", "✧(≖◡≖✿)", "ヾ(◍°∇°◍)ﾉﾞ",
        // 害羞、脸红与亲亲
        "(*ﾉωﾉ)", "(*/ω＼*)", "(#^.^#)", "(//∇//)", "o(*////▽////*)q",
        "(*^3^)/~☆", "(づ￣ ³￣)づ", "(˘³˘)♥", "(´∀｀)♡", "(´ε｀ )♡",
        "(*˘︶˘*).｡.:*♡", "(*˘︶˘*)", "(^3^)", "(*￣3￣)╭", "(*＾-＾*)",
        // 委屈、难过与哭泣
        "T_T", "QAQ", ">_<", "(>_<)", "ToT", "TT_TT", "(;_;)", "(T_T)",
        "(╥﹏╥)", "(ಥ_ಥ)", "(つд⊂)", "(´;ω;`)", "o(╥﹏╥)o", "/(ㄒoㄒ)/~~",
        "(ノへ￣、)", "(｡•́︿•̀｡)", "〒▽〒", "(´；ω；`)", "(；д；)", "(´°̥̥̥̥̥̥̥̥ω°̥̥̥̥̥̥̥̥｀)",
        // 无奈、无语与流汗
        "(=_=)", "(-_-)", "(~_~;)", "(¬_¬)", "(´･_･`)", "(-_-;)", "(-_-メ)",
        "-_-||", "¯\\_(ツ)_/¯", "Orz", "orz", "OTZ", "┐(´д`)┌", "╮(╯▽╰)╭",
        "╮(￣▽￣)╭", "(=_=;)", "(-.-)", "(눈_눈)", "(-_-)zzz", "(-.-)Zzz",
        "(；´д｀)ゞ", "=_=;", "(´-ω-`)", "ヽ(ー_ー)ノ", "ε-(´∀｀;)", "(´･ω･`)",
        // 惊讶、呆滞与疑惑
        "o_O", "O_o", "(@_@)", "(*_*)", "(°_°)", "(O_O)", "⊙_⊙", "⊙﹏⊙",
        "Σ(っ°Д°;)っ", "Σ(°△°|||)︴", "∑(ﾟДﾟ)", "(?_?)", "ヽ(ﾟДﾟ)ﾉ", "w(ﾟДﾟ)w",
        "(((o(*ﾟ▽ﾟ*)o)))", "(⊙o⊙)", "(°ー°〃)", "(？_？)", "ヾ(ﾟ∀ﾟゞ)", "(=ﾟωﾟ)ﾉ",
        // 生气、掀桌与加油
        "凸^-^凸", "(`_´)", "(╯°□°）╯︵ ┻━┻", "┻━┻ ︵ヽ(`Д´)ﾉ︵ ┻━┻",
        "┬─┬ノ(º_ºノ)", "(╬Ò‸Ó)", "(メ`ﾛ´)", "o(一︿一+)o", "(#`Д´)ﾉ",
        "٩(๑`^´๑)۶", "(￣^￣)", "(￣Д￣)ﾉ", "Ψ(￣∀￣)Ψ", "(ง •̀_•́)ง",
        "ᕦ(ò_óˇ)ᕤ", "୧(๑•̀⌄•́๑)૭",
        // 动作与问候
        "m(_ _)m", "(^人^)", "(-人-)", "ヽ(￣д￣;)ノ", "ε=ε=ε=┏(゜ロ゜;)┛",
        "~(˘▾˘~)", "(~˘▾˘)~", "♪(´ε｀)", "ヾ(￣▽￣)Bye~Bye~", "(^_^)/~~",
        "ヽ(￣ω￣(￣ω￣〃)ゝ",
    ]

    nonisolated static func t9KeyFace(for digit: String) -> String? {
        digit == "1" ? idleMarksLabel : KeyboardNumberPad.letters(for: digit)
    }

    nonisolated static func t9HoldOptions(for digit: String) -> [String]? {
        if digit == "1" { return idleMarks }
        return KeyboardNumberPad.letters(for: digit)?.map { String($0) }
    }

    nonisolated enum NineKeyMarkDirection: Int, Equatable, Sendable {
        case left = 0
        case up = 1
        case right = 2
        case down = 3
    }

    nonisolated struct NineKeyMarkPreview: Equatable, Sendable {
        let keyFrame: CGRect
        let direction: NineKeyMarkDirection
        let mark: String
    }

    nonisolated static func t9MarkFlickDirection(
        dx: CGFloat,
        dy: CGFloat,
        threshold: CGFloat
    ) -> (direction: NineKeyMarkDirection, mark: String)? {
        guard hypot(dx, dy) >= threshold else { return nil }
        let direction: NineKeyMarkDirection = if abs(dx) >= abs(dy) {
            dx < 0 ? .left : .right
        } else {
            dy < 0 ? .up : .down
        }
        return (direction, idleMarks[direction.rawValue])
    }

    nonisolated static func t9MarkFlick(dx: CGFloat, dy: CGFloat, threshold: CGFloat) -> String? {
        t9MarkFlickDirection(dx: dx, dy: dy, threshold: threshold)?.mark
    }

    /// Delete what Hex learned: clear the open user dictionary in this process, then let the
    /// next composition start from an empty one. Nothing is written to the host.
    func clearLearning() {
        guard let engine else {
            PinyinEngine.clearStoredLearning()
            notifyStateChange()
            return
        }
        discard()
        engine.clearLearning()
        session = PinyinSession(engine: engine, layout: layout.pinyinLayout)
        notifyStateChange()
    }

    /// Throws the composition away without touching the host. Used when the field, cursor or
    /// text changed outside the keyboard, and when the keyboard hides.
    func discard() {
        guard session != nil else {
            snapshot = nil
            return
        }
        session?.clear()
        snapshot = nil
        notifyStateChange()
    }

    /// The host's text changed. Our own commit leaves no composition (it is cleared before
    /// `insertText`), so anything still composing here was broken by someone else.
    func hostTextChanged(before: String?, after: String?, document: UUID?, selection: String?) {
        guard isComposing, let snapshot else { return }
        if let document, let original = snapshot.document, document != original {
            discard()
            return
        }
        if (after ?? "") != (snapshot.after ?? "") {
            discard()
            return
        }
        if !(selection ?? "").isEmpty {
            discard()
            return
        }
        if (before ?? "") != snapshot.before {
            discard()
        }
    }

    /// A cursor or selection change outside the keyboard discards the open composition.
    func hostSelectionChanged(before: String?, after: String?, selection: String?) {
        guard isComposing, let snapshot else { return }
        if !(selection ?? "").isEmpty || (before ?? "") != snapshot.before || (after ?? "") != (snapshot.after ?? "") {
            discard()
        }
    }

    private func finish(_ text: String) {
        session?.clear()
        snapshot = nil
        notifyStateChange()
    }

    private func notifyStateChange() {
        stateVersion &+= 1
        onStateChange?()
    }
}
