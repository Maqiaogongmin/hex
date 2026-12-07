import UIKit

/// The Chinese keyboard's part of the engine: pinyin keys stay in the composition, and only a
/// commit writes to the host. Space, return, punctuation, page changes, the emoji key, the globe
/// and a language switch confirm first; an outside text or cursor change, a field change or the
/// keyboard hiding discards without writing.
@MainActor
extension FullKeyboardEngine {
    var isChineseComposing: Bool { language == .chinese && chinese.isComposing }

    /// True for a pinyin letter or separator the composition took. Punctuation while composing
    /// confirms the words first and returns false so the caller types the mark as usual.
    @discardableResult
    func typeChinese(_ character: Character) -> Bool {
        guard language == .chinese, layerState.layer == .letters else { return false }
        let nineKey = layout.letters == .t9
        guard chinese.prepare() else {
            // Never let pinyin letters fall into the host when the data cannot load.
            if character.isLetter || (nineKey && character.isNumber) { onChange?() }
            return character.isLetter || (nineKey && character.isNumber)
        }
        if nineKey {
            if character == "1" {
                typeChineseOne()
                return true
            }
            // 2–9 always start or continue pinyin; digits go through the 123 page.
            if ("2"..."9").contains(character) {
                guard chinese.type(character, host: chineseHostSnapshot()) else { return true }
                onChange?()
                return true
            }
        } else if character.isASCII, character.isLowercase || character == "'" {
            guard chinese.type(character, host: chineseHostSnapshot()) else { return false }
            onChange?()
            return true
        }
        if chinese.isComposing { _ = commitChineseComposition() }
        return false
    }

    @discardableResult
    func typeChineseLetter(_ letter: Character) -> Bool {
        guard language == .chinese, layerState.layer == .letters, layout.letters == .t9 else { return false }
        guard chinese.prepare() else { return false }
        guard chinese.typeLetter(letter, host: chineseHostSnapshot()) else { return false }
        onChange?()
        return true
    }

    func isNineKeyMarkKey(_ key: KeyboardKey) -> Bool {
        language == .chinese && layout.letters == .t9 && layerState.layer == .letters && key.character == "1"
    }

    func nineKeyMarkDirection(for touch: ActiveTouch) -> ChineseInputController.NineKeyMarkDirection? {
        guard isNineKeyMarkKey(touch.key), !touch.committed else { return nil }
        return ChineseInputController.t9MarkFlickDirection(
            dx: touch.point.x - touch.startPoint.x,
            dy: touch.point.y - touch.startPoint.y,
            threshold: Self.nineKeyMarkFlickDistance
        )?.direction
    }

    var nineKeyMarkPreview: ChineseInputController.NineKeyMarkPreview? {
        guard activeAccentMenu == nil else { return nil }
        for id in touchOrder.reversed() {
            guard let touch = touches[id], isNineKeyMarkKey(touch.key), !touch.committed else { continue }
            if let hit = ChineseInputController.t9MarkFlickDirection(
                dx: touch.point.x - touch.startPoint.x,
                dy: touch.point.y - touch.startPoint.y,
                threshold: Self.nineKeyMarkFlickDistance
            ) {
                return ChineseInputController.NineKeyMarkPreview(
                    keyFrame: touch.key.frame,
                    direction: hit.direction,
                    mark: hit.mark
                )
            }
        }
        return nil
    }

    func commitNineKeyMarkFlick(_ touch: ActiveTouch) -> Bool {
        guard isNineKeyMarkKey(touch.key),
              let mark = ChineseInputController.t9MarkFlick(
                  dx: touch.point.x - touch.startPoint.x,
                  dy: touch.point.y - touch.startPoint.y,
                  threshold: Self.nineKeyMarkFlickDistance
              ) else { return false }
        if chinese.isComposing { _ = commitChineseComposition() }
        writeChinese(mark, source: "chinese_one_flick")
        onChange?()
        return true
    }

    private func typeChineseOne() {
        let wasComposing = chinese.isComposing
        if wasComposing { _ = commitChineseComposition() }
        let now = clock()
        let currentBefore = typingContext ?? ""
        let marks = ChineseInputController.idleMarks
        if !wasComposing,
           let previous = lastChineseMarkTap,
           now - previous.at <= Self.chineseMarkCycleWindow,
           (target.selectedText ?? "").isEmpty,
           currentBefore == previous.before,
           currentBefore.hasSuffix(marks[previous.index]) {
            let nextIndex = (previous.index + 1) % marks.count
            let mark = marks[nextIndex]
            let baseBefore = String(currentBefore.dropLast())
            target.deleteBackward()
            writeChinese(mark, source: "chinese_one_cycle", before: baseBefore)
            lastChineseMarkTap = (nextIndex, now, baseBefore + mark)
        } else {
            let mark = marks[0]
            writeChinese(mark, source: "chinese_one", before: currentBefore)
            lastChineseMarkTap = (0, now, currentBefore + mark)
        }
        onChange?()
    }

