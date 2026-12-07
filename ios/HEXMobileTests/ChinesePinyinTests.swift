import UIKit
import XCTest
@testable import HEX

/// The 26-key pinyin stage: data, composition, commits, the host-snapshot lifecycle, pinyin
/// aliases and the Labs gate. The nine-key schema is exercised only where it shares the data.
@MainActor
final class ChinesePinyinTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        suiteName = "ChinesePinyinTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func temporaryEngine() throws -> PinyinEngine {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChinesePinyinTests-\(UUID().uuidString)")
        return try PinyinEngine.start(userDirectory: directory)
    }

    private func session(_ layout: PinyinLayout = .qwerty, keys: String = "") throws -> PinyinSession {
        let session = PinyinSession(engine: try temporaryEngine(), layout: layout)
        keys.forEach { session.type($0) }
        return session
    }

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("ChinesePinyinTests-\(UUID().uuidString)")
    }

    private func engine(_ text: String = "") -> (FixtureTextTarget, FullKeyboardEngine) {
        let target = FixtureTextTarget(text: text)
        target.autocapitalizationType = UITextAutocapitalizationType.none
        let engine = FullKeyboardEngine(
            target: target,
            autocorrect: AutocorrectEngine(learnedWords: LearnedWordsStore(defaults: defaults))
        )
        engine.width = 393
        engine.language = .chinese
        // Keep test runs from learning into the App Group; the user dictionary is a throwaway.
        engine.chinese.userDirectory = temporaryDirectory()
        engine.configureForField()
        return (target, engine)
    }

    private func tap(_ engine: FullKeyboardEngine, _ kind: KeyKind) {
        let key = engine.layout.key(kind)!
        let point = CGPoint(x: key.frame.midX, y: key.frame.midY)
        engine.touchBegan(id: 1, at: point)
        engine.touchEnded(id: 1, at: point)
    }

    private func type(_ keys: String, into engine: FullKeyboardEngine) {
        for key in keys {
            tap(engine, .character(String(key)))
        }
    }

    // MARK: - Direct session

    func testQwertyTypeAndCommit() throws {
        let session = try session(keys: "nihao")
        XCTAssertTrue(session.isComposing)
        XCTAssertEqual(session.input, "nihao")
        XCTAssertEqual(session.pending, "ni hao")
        XCTAssertEqual(session.candidates.first?.text, "你好")
        XCTAssertEqual(session.select(0), "你好")
        XCTAssertFalse(session.isComposing)
        XCTAssertTrue(session.candidates.isEmpty)
    }

    func testQwertyIgnoresOtherKeys() throws {
        let session = try session(keys: "'2N")
        XCTAssertFalse(session.isComposing)
        "xi'an".forEach { session.type($0) }
        XCTAssertEqual(session.input, "xi'an")
        XCTAssertEqual(session.candidates.first?.text, "西安")
    }

    func testTypingAgainAfterDeletingTheWholeComposition() throws {
        let session = try session(keys: "nihao")
        for _ in 0..<5 { session.deleteBackward() }
        XCTAssertFalse(session.isComposing)
        "tou".forEach { _ = session.type($0) }
        XCTAssertEqual(session.input, "tou")
        XCTAssertFalse(session.candidates.isEmpty, "candidates return after deleting the whole composition")
    }

    func testNineKeyTypingAgainAfterDeletingTheWholeComposition() throws {
        let session = try session(.t9, keys: "64426")
        for _ in 0..<5 { session.deleteBackward() }
        XCTAssertFalse(session.isComposing)
        "868".forEach { _ = session.type($0) }
        XCTAssertEqual(session.input, "868")
        XCTAssertFalse(session.candidates.isEmpty, "candidates return after deleting the whole nine-key composition")
    }

    func testTypingAgainAfterCommittingThenDeleting() throws {
        let session = try session(keys: "nihao")
        XCTAssertEqual(session.select(0), "你好")
        XCTAssertFalse(session.isComposing)
        "tou".forEach { _ = session.type($0) }
        XCTAssertFalse(session.candidates.isEmpty)
        for _ in 0..<3 { session.deleteBackward() }
        XCTAssertFalse(session.isComposing)
        "tou".forEach { _ = session.type($0) }
        XCTAssertFalse(session.candidates.isEmpty, "candidates return after a commit and a full delete")
    }

    func testPartialSelectAndDelete() throws {
        let session = try session(keys: "nihao")
        let you = try XCTUnwrap(session.candidates.firstIndex { $0.text == "你" })
        XCTAssertNil(session.select(you))
        XCTAssertEqual(session.confirmed, "你")
        XCTAssertEqual(session.pending, "hao")
        XCTAssertEqual(session.candidates.first?.text, "好")

        session.deleteBackward()
        XCTAssertEqual(session.input, "niha")
        XCTAssertEqual(session.confirmed, "你", "deleting the open part keeps the chosen character")
        session.deleteBackward()
        session.deleteBackward()
        XCTAssertEqual(session.input, "ni")
        XCTAssertEqual(session.candidates.first?.text, "你")
        XCTAssertEqual(session.select(0), "你")
    }

    func testPagingReadsAcrossPagesWithoutChangingIt() throws {
        let session = try session(keys: "shi")
        XCTAssertEqual(session.candidates.count, 5, "the schema asks for five candidates a page")
        XCTAssertFalse(session.previousPage())
        let first = session.candidates
        XCTAssertTrue(session.nextPage())
        XCTAssertEqual(session.pageIndex, 1)
        XCTAssertNotEqual(session.candidates, first)
        XCTAssertTrue(session.previousPage())
        XCTAssertEqual(session.candidates, first)

        let all = session.candidates(from: 0, limit: 12)
        XCTAssertEqual(all.count, 12)
        XCTAssertEqual(Array(all.prefix(5)), first)
        XCTAssertEqual(session.pageIndex, 0, "reading does not change the page")
        XCTAssertEqual(session.select(absolute: 7), all[7].text)
    }

    func testSentenceCandidates() throws {
        let session = try session(keys: "jintiantianqihenhao")
        XCTAssertEqual(session.candidates.first?.text, "今天天气很好")
    }

    func testLveNveAliases() throws {
        XCTAssertEqual(try session(keys: "lve").candidates.first?.text, "率")
        XCTAssertEqual(try session(keys: "nve").candidates.first?.text, "女")
        XCTAssertEqual(try session(keys: "lv").candidates.first?.text, "率")
        XCTAssertEqual(try session(keys: "nv").candidates.first?.text, "女")
        XCTAssertEqual(try session(keys: "lue").candidates.first?.text, "略")
        XCTAssertEqual(try session(keys: "nue").candidates.first?.text, "虐")

        let nine = try session(.t9, keys: "583")
        XCTAssertEqual(nine.candidates.first?.text, "率")
        XCTAssertTrue(nine.candidates.contains { $0.comment == "lv" || $0.comment == "lue" })
    }

    func testT9SchemaHasTheCommittedData() throws {
        let nine = try session(.t9, keys: "64426")
        XCTAssertEqual(nine.candidates.first?.text, "你好")
        XCTAssertEqual(nine.candidates.first?.comment, "ni hao")
        XCTAssertEqual(nine.select(0), "你好")
    }

    func testNineKeyPreeditReadsAsPinyin() throws {
        let session = try session(.t9, keys: "64426")
        XCTAssertEqual(session.displayPreedit, "ni hao")
        session.pickPinyin("ni")
        XCTAssertEqual(session.displayPreedit, "ni hao", "a picked syllable reads back in place")
    }

    // MARK: - Engine integration

    func testSpaceConfirmsWithoutTypingASpace() {
        let (target, engine) = engine()
        type("nihao", into: engine)
        XCTAssertTrue(engine.isChineseComposing)
        XCTAssertEqual(target.text, "", "pinyin stays out of the host")

        tap(engine, .space)
        XCTAssertEqual(target.text, "你好")
        XCTAssertFalse(engine.isChineseComposing)
    }

    func testCandidateCommits() {
        let (target, engine) = engine()
        type("nihao", into: engine)
        XCTAssertTrue(engine.selectChineseCandidate(0))
        XCTAssertEqual(target.text, "你好")
        XCTAssertFalse(engine.isChineseComposing)
    }

    func testLayerSwitchConfirmsFirst() {
        let (target, engine) = engine()
        type("nihao", into: engine)
        tap(engine, .layerSwitch(.numbers))
        XCTAssertEqual(target.text, "你好")
        XCTAssertFalse(engine.isChineseComposing)
    }

    func testReturnConfirmsBeforeTheBreak() {
        let (target, engine) = engine()
        type("nihao", into: engine)
        tap(engine, .returnKey)
        XCTAssertEqual(target.text, "你好\n")
        XCTAssertFalse(engine.isChineseComposing)
    }

    func testDeleteTakesPinyinBackWithoutTouchingTheHost() {
        let (target, engine) = engine()
        type("nih", into: engine)
        tap(engine, .delete)
        XCTAssertEqual(target.text, "")
        XCTAssertEqual(engine.chinese.candidates.first?.text, "你")
        XCTAssertTrue(engine.isChineseComposing)
    }

    func testOutsideTextChangeDiscardsWithoutWriting() {
        let (target, engine) = engine()
        type("nihao", into: engine)
        target.insertText("X")
        engine.textDidChange()
        XCTAssertFalse(engine.isChineseComposing)
        XCTAssertEqual(target.text, "X", "the composition is not written into the changed field")
    }

    func testOutsideSelectionChangeDiscards() {
        let (target, engine) = engine("hello")
        type("nihao", into: engine)
        target.selectedText = "hello"
        engine.chineseHostSelectionChanged()
        XCTAssertFalse(engine.isChineseComposing)
    }

    func testCursorMoveDiscards() {
        let (target, engine) = engine("hello")
        type("nihao", into: engine)
        target.adjustTextPosition(byCharacterOffset: -2)
        engine.chineseHostSelectionChanged()
        XCTAssertFalse(engine.isChineseComposing)
    }

    func testFieldChangeAndHideDiscard() {
        let (target, engine) = engine()
        type("nihao", into: engine)
        engine.configureForField()
        XCTAssertFalse(engine.isChineseComposing)

        type("nihao", into: engine)
        XCTAssertTrue(engine.isChineseComposing)
        engine.discardChineseComposition()
        XCTAssertFalse(engine.isChineseComposing)
        XCTAssertEqual(target.text, "")
    }

    // MARK: - Nine-key

    private func nineKeyEngine(_ text: String = "") -> (FixtureTextTarget, FullKeyboardEngine) {
        let (target, engine) = engine(text)
        engine.letterLayout = .t9
        return (target, engine)
    }

    func testNineKeyTypesDigitsAsPinyin() {
        let (target, engine) = nineKeyEngine()
        XCTAssertEqual(engine.layout.letters, KeyboardLetterLayout.t9)
        type("64426", into: engine)
        XCTAssertEqual(target.text, "", "T9 digits stay out of the host")
        XCTAssertEqual(engine.chinese.candidates.first?.text, "你好")
        XCTAssertEqual(engine.chinese.candidates.first?.comment, "ni hao")

        tap(engine, .space)
        XCTAssertEqual(target.text, "你好")
        XCTAssertFalse(engine.isChineseComposing)
    }

    func testNineKeyPreeditIsSyllablesNotDigits() {
        let (_, engine) = nineKeyEngine()
        type("64426", into: engine)
        XCTAssertEqual(engine.chinese.preedit, "ni hao", "the bar reads ni hao, not 64426")
    }

    func testNineKeyPageKeyTapWithDriftStaysOnNumbers() {
        let (target, engine) = nineKeyEngine()
        let numbers = engine.layout.key(.layerSwitch(.numbers))!
        let point = CGPoint(x: numbers.frame.midX, y: numbers.frame.midY)
        engine.touchBegan(id: 4, at: point)
        engine.touchMoved(id: 4, to: CGPoint(x: point.x + 1, y: point.y + 1))
        engine.touchEnded(id: 4, at: CGPoint(x: point.x + 1, y: point.y + 1))
        XCTAssertEqual(engine.layout.layer, .numbers, "a tap with a little drift stays on the numbers")
        XCTAssertEqual(target.text, "")
    }

    func testNineKeyABCSwitchesLanguageWithoutChangingChineseLayout() {
        let (target, engine) = nineKeyEngine()
        var steps: [Int] = []
        engine.onLanguageSwipe = { steps.append($0) }
        type("64426", into: engine)
        tap(engine, .languageSwitch)
        XCTAssertEqual(target.text, "你好")
        XCTAssertEqual(steps, [1])

        defaults.set(true, forKey: ChineseKeyboardExperiment.key)
        let settings = LanguageSettings(defaults: defaults)
        settings.keyboardLanguages = [.chinese, .english]
        settings.currentKeyboardLanguage = .chinese
        settings.setLetterLayout(.t9, for: .chinese)

        let view = FullKeyboardView(model: KeyboardViewModel(), target: FixtureTextTarget())
        view.languageSettings = settings
        view.frame = CGRect(x: 0, y: 0, width: 440, height: 320)
        view.layoutIfNeeded()
        XCTAssertEqual(view.engine.language, .chinese)
        XCTAssertEqual(view.engine.letterLayout, .t9)

        tap(view.engine, .languageSwitch)
        XCTAssertEqual(view.engine.language, .english)
        XCTAssertEqual(settings.letterLayout(for: .chinese), .t9)

        view.switchLanguage(by: 1)
        XCTAssertEqual(view.engine.language, .chinese)
        XCTAssertEqual(view.engine.letterLayout, .t9)
    }

    func testNineKeyOneCommitsThenTypesPunctuationAndSeparatorSplits() {
        let (target, engine) = nineKeyEngine()
        type("94", into: engine)
        tap(engine, .chineseSeparator)
        XCTAssertTrue(engine.isChineseComposing, "分隔 splits the syllable, not the host")
        XCTAssertEqual(target.text, "")
        XCTAssertTrue(engine.chinese.preedit.hasSuffix("'"), "分隔 must show a visible syllable separator: got \(engine.chinese.preedit)")
        type("26", into: engine)
        XCTAssertTrue(engine.chinese.preedit.contains("'"), "preedit keeps the explicit separator: got \(engine.chinese.preedit)")
        let splitCandidates = engine.chinese.candidates(from: 0, limit: 10).map(\.text)
        XCTAssertTrue(splitCandidates.contains("西安"), "94'26 should yield 西安, got \(splitCandidates)")

        // Delete removes the second syllable and then the separator cleanly.
        tap(engine, .delete)
        tap(engine, .delete)
        XCTAssertTrue(engine.chinese.preedit.hasSuffix("'"))
        tap(engine, .delete)
        XCTAssertFalse(engine.chinese.preedit.contains("'"))

        engine.chinese.discard()
        type("64", into: engine)
        tap(engine, .chineseSeparator)
        type("426", into: engine)
        XCTAssertEqual(engine.chinese.candidates.first?.text, "你好")

        // While composing, 1 confirms the words and then types its mark, as Apple's does.
        tap(engine, .character("1"))
        XCTAssertEqual(target.text, "你好，")
        XCTAssertFalse(engine.isChineseComposing)

        tap(engine, .character("1"))
        XCTAssertEqual(target.text, "你好。", "rapid taps on 1 replace the previous mark")
        tap(engine, .character("1"))
        XCTAssertEqual(target.text, "你好？")
    }

    func testNineKeySeparatorDoesNothingWhenIdle() {
        let (target, engine) = nineKeyEngine()
        tap(engine, .chineseSeparator)
        XCTAssertEqual(target.text, "")
        XCTAssertFalse(engine.isChineseComposing)
    }

    func testNineKeyPinyinOptionsNarrowCandidates() {
        let (_, engine) = nineKeyEngine()
        type("64426", into: engine)
        let options = engine.chinese.pinyinOptions
        XCTAssertTrue(options.contains("ni"), "the open digit run offers its syllables")

        engine.pickChinesePinyin("ni")
        XCTAssertEqual(engine.chinese.candidates.first?.text, "你好")
        XCTAssertTrue(engine.isChineseComposing)
        engine.discardChineseComposition()
    }

    func testNineKeyLayoutMatchesApples() {
        let layout = KeyboardLayout(
            width: 440,
            showsGlobe: true,
            showsEmoji: true,
            language: .chinese,
            letters: .t9
        )
        XCTAssertEqual(layout.letters, KeyboardLetterLayout.t9)
        XCTAssertEqual(layout.metrics.nineKeyBar, true)
        for digit in 1...9 {
            let key = layout.key(.character(String(digit)))
            XCTAssertNotNil(key, "key \(digit)")
            XCTAssertEqual(key?.row, (digit - 1) / 3)
            XCTAssertEqual(key?.subLabel, digit == 1 ? ChineseInputController.idleMarksLabel : KeyboardNumberPad.letters(for: String(digit)))
        }
        XCTAssertEqual(layout.key(.character("1"))?.subLabel, "，。？！")
        XCTAssertEqual(layout.keys.filter { $0.character != nil }.count, 9)
        XCTAssertNil(layout.key(.character("a")))
        XCTAssertNil(layout.key(.shift))
        XCTAssertEqual(layout.key(.layerSwitch(.numbers))?.label, "123")
        XCTAssertEqual(layout.key(.layerSwitch(.symbols))?.label, "#@¥")
        XCTAssertEqual(layout.key(.languageSwitch)?.label, "ABC")
        XCTAssertEqual(layout.key(.languageSwitch)?.row, 2, "ABC stays in Apple's cell")
        XCTAssertNotNil(layout.key(.delete))
        XCTAssertNotNil(layout.key(.chineseSeparator))
        XCTAssertNotNil(layout.key(.chinesePinyinOptions))

        // Apple's five columns: 80 pt keycaps 8 pt in, 6.33 pt gaps, 49 pt tall on 56 pt rows.
        let abc = layout.key(.character("2"))!.frame
        XCTAssertEqual(abc.width, 79.73, accuracy: 0.2)
        XCTAssertEqual(abc.height, 48.84, accuracy: 0.2)
        XCTAssertEqual(abc.minX, 180.13, accuracy: 0.2)
        XCTAssertEqual(layout.key(.character("4"))!.frame.minY - abc.maxY, 7, accuracy: 0.2)
        XCTAssertEqual(layout.metrics.stripHeight, 66)
        XCTAssertEqual(layout.metrics.stripTextCenter, 44)
        XCTAssertEqual(layout.key(.space)?.frame.width ?? 0, 165.8, accuracy: 0.3)
        XCTAssertEqual(layout.key(.returnKey)?.frame.height ?? 0, 104.67, accuracy: 0.3)
        XCTAssertEqual(layout.key(.hex)?.row, -1, "the Hex key sits in the strip")

        let withRow = KeyboardLayout(width: 393, language: .chinese, letters: .t9, numberRow: true)
        let withoutRow = KeyboardLayout(width: 393, language: .chinese, letters: .t9)
        XCTAssertEqual(withRow, withoutRow, "nine-key has no number row")
        XCTAssertEqual(withRow.totalHeight, withoutRow.totalHeight)

        // 123 keeps the letters' height: occupying the number row there hid the field.
        let numbers = KeyboardLayout(width: 393, layer: .numbers, language: .chinese, letters: .t9, numberRow: true)
        XCTAssertEqual(numbers.totalHeight, withoutRow.totalHeight, accuracy: 0.001)
        XCTAssertEqual(numbers.metrics.stripHeight, 66)
    }

    func testNineKeyReturnConfirmsWithoutANewLine() {
        let (target, engine) = nineKeyEngine()
        type("64426", into: engine)
        tap(engine, .returnKey)
        XCTAssertEqual(target.text, "你好")
        XCTAssertFalse(engine.isChineseComposing)
    }

    func testNineKeyDeleteStepsBackThroughDigitsAndPicks() throws {
        let session = try session(.t9, keys: "64426")
        session.pickPinyin("ni")
        XCTAssertEqual(session.input, "ni'426")
        session.deleteBackward()
        XCTAssertEqual(session.input, "ni'42")
        session.deleteBackward()
        session.deleteBackward()
        XCTAssertEqual(session.input, "ni'")
        session.deleteBackward()
        XCTAssertEqual(session.input, "6", "a picked syllable returns to its digits and takes one back")
        session.deleteBackward()
        XCTAssertFalse(session.isComposing)
    }

    func testNineKeyEngineDeleteThenRetypeLoadsCandidates() {
        let (_, engine) = nineKeyEngine()
        type("868", into: engine)
        XCTAssertFalse(engine.chinese.candidates.isEmpty)
        for _ in 0..<3 { tap(engine, .delete) }
        XCTAssertFalse(engine.isChineseComposing)
        type("868", into: engine)
        XCTAssertEqual(engine.chinese.preedit, "tou")
        XCTAssertFalse(engine.chinese.candidates.isEmpty, "candidates load after deleting and retyping")
    }

    func testNineKeyEngineCommitDeleteThenRetypeLoadsCandidates() {
        let (target, engine) = nineKeyEngine()
        type("64426", into: engine)
        tap(engine, .space)
        XCTAssertEqual(target.text, "你好")
        type("868", into: engine)
        for _ in 0..<3 { tap(engine, .delete) }
        XCTAssertFalse(engine.isChineseComposing)
        type("868", into: engine)
        XCTAssertFalse(engine.chinese.candidates.isEmpty, "candidates load after a commit, delete and retype")
    }

    func testNineKeyEnginePickedPinyinDeleteThenRetypeLoadsCandidates() {
        let (_, engine) = nineKeyEngine()
        type("868", into: engine)
        engine.chinese.pickPinyin("tou")
        XCTAssertTrue(engine.isChineseComposing)
        for _ in 0..<4 { tap(engine, .delete) }
        XCTAssertFalse(engine.isChineseComposing)
        type("868", into: engine)
        XCTAssertFalse(engine.chinese.candidates.isEmpty, "candidates load after a picked syllable is deleted")
    }

    func testLayoutSwitchStartsANewSessionWithTheNewSchema() {
        let (_, engine) = engine()
        engine.letterLayout = .qwerty
        type("ni", into: engine)
        XCTAssertTrue(engine.isChineseComposing)
        engine.letterLayout = .t9
        XCTAssertFalse(engine.isChineseComposing, "switching layout drops the old composition")
        type("64426", into: engine)
        XCTAssertEqual(engine.chinese.candidates.first?.text, "你好", "the nine-key session starts on the nine-key schema")
    }

    func testPinyinOptionsCloseWhenTheCompositionEnds() {
        let view = FullKeyboardView(model: KeyboardViewModel(), target: FixtureTextTarget())
        view.languageOverride = .chinese
        view.letterLayoutOverride = .t9
        view.frame = CGRect(x: 0, y: 0, width: 393, height: 310)
        view.layoutIfNeeded()
        func tap(_ kind: KeyKind) {
            let key = view.engine.layout.key(kind)!
            let point = CGPoint(x: key.frame.midX, y: key.frame.midY)
            view.engine.touchBegan(id: 1, at: point)
            view.engine.touchEnded(id: 1, at: point)
        }
        "868".forEach { tap(.character(String($0))) }
        XCTAssertTrue(view.engine.isChineseComposing)
        view.chineseBar.togglePinyinOptions()
        XCTAssertTrue(view.chineseBar.isShowingPinyinOptions)
        for _ in 0..<3 { tap(.delete) }
        XCTAssertFalse(view.engine.isChineseComposing)
        XCTAssertFalse(view.chineseBar.isShowingPinyinOptions, "the picker closes with the composition")
    }

    func testNineKeyEngineRetypesAfterADictationInsertAndDelete() {
        let (target, engine) = nineKeyEngine("打篮球")
        engine.textDidChange()
        XCTAssertEqual(target.text, "打篮球")
        type("868", into: engine)
        XCTAssertFalse(engine.chinese.candidates.isEmpty)
        for _ in 0..<3 { tap(engine, .delete) }
        XCTAssertFalse(engine.isChineseComposing)
        type("868", into: engine)
        XCTAssertFalse(engine.chinese.candidates.isEmpty, "candidates load after a dictation insert, delete and retype")
    }

    func testNineKeyLetterInput() throws {
        let empty = try session(.t9, keys: "")
        XCTAssertTrue(empty.typeLetter("b"))
        XCTAssertEqual(empty.input, "b")
        XCTAssertFalse(empty.candidates.isEmpty)
        let digits = try session(.t9, keys: "64")
        XCTAssertTrue(digits.typeLetter("b"))
        XCTAssertFalse(digits.candidates.isEmpty)
        let letters = try session(.t9, keys: "")
        letters.typeLetter("n")
        letters.typeLetter("i")
        XCTAssertTrue(letters.typeLetter("b"))
        XCTAssertFalse(letters.candidates.isEmpty)
    }

    func testNineKeyLongPressLettersPicksALetter() {
        let (_, engine) = nineKeyEngine()
        let two = engine.layout.key(.character("2"))!
        engine.touchBegan(id: 1, at: CGPoint(x: two.frame.midX, y: two.frame.midY))
        XCTAssertTrue(engine.openAccentMenuIfEligible(forTouch: 1))
        let menu = try! XCTUnwrap(engine.activeAccentMenu)
        XCTAssertEqual(menu.style, .cross)
        XCTAssertEqual(menu.options, ["ABC", "A", "B", "C"])
        XCTAssertEqual(menu.selectedIndex, 0)
        XCTAssertLessThan(menu.cellFrames[1].midX, menu.cellFrames[0].midX)
        XCTAssertLessThan(menu.cellFrames[2].midY, menu.cellFrames[0].midY)
        XCTAssertGreaterThan(menu.cellFrames[3].midX, menu.cellFrames[0].midX)
        let cell = menu.cellFrames[menu.options.firstIndex(of: "B")!]
        engine.touchMoved(id: 1, to: CGPoint(x: cell.midX, y: cell.midY))
        engine.touchEnded(id: 1, at: CGPoint(x: cell.midX, y: cell.midY))
        XCTAssertEqual(engine.chinese.preedit, "b")
        XCTAssertEqual(engine.chinese.candidates.first?.text, "不")
    }

    func testNineKeyLongPressFourLettersDownArmAndCenter() {
        let (_, engine) = nineKeyEngine()
        let nine = engine.layout.key(.character("9"))!
        engine.touchBegan(id: 1, at: CGPoint(x: nine.frame.midX, y: nine.frame.midY))
        XCTAssertTrue(engine.openAccentMenuIfEligible(forTouch: 1))
        let menu = try! XCTUnwrap(engine.activeAccentMenu)
        XCTAssertEqual(menu.style, .cross)
        XCTAssertEqual(menu.options, ["WXYZ", "W", "X", "Y", "Z"])
        let downCell = menu.cellFrames[4]
        XCTAssertGreaterThan(downCell.midY, menu.cellFrames[0].midY)
        let farDown = CGPoint(x: downCell.midX, y: downCell.maxY + 20)
        engine.touchMoved(id: 1, to: farDown)
        engine.touchEnded(id: 1, at: farDown)
        XCTAssertEqual(engine.chinese.preedit, "z")

        engine.discardChineseComposition()
        engine.touchBegan(id: 2, at: CGPoint(x: nine.frame.midX, y: nine.frame.midY))
        XCTAssertTrue(engine.openAccentMenuIfEligible(forTouch: 2))
        engine.touchEnded(id: 2, at: CGPoint(x: nine.frame.midX, y: nine.frame.midY))
        XCTAssertTrue(engine.chinese.isComposing)
    }

    func testNineKeyOneLongPressPicksAMark() {
        let (target, engine) = nineKeyEngine()
        XCTAssertEqual(engine.layout.key(.character("1"))?.subLabel, "，。？！")
        let one = engine.layout.key(.character("1"))!
        engine.touchBegan(id: 1, at: CGPoint(x: one.frame.midX, y: one.frame.midY))
        XCTAssertTrue(engine.openAccentMenuIfEligible(forTouch: 1))
        let menu = try! XCTUnwrap(engine.activeAccentMenu)
        XCTAssertEqual(menu.style, .cross)
        XCTAssertEqual(menu.options, ["，。？！", "，", "。", "？", "！"])
        let cell = menu.cellFrames[menu.options.firstIndex(of: "？")!]
        engine.touchMoved(id: 1, to: CGPoint(x: cell.midX, y: cell.midY))
        engine.touchEnded(id: 1, at: CGPoint(x: cell.midX, y: cell.midY))
        XCTAssertEqual(target.text, "？")
        XCTAssertEqual(engine.layout.key(.character("1"))?.subLabel, "，。？！")
    }

    func testNineKeyOneTapCyclesMarksAndKeepsFace() {
        let (target, engine) = nineKeyEngine()
        var now: TimeInterval = 100
        engine.clock = { now }
        XCTAssertEqual(engine.layout.key(.character("1"))?.subLabel, "，。？！")
        tap(engine, .character("1"))
        XCTAssertEqual(target.text, "，")
        XCTAssertEqual(engine.layout.key(.character("1"))?.subLabel, "，。？！")
        now += 0.2
        tap(engine, .character("1"))
        XCTAssertEqual(target.text, "。")
        now += 0.2
        tap(engine, .character("1"))
        XCTAssertEqual(target.text, "？")
        now += 0.2
        tap(engine, .character("1"))
        XCTAssertEqual(target.text, "！")
        now += 0.2
        tap(engine, .character("1"))
        XCTAssertEqual(target.text, "，")
        now += 1.0
        tap(engine, .character("1"))
        XCTAssertEqual(target.text, "，，")
        now += 0.2
        tap(engine, .character("1"))
        XCTAssertEqual(target.text, "，。")
    }

    func testNineKeyOneDirectionalFlicksTypeMarks() {
        let (target, engine) = nineKeyEngine()
        let one = engine.layout.key(.character("1"))!
        let center = CGPoint(x: one.frame.midX, y: one.frame.midY)
        let directions: [(CGPoint, String)] = [
            (CGPoint(x: center.x - 45, y: center.y), "，"),
            (CGPoint(x: center.x, y: center.y - 45), "。"),
            (CGPoint(x: center.x + 60, y: center.y), "？"),
            (CGPoint(x: center.x, y: center.y + 60), "！"),
        ]
        var expected = ""
        for (i, (end, mark)) in directions.enumerated() {
            engine.touchBegan(id: i + 1, at: center)
            engine.touchMoved(id: i + 1, to: end)
            engine.touchEnded(id: i + 1, at: end)
            expected += mark
            XCTAssertEqual(target.text, expected)
            XCTAssertFalse(engine.isChineseComposing)
        }

        type("64426", into: engine)
        engine.touchBegan(id: 10, at: center)
        engine.touchMoved(id: 10, to: CGPoint(x: center.x + 60, y: center.y))
        engine.touchEnded(id: 10, at: CGPoint(x: center.x + 60, y: center.y))
        XCTAssertEqual(target.text, "，。？！你好？")
        XCTAssertFalse(engine.isChineseComposing)
    }

    func testNineKeyTapHasNoPopupCallout() {
        let (_, engine) = nineKeyEngine()
        let six = engine.layout.key(.character("6"))!
        engine.touchBegan(id: 1, at: CGPoint(x: six.frame.midX, y: six.frame.midY))
        XCTAssertNil(engine.previewKey)
        engine.touchEnded(id: 1, at: CGPoint(x: six.frame.midX, y: six.frame.midY))
    }

    func testNineKeyLongAndAbbreviatedPinyinLoadsCandidates() throws {
        let long = try session(.t9, keys: "8545555555566")
        XCTAssertFalse(long.candidates.isEmpty)
        let abbr = try session(.t9, keys: "55")
        XCTAssertFalse(abbr.candidates.isEmpty)
    }

    // MARK: - Learning

    func testChineseLearningFollowsLearnHowIType() {
        defaults.set(true, forKey: ChineseKeyboardExperiment.key)
        defaults.set(true, forKey: "experiments.typingJournal")
        let settings = ChineseLearningSettings(defaults: defaults, appliedDefaults: defaults)
        XCTAssertTrue(settings.isEnabled)

        defaults.set(false, forKey: "experiments.typingJournal")
        XCTAssertFalse(settings.isEnabled)

        defaults.set(true, forKey: "experiments.typingJournal")
        defaults.set(false, forKey: ChineseKeyboardExperiment.key)
        XCTAssertFalse(settings.isEnabled, "the Chinese keyboard's own switch still gates it")
    }

    func testResetGenerationAsksForOneClear() {
        let settings = ChineseLearningSettings(defaults: defaults, appliedDefaults: defaults)
        XCTAssertFalse(settings.needsReset)
        settings.requestReset()
        XCTAssertTrue(settings.needsReset)
        settings.markResetApplied()
        XCTAssertFalse(settings.needsReset)
        settings.requestReset()
        XCTAssertEqual(settings.resetGeneration, 2)
        XCTAssertTrue(settings.needsReset)
    }

    func testPickedWordIsLearnedAcrossEngineRestarts() throws {
        let directory = temporaryDirectory()
        let engine = try PinyinEngine.start(userDirectory: directory)
        let first = PinyinSession(engine: engine, layout: .qwerty)
        "shi".forEach { first.type($0) }
        let picked = try XCTUnwrap(first.candidates.dropFirst().first?.text)

        for _ in 0..<2 {
            let session = PinyinSession(engine: engine, layout: .qwerty)
            "shi".forEach { session.type($0) }
            let index = try XCTUnwrap(session.candidates.firstIndex { $0.text == picked })
            XCTAssertEqual(session.select(index), picked)
        }

        // Close the database the way a process end does, then read it back.
        _ = try PinyinEngine.start(userDirectory: directory.appendingPathComponent("restart"))
        let restarted = try PinyinEngine.start(userDirectory: directory)
        let learned = PinyinSession(engine: restarted, layout: .qwerty)
        "shi".forEach { learned.type($0) }
        XCTAssertEqual(learned.candidates.first?.text, picked)
    }

    func testClearLearningForgetsTheUserDictionary() throws {
        let directory = temporaryDirectory()
        let engine = try PinyinEngine.start(userDirectory: directory)
        let session = PinyinSession(engine: engine, layout: .qwerty)
        "shi".forEach { session.type($0) }
        let picked = try XCTUnwrap(session.candidates.dropFirst().first?.text)
        let index = try XCTUnwrap(session.candidates.firstIndex { $0.text == picked })
        XCTAssertEqual(session.select(index), picked)
        XCTAssertTrue(
            (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil))?
                .contains { $0.lastPathComponent.contains(".userdb") } == true,
            "learning keeps a user dictionary"
        )

        engine.clearLearning()
        let after = PinyinSession(engine: engine, layout: .qwerty)
        "shi".forEach { after.type($0) }
        XCTAssertNotEqual(after.candidates.first?.text, picked, "clearing restores the stock order")
    }

    // MARK: - Labs

    func testChineseIsGatedByItsLabsSwitch() {
        defaults.set(false, forKey: ChineseKeyboardExperiment.key)
        XCTAssertNil(KeyboardLanguage.matching("zh-CN", koreanEnabled: true, chineseEnabled: false))
        XCTAssertFalse(
            KeyboardLanguage.selectable(koreanEnabled: true, chineseEnabled: false).contains(.chinese)
        )
        let settings = LanguageSettings(defaults: defaults)
        settings.keyboardLanguages = [.english, .chinese]
        XCTAssertEqual(settings.keyboardLanguages, [.english], "a stored zh is ignored while off")
        settings.currentKeyboardLanguage = .chinese
        XCTAssertNil(settings.currentKeyboardLanguage)

        defaults.set(true, forKey: ChineseKeyboardExperiment.key)
        XCTAssertEqual(
            KeyboardLanguage.matching("zh-CN", koreanEnabled: true, chineseEnabled: true),
            .chinese
        )
        XCTAssertTrue(
            KeyboardLanguage.selectable(koreanEnabled: true, chineseEnabled: true).contains(.chinese)
        )
        settings.keyboardLanguages = [.english, .chinese]
        settings.currentKeyboardLanguage = .chinese
        XCTAssertEqual(settings.keyboardLanguages, [.english, .chinese])
        XCTAssertEqual(settings.currentKeyboardLanguage, .chinese)
    }

    func testCandidateBarShowsCandidatesAndPaging() {
        let bar = ChineseCandidateBarView(frame: CGRect(x: 0, y: 0, width: 393, height: 44))
        bar.reload(preedit: "ni hao", candidates: ["你好", "你"])
        bar.layoutIfNeeded()
        XCTAssertFalse(bar.isHidden)

        var titles: [String] = []
        func collect(_ view: UIView) {
            if let button = view as? UIButton, !button.isHidden, let title = button.title(for: .normal) {
                titles.append(title)
            }
            view.subviews.forEach(collect)
        }
        collect(bar)
        XCTAssertEqual(titles, ["你好", "你"])
        XCTAssertEqual(
            (bar.viewWithAccessibilityIdentifier("chinese-preedit") as? UILabel)?.text,
            "ni hao",
            "the bar keeps one pinyin preedit"
        )
        XCTAssertNil(
            (bar.viewWithAccessibilityIdentifier("chinese-candidate-0") as? UIButton)?.configuration?.subtitle,
            "candidates show characters only, not their pinyin again"
        )
        let ancestor = bar.viewWithAccessibilityIdentifier("chinese-preedit")?.superview
        XCTAssertTrue(ancestor?.superview is UIScrollView, "the pinyin has its own line above the words")
        XCTAssertNotEqual(
            bar.viewWithAccessibilityIdentifier("chinese-preedit")?.superview,
            bar.viewWithAccessibilityIdentifier("chinese-candidate-0")?.superview?.superview,
            "the pinyin stays in place while candidates scroll"
        )
        XCTAssertNotNil(bar.viewWithAccessibilityIdentifier("chinese-candidate-0"))
        XCTAssertEqual(bar.viewWithAccessibilityIdentifier("chinese-expand-candidates")?.isHidden, false)
    }

    func testExpandedCandidatePanelSelectsAndCollapses() {
        let panel = ChineseCandidatePanelView(frame: CGRect(x: 0, y: 0, width: 393, height: 220))
        panel.reload(candidates: ["你好", "你敢", "米高", "提交", "推荐"])
        panel.layoutIfNeeded()
        var selected: Int?
        var collapsed = false
        panel.onSelect = { selected = $0 }
        panel.onCollapse = { collapsed = true }
        (panel.viewWithAccessibilityIdentifier("chinese-grid-candidate-3") as? UIButton)?.sendActions(for: .touchUpInside)
        XCTAssertEqual(selected, 3)
        (panel.viewWithAccessibilityIdentifier("chinese-collapse-candidates") as? UIButton)?.sendActions(for: .touchUpInside)
        XCTAssertTrue(collapsed)
    }

    func testFullKeyboardViewExpandsAndCollapsesChineseCandidates() {
        let target = FixtureTextTarget()
        let view = FullKeyboardView(model: KeyboardViewModel(), target: target)
        view.frame = CGRect(x: 0, y: 0, width: 440, height: 320)
        view.engine.chinese.userDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChinesePinyinTests-\(UUID().uuidString)")
        view.engine.language = .chinese
        view.engine.letterLayout = .t9
        view.layoutIfNeeded()

        for ch in "8545555555566" { _ = view.engine.typeChinese(ch) }
        view.layoutIfNeeded()
        XCTAssertFalse(view.chineseBar.isHidden)
        XCTAssertNil(view.chineseCandidatesPanel)

        let expand = try! XCTUnwrap(view.chineseBar.viewWithAccessibilityIdentifier("chinese-expand-candidates"))
        let expandInView = expand.convert(expand.bounds, to: view)
        let expandHit = view.hitTest(CGPoint(x: expandInView.midX, y: expandInView.midY), with: nil)
        XCTAssertTrue(
            expandHit === expand || expandHit?.isDescendant(of: expand) == true,
            "expand button must receive touches directly without plane intercepting"
        )

        view.setChineseCandidatesExpanded(true)
        view.layoutIfNeeded()
        let panel = try! XCTUnwrap(view.chineseCandidatesPanel)
        XCTAssertTrue(view.plane.isHidden)
        XCTAssertFalse(view.hexKey.isHidden)

        let collapse = try! XCTUnwrap(panel.viewWithAccessibilityIdentifier("chinese-collapse-candidates"))
        let collapseInView = collapse.convert(collapse.bounds, to: view)
        XCTAssertFalse(
            collapseInView.intersects(view.hexKey.frame),
            "collapse button must not overlap the Hex key"
        )
        XCTAssertLessThanOrEqual(collapseInView.maxX, view.hexKey.frame.minX + 0.5)
        let hit = view.hitTest(CGPoint(x: collapseInView.midX, y: collapseInView.midY), with: nil)
        XCTAssertTrue(hit === collapse || hit?.isDescendant(of: collapse) == true)

        view.setChineseCandidatesExpanded(false)
        view.layoutIfNeeded()
        XCTAssertNil(view.chineseCandidatesPanel)
        XCTAssertFalse(view.plane.isHidden)
        XCTAssertFalse(view.hexKey.isHidden)

        // Leading Hex key: row-0 candidates and collapse button also stay clear of hexKey.
        view.hexPlacementOverride = .stripLeading
        view.layoutIfNeeded()
        view.setChineseCandidatesExpanded(true)
        view.layoutIfNeeded()
        let leadingPanel = try! XCTUnwrap(view.chineseCandidatesPanel)
        let leadingCollapse = try! XCTUnwrap(leadingPanel.viewWithAccessibilityIdentifier("chinese-collapse-candidates"))
        let leadingCandidate0 = try! XCTUnwrap(leadingPanel.viewWithAccessibilityIdentifier("chinese-grid-candidate-0"))
        XCTAssertFalse(leadingCollapse.convert(leadingCollapse.bounds, to: view).intersects(view.hexKey.frame))
        XCTAssertFalse(leadingCandidate0.convert(leadingCandidate0.bounds, to: view).intersects(view.hexKey.frame))
        view.setChineseCandidatesExpanded(false)
    }

    func testExpandedCandidateSelectionMatchesAbsoluteIndexOnQwerty() {
        let target = FixtureTextTarget()
        let view = FullKeyboardView(model: KeyboardViewModel(), target: target)
        view.frame = CGRect(x: 0, y: 0, width: 440, height: 320)
        view.engine.chinese.userDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChinesePinyinTests-\(UUID().uuidString)")
        view.engine.language = .chinese
        view.engine.letterLayout = .qwerty
        view.layoutIfNeeded()

        for ch in "shi" { _ = view.engine.typeChinese(ch) }
        view.layoutIfNeeded()
        let candidates = view.engine.chinese.candidates(from: 0, limit: 20)
        XCTAssertGreaterThan(candidates.count, 12)
        let expected = candidates[12].text

        view.setChineseCandidatesExpanded(true)
        view.layoutIfNeeded()
        let panel = try! XCTUnwrap(view.chineseCandidatesPanel)
        let button = try! XCTUnwrap(panel.viewWithAccessibilityIdentifier("chinese-grid-candidate-12") as? UIButton)
        button.sendActions(for: .touchUpInside)
        XCTAssertEqual(target.text, expected)
    }

    func testCompactCandidateBarPutsThePinyinBeforeTheWords() {
        let bar = ChineseCandidateBarView(frame: CGRect(x: 0, y: 0, width: 393, height: 44))
        bar.textCenterY = 25
        bar.reload(preedit: "ni hao", candidates: ["你好", "你"])
        bar.layoutIfNeeded()
        guard let preedit = bar.viewWithAccessibilityIdentifier("chinese-preedit") as? UILabel,
              let candidate = bar.viewWithAccessibilityIdentifier("chinese-candidate-0") as? UIButton else {
            return XCTFail("pinyin and first candidate")
        }
        let preeditFrame = preedit.convert(preedit.bounds, to: bar)
        let candidateFrame = candidate.convert(candidate.bounds, to: bar)
        XCTAssertEqual(preeditFrame.midY, 25, accuracy: 4, "the 26 keys' 44 pt bar keeps Apple's line")
        XCTAssertGreaterThan(candidateFrame.minX, preeditFrame.maxX, "words follow the pinyin, not over it")
    }

    func testPinyinOptionsShowInlineAndOpen() {
        let bar = ChineseCandidateBarView(frame: CGRect(x: 0, y: 0, width: 393, height: 66))
        bar.isTwoLine = true
        bar.reload(
            preedit: "ni hao",
            candidates: ["你好", "你"],
            pinyinOptions: ["ni", "ni hao"]
        )
        bar.layoutIfNeeded()
        let inline = bar.viewWithAccessibilityIdentifier("chinese-pinyin-inline-0") as? UIButton
        XCTAssertNotNil(inline, "the pinyin options sit on the pinyin's line, as Apple's do")
        var picked: String?
        bar.onPickPinyin = { picked = $0 }
        inline?.sendActions(for: .touchUpInside)
        XCTAssertEqual(picked, "ni")

        bar.togglePinyinOptions()
        bar.layoutIfNeeded()
        XCTAssertNotNil(bar.viewWithAccessibilityIdentifier("chinese-pinyin-option-0"))
        (bar.viewWithAccessibilityIdentifier("chinese-pinyin-option-0") as? UIButton)?.sendActions(for: .touchUpInside)
        XCTAssertEqual(picked, "ni")
    }

    func testNineKeyOneFlickPreviewShowsDirectionalCallout() {
        let target = FixtureTextTarget()
        let engine = FullKeyboardEngine(target: target)
        engine.chinese.userDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChinesePinyinTests-\(UUID().uuidString)")
        engine.language = .chinese
        engine.letterLayout = .t9
        engine.width = 430
        guard let one = engine.layout.keys.first(where: { $0.character == "1" }) else {
            return XCTFail("expected 1 key")
        }
        let center = CGPoint(x: one.frame.midX, y: one.frame.midY)
        let bounds = CGRect(x: 0, y: 0, width: 430, height: 310)
        var changes = 0
        engine.onChange = { changes += 1 }

        engine.touchBegan(id: 1, at: center)
        XCTAssertNil(engine.nineKeyMarkPreview)

        let cases: [(CGVector, ChineseInputController.NineKeyMarkDirection, String)] = [
            (CGVector(dx: -26, dy: 0), .left, "，"),
            (CGVector(dx: 0, dy: -26), .up, "。"),
            (CGVector(dx: 26, dy: 0), .right, "？"),
            (CGVector(dx: 0, dy: 26), .down, "！"),
        ]
        for (delta, expectedDir, expectedMark) in cases {
            let beforeChanges = changes
            engine.touchMoved(id: 1, to: CGPoint(x: center.x + delta.dx, y: center.y + delta.dy))
            let preview = engine.nineKeyMarkPreview
            XCTAssertEqual(preview?.direction, expectedDir)
            XCTAssertEqual(preview?.mark, expectedMark)
            XCTAssertGreaterThan(changes, beforeChanges)
            if let preview {
                let (body, _) = KeyCalloutView.directionalGeometry(for: preview, in: bounds)
                switch expectedDir {
                case .left: XCTAssertLessThan(body.midX, one.frame.midX)
                case .right: XCTAssertGreaterThan(body.midX, one.frame.midX)
                case .up: XCTAssertLessThan(body.midY, one.frame.midY)
                case .down: XCTAssertGreaterThan(body.midY, one.frame.midY)
                }
            }
        }

        engine.touchMoved(id: 1, to: center)
        XCTAssertNil(engine.nineKeyMarkPreview)
        engine.touchCancelled(id: 1)
    }

    func testChineseCandidateBarShowsAndCommitsEmojiSuggestions() throws {
        let target = FixtureTextTarget()
        let view = FullKeyboardView(model: KeyboardViewModel(), target: target)
        view.emojiSuggestionsOverride = true
        view.engine.chinese.userDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChinesePinyinTests-\(UUID().uuidString)")
        view.engine.language = .chinese
        view.engine.letterLayout = .t9
        view.frame = CGRect(x: 0, y: 0, width: 430, height: 310)
        view.refreshEmojiKey()
        view.layoutIfNeeded()

        for key in "58" {
            XCTAssertTrue(view.engine.typeChinese(key))
        }
        view.engine.pickChinesePinyin("ku")
        view.layoutIfNeeded()

        XCTAssertEqual(view.engine.chinese.candidates.first?.text, "哭")
        let emojiButton = view.chineseBar.viewWithAccessibilityIdentifier("chinese-emoji-0") as? UIButton
        XCTAssertNotNil(emojiButton, "typing ku (哭) should offer an emoji suggestion")
        XCTAssertEqual(emojiButton?.title(for: .normal), "😭")

        let secondCandidate = view.chineseBar.viewWithAccessibilityIdentifier("chinese-candidate-1") as? UIButton
        XCTAssertNotNil(secondCandidate)

        emojiButton?.sendActions(for: .touchUpInside)
        XCTAssertEqual(target.text, "😭")
        XCTAssertFalse(view.engine.isChineseComposing)

        view.emojiSuggestionsOverride = false
        view.refreshEmojiKey()
        for key in "58" {
            XCTAssertTrue(view.engine.typeChinese(key))
        }
        view.engine.pickChinesePinyin("ku")
        view.layoutIfNeeded()
        XCTAssertNil(view.chineseBar.viewWithAccessibilityIdentifier("chinese-emoji-0"))
    }

    func testCandidateScrollViewsCancelButtonTouchesImmediately() {
        let bar = ChineseCandidateBarView(frame: CGRect(x: 0, y: 0, width: 393, height: 66))
        bar.isTwoLine = true
        bar.reload(preedit: "ni hao", candidates: ["你好", "你敢", "米高"], pinyinOptions: ["ni", "mi"])
        bar.layoutIfNeeded()

        let sampleButton = UIButton(type: .custom)
        XCTAssertFalse(bar.scrollView.delaysContentTouches)
        XCTAssertTrue(bar.scrollView.canCancelContentTouches)
        XCTAssertTrue(bar.scrollView.touchesShouldCancel(in: sampleButton))
        XCTAssertFalse(bar.optionsScroll.delaysContentTouches)
        XCTAssertTrue(bar.optionsScroll.touchesShouldCancel(in: sampleButton))

        let panel = ChineseCandidatePanelView(frame: CGRect(x: 0, y: 0, width: 393, height: 220))
        panel.reload(candidates: ["你好", "你敢", "米高"])
        panel.layoutIfNeeded()
        XCTAssertFalse(panel.scrollView.delaysContentTouches)
        XCTAssertTrue(panel.scrollView.canCancelContentTouches)
        XCTAssertTrue(panel.scrollView.touchesShouldCancel(in: sampleButton))

        var barAlpha: CGFloat = 0
        bar.backgroundColor?.getWhite(nil, alpha: &barAlpha)
        XCTAssertGreaterThan(barAlpha, 0, "keyboard extension drops touches on fully transparent candidate bar")

        var panelAlpha: CGFloat = 0
        panel.backgroundColor?.getWhite(nil, alpha: &panelAlpha)
        XCTAssertGreaterThan(panelAlpha, 0, "keyboard extension drops touches on fully transparent candidate panel")

        let pinyinOptions = ChinesePinyinOptionsView(frame: CGRect(x: 0, y: 0, width: 393, height: 66))
        var optionsAlpha: CGFloat = 0
        pinyinOptions.backgroundColor?.getWhite(nil, alpha: &optionsAlpha)
        XCTAssertGreaterThan(optionsAlpha, 0, "keyboard extension drops touches on fully transparent pinyin options")
    }

    func testChineseStateVersionTracksMutationsOnly() {
        let controller = ChineseInputController()
        controller.userDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChinesePinyinTests-\(UUID().uuidString)")
        let host = ChineseInputController.HostSnapshot(before: "", after: nil, document: nil, selection: "")
        let v0 = controller.stateVersion
        XCTAssertTrue(controller.type("n", host: host))
        let v1 = controller.stateVersion
        XCTAssertGreaterThan(v1, v0)
        _ = controller.candidates(from: 0, limit: 10)
        XCTAssertEqual(controller.stateVersion, v1)
        XCTAssertTrue(controller.deleteBackward())
        XCTAssertGreaterThan(controller.stateVersion, v1)
    }
}