    func commitChineseMark(_ mark: String) {
        writeChinese(mark, source: "chinese_one_pick")
    }

    /// Nine-key's 分隔 key: splits the open syllable without writing to the host.
    @discardableResult
    func separateChineseSyllable() -> Bool {
        let took = chinese.separate()
        if took { onChange?() }
        return took
    }

    /// Confirms every open syllable with its first candidate and writes the text once. True when
    /// there was a composition, even if it produced no text.
    @discardableResult
    func commitChineseComposition() -> Bool {
        guard language == .chinese, chinese.isComposing else { return false }
        let text = chinese.confirmAll()
        guard !text.isEmpty else { return true }
        writeChinese(text, source: "chinese")
        return true
    }

    /// Picks a candidate on the current page; writes the text when the composition ends.
    @discardableResult
    func selectChineseCandidate(_ index: Int) -> Bool {
        let text = chinese.select(index)
        if let text, !text.isEmpty { writeChinese(text, source: "chinese_candidate") }
        onChange?()
        return text != nil
    }

    /// Picks a candidate by its absolute index across pages.
    @discardableResult
    func selectChineseCandidate(absolute index: Int) -> Bool {
        let text = chinese.select(absolute: index)
        if let text, !text.isEmpty { writeChinese(text, source: "chinese_candidate") }
        onChange?()
        return text != nil
    }

    func commitChineseEmoji(_ emoji: String) {
        guard !emoji.isEmpty else { return }
        if chinese.isComposing { chinese.discard() }
        writeChinese(emoji, source: "chinese_emoji")
        onChange?()
    }

    func commitChineseEmoticon(_ emoticon: String) {
        guard !emoticon.isEmpty else { return }
        if chinese.isComposing { _ = commitChineseComposition() }
        writeChinese(emoticon, source: "chinese_emoticon")
        onChange?()
    }

    func pickChinesePinyin(_ pinyin: String) {
        chinese.pickPinyin(pinyin)
        onChange?()
    }

    /// Delete while composing takes back one pinyin key and writes nothing to the host.
    @discardableResult
    func deleteChineseBackward() -> Bool {
        guard chinese.deleteBackward() else { return false }
        onChange?()
        return true
    }

    /// Delete what Hex learned since this keyboard last cleared: the keyboard owns the open
    /// Rime user dictionary, so it clears it here (finalize, remove `.userdb`, initialize) and
    /// records the generation. Called when the keyboard appears and from the Darwin notification.
    func applyChineseLearningResetIfNeeded() {
        let settings = ChineseLearningSettings()
        guard settings.needsReset else { return }
        chinese.clearLearning()
        settings.markResetApplied()
        onChange?()
    }

    /// The field, cursor or text moved outside these keys: drop the composition, write nothing.
    func discardChineseComposition() {
        guard chinese.isComposing else { return }
        chinese.discard()
        onChange?()
    }

    /// The host reported a text change. A change that is not ours discards the composition; our
    /// own commits leave no composition, so there is no echo to match.
    func chineseHostTextChanged() {
        guard chinese.isComposing else { return }
        chinese.hostTextChanged(
            before: target.documentContextBeforeInput,
            after: target.documentContextAfterInput,
            document: target.documentIdentifier,
            selection: target.selectedText
        )
        if !chinese.isComposing { onChange?() }
    }

    /// The cursor or a selection moved outside the keyboard.
    func chineseHostSelectionChanged() {
        guard chinese.isComposing else { return }
        chinese.hostSelectionChanged(
            before: target.documentContextBeforeInput,
            after: target.documentContextAfterInput,
            selection: target.selectedText
        )
        if !chinese.isComposing { onChange?() }
    }

    private func chineseHostSnapshot() -> ChineseInputController.HostSnapshot {
        ChineseInputController.HostSnapshot(
            before: target.documentContextBeforeInput ?? "",
            after: target.documentContextAfterInput,
            document: target.documentIdentifier,
            selection: target.selectedText ?? ""
        )
    }

    private func writeChinese(_ text: String, source: String, before: String? = nil) {
        guard !text.isEmpty else { return }
        // The composition is already cleared, so the host's textDidChange callback cannot mistake
        // this write for an outside edit.
        rememberTypingContext(before: before ?? target.documentContextBeforeInput, inserted: text)
        target.insertText(text)
        typingLog?.edit("chinese", [
            TypingLogField("inserted", .string(text)),
            TypingLogField("src", .string(source)),
        ])
        layerState.didInsert(text)
        didEdit()
        typingLog?.context("chinese")
    }
}