private extension UIView {
    func viewWithAccessibilityIdentifier(_ identifier: String) -> UIView? {
        if accessibilityIdentifier == identifier { return self }
        for subview in subviews {
            if let found = subview.viewWithAccessibilityIdentifier(identifier) { return found }
        }
        return nil
    }
}

@MainActor
extension ChinesePinyinTests {
    func testT9PagingKeepsThePreedit() throws {
        let session = try session(.t9, keys: "64426")
        XCTAssertEqual(session.displayPreedit, "ni hao")
        let first = session.candidates
        XCTAssertTrue(session.nextPage())
        XCTAssertEqual(session.displayPreedit, "ni hao", "paging does not re-read the digits")
        XCTAssertNotEqual(session.candidates, first)
    }

    func testT9SelectingOnPageTwo() throws {
        let session = try session(.t9, keys: "64426")
        XCTAssertTrue(session.nextPage())
        let commit = session.select(0)
        XCTAssertNil(commit)
        XCTAssertEqual(session.input, "64426")
        XCTAssertEqual(session.displayPreedit, "米 hao")
        XCTAssertTrue(session.isComposing)
    }

    func testNineKeySeparatorKeyOpensEmoticonsWhenIdleAndSeparatesWhenComposing() throws {
        let target = FixtureTextTarget()
        let view = FullKeyboardView(model: KeyboardViewModel(), target: target)
        view.backgroundColor = FullKeyboardPalette(isDark: false).backdrop
        view.languageOverride = .chinese
        view.letterLayoutOverride = .t9
        view.engine.chinese.userDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChinesePinyinTests-\(UUID().uuidString)")
        view.frame = CGRect(x: 0, y: 0, width: 440, height: 310)
        view.layoutIfNeeded()

        XCTAssertGreaterThanOrEqual(ChineseInputController.emoticons.count, 150)

        let sepKey = try XCTUnwrap(view.engine.layout.key(.chineseSeparator))
        let center = CGPoint(x: sepKey.frame.midX, y: sepKey.frame.midY)
        view.engine.touchBegan(id: 1, at: center)
        view.engine.touchEnded(id: 1, at: center)
        view.layoutIfNeeded()

        // First tap opens collapsed emoticon strip while keeping the key plane visible.
        XCTAssertTrue(view.isChineseEmoticonsActive)
        XCTAssertFalse(view.chineseBar.isHidden)
        XCTAssertNil(view.chineseCandidatesPanel)
        XCTAssertFalse(view.plane.isHidden)
        XCTAssertTrue(view.stripView.isHidden)

        // Expanding via chevron opens the grid panel aligned with the candidate row (no Hex overlap).
        let expandButton = try XCTUnwrap(
            view.chineseBar.viewWithAccessibilityIdentifier("chinese-expand-candidates") as? UIButton
        )
        expandButton.sendActions(for: .touchUpInside)
        view.layoutIfNeeded()

        let panel = try XCTUnwrap(view.chineseCandidatesPanel)
        XCTAssertTrue(view.plane.isHidden)
        let hexFrame = view.hexKey.frame
        let collapseButton = try XCTUnwrap(
            panel.viewWithAccessibilityIdentifier("chinese-collapse-candidates") as? UIButton
        )
        let collapseInView = panel.convert(collapseButton.frame, to: view)
        XCTAssertFalse(collapseInView.intersects(hexFrame), "collapse chevron must not overlap Hex key")
        let firstGridButton = try XCTUnwrap(
            panel.viewWithAccessibilityIdentifier("chinese-grid-candidate-0") as? UIButton
        )
        let firstGridInView = firstGridButton.convert(firstGridButton.bounds, to: view)
        XCTAssertEqual(
            firstGridInView.midY,
            collapseInView.midY,
            accuracy: 2,
            "first row must align with collapse chevron; panel=\(panel.frame), scroll=\(panel.scrollView.frame), inset=\(panel.scrollView.adjustedContentInset), btn0=\(firstGridButton.frame)"
        )
        for idx in 0..<20 {
            if let btn = panel.viewWithAccessibilityIdentifier("chinese-grid-candidate-\(idx)") as? UIButton,
               !btn.isHidden {
                let frameInView = btn.convert(btn.bounds, to: view)
                XCTAssertFalse(frameInView.intersects(hexFrame), "emoticon \(idx) overlaps Hex key: \(frameInView) vs \(hexFrame)")
            }
        }

        // Collapsing returns to the collapsed emoticon bar rather than exiting emoticons.
        collapseButton.sendActions(for: .touchUpInside)
        view.layoutIfNeeded()
        XCTAssertTrue(view.isChineseEmoticonsActive)
        XCTAssertNil(view.chineseCandidatesPanel)
        XCTAssertFalse(view.chineseBar.isHidden)
        XCTAssertFalse(view.plane.isHidden)

        // Picking an emoticon commits it and closes emoticon mode.
        let firstBarButton = try XCTUnwrap(
            view.chineseBar.viewWithAccessibilityIdentifier("chinese-candidate-0") as? UIButton
        )
        XCTAssertEqual(firstBarButton.title(for: .normal), ChineseInputController.emoticons[0])
        firstBarButton.sendActions(for: .touchUpInside)

        XCTAssertEqual(target.text, ChineseInputController.emoticons[0])
        XCTAssertFalse(view.isChineseEmoticonsActive)
        XCTAssertTrue(view.chineseBar.isHidden)
        XCTAssertNil(view.chineseCandidatesPanel)

        // While composing, the same key acts as the syllable separator instead of opening emoticons.
        view.engine.typeChinese("9")
        view.engine.typeChinese("4")
        view.engine.touchBegan(id: 2, at: center)
        view.engine.touchEnded(id: 2, at: center)
        XCTAssertFalse(view.isChineseEmoticonsActive)
        XCTAssertNil(view.chineseCandidatesPanel)
        XCTAssertTrue(view.engine.chinese.preedit.hasSuffix("'"))
    }
}
