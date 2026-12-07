import UIKit

@MainActor
final class CandidateScrollView: UIScrollView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        canCancelContentTouches = true
        delaysContentTouches = false
        contentInsetAdjustmentBehavior = .never
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func touchesShouldCancel(in view: UIView) -> Bool {
        true
    }
}

@MainActor
private final class CandidateButton: UIButton {
    var horizontalPadding: CGFloat = 8

    override var intrinsicContentSize: CGSize {
        let base = super.intrinsicContentSize
        return CGSize(width: base.width + horizontalPadding * 2, height: max(32, base.height))
    }
}

@MainActor
private final class CandidateActionButton: UIButton {
    var hitOutsets = UIEdgeInsets(top: 6, left: 6, bottom: 6, right: 2)

    override var isHighlighted: Bool {
        didSet {
            alpha = isHighlighted ? 0.45 : 1
        }
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let expanded = bounds.inset(by: UIEdgeInsets(
            top: -hitOutsets.top,
            left: -hitOutsets.left,
            bottom: -hitOutsets.bottom,
            right: -hitOutsets.right
        ))
        return expanded.contains(point)
    }
}

@MainActor
final class ChineseCandidateBarView: UIView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    var palette = FullKeyboardPalette(isDark: false) {
        didSet {
            if palette != oldValue {
                applyPalette()
            }
        }
    }

    var textCenterY: CGFloat? {
        didSet {
            if textCenterY != oldValue {
                setNeedsLayout()
            }
        }
    }

    var isTwoLine = false {
        didSet {
            if isTwoLine != oldValue {
                setNeedsLayout()
            }
        }
    }

    var isExpanded = false {
        didSet {
            if isExpanded != oldValue {
                updateExpandButton()
                setNeedsLayout()
            }
        }
    }

    static let expandButtonWidth: CGFloat = 42

    var onSelect: ((Int) -> Void)?
    var onSelectEmoji: ((String) -> Void)?
    var onPickPinyin: ((String) -> Void)?
    var onToggleExpand: (() -> Void)?
    var onSetExpanded: ((Bool) -> Void)?
    var onLoadMore: (() -> Void)?

    private enum CandidateItem {
        case rime(Int)
        case emoji(String)
    }

    let optionsScroll = CandidateScrollView()
    private let optionsStack = UIStackView()
    private let preeditLabel = UILabel()
    private let optionsDivider = UIView()
    private let rowDivider = UIView()
    let scrollView = CandidateScrollView()
    private let candidatesContainer = UIView()
    private let expandButton = CandidateActionButton(type: .custom)
    private let pinyinOptionsView = ChinesePinyinOptionsView()
    private lazy var verticalPan = UIPanGestureRecognizer(target: self, action: #selector(handleVerticalPan(_:)))

    private var candidateButtons: [CandidateButton] = []
    private var activeCandidateCount = 0
    private var candidateItems: [CandidateItem] = []
    private var candidateTitles: [String] = []
    private var optionButtons: [CandidateButton] = []
    private var activeOptionCount = 0
    private var pinyinOptions: [String] = []
    private var preedit = ""
    private var hasCandidates = false
    private var showingOptions = false
    private var candidateLayoutDirty = true
    private var pendingScrollReset = false
    private var lastCandidateHeight: CGFloat = 0
    private var didTriggerVerticalPan = false
    private var verticalPanLockedOut = false

    private static let candidateFont = UIFont.systemFont(ofSize: 18.5, weight: .regular)
    private static let optionRegularFont = UIFont.systemFont(ofSize: 15, weight: .regular)
    private static let optionSelectedFont = UIFont.systemFont(ofSize: 15, weight: .medium)

    private var lineY: CGFloat { textCenterY ?? bounds.midY }
    private var dividerY: CGFloat { max(24, lineY - 20) }
    private var expandWidth: CGFloat { Self.expandButtonWidth }

    var candidateRowTop: CGFloat { isTwoLine ? dividerY : bounds.height }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .keyboardTouchFill
        clipsToBounds = true

        rowDivider.isUserInteractionEnabled = false
        addSubview(rowDivider)

        optionsScroll.showsHorizontalScrollIndicator = false
        optionsScroll.alwaysBounceHorizontal = false
        if #available(iOS 26.0, *) {
            optionsScroll.topEdgeEffect.isHidden = true
            optionsScroll.bottomEdgeEffect.isHidden = true
            optionsScroll.leftEdgeEffect.isHidden = true
            optionsScroll.rightEdgeEffect.isHidden = true
        }

        optionsStack.axis = .horizontal
        optionsStack.alignment = .center
        optionsStack.spacing = 10
        optionsScroll.contentInset = UIEdgeInsets(top: 0, left: 10, bottom: 0, right: 6)
        optionsScroll.addSubview(optionsStack)
        optionsStack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            optionsStack.leadingAnchor.constraint(equalTo: optionsScroll.contentLayoutGuide.leadingAnchor),
            optionsStack.trailingAnchor.constraint(equalTo: optionsScroll.contentLayoutGuide.trailingAnchor),
            optionsStack.topAnchor.constraint(equalTo: optionsScroll.contentLayoutGuide.topAnchor),
            optionsStack.bottomAnchor.constraint(equalTo: optionsScroll.contentLayoutGuide.bottomAnchor),
            optionsStack.heightAnchor.constraint(equalTo: optionsScroll.frameLayoutGuide.heightAnchor),
        ])

        preeditLabel.font = .systemFont(ofSize: 15, weight: .regular)
        preeditLabel.lineBreakMode = .byTruncatingTail
        preeditLabel.isUserInteractionEnabled = true
        preeditLabel.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(preeditTapped)))
        preeditLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        preeditLabel.accessibilityIdentifier = "chinese-preedit"

        optionsDivider.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            optionsDivider.widthAnchor.constraint(equalToConstant: 1),
            optionsDivider.heightAnchor.constraint(equalToConstant: 14),
        ])

        scrollView.showsHorizontalScrollIndicator = false
        scrollView.alwaysBounceHorizontal = true
        scrollView.delegate = self
        if #available(iOS 26.0, *) {
            scrollView.topEdgeEffect.isHidden = true
            scrollView.bottomEdgeEffect.isHidden = true
            scrollView.leftEdgeEffect.isHidden = true
            scrollView.rightEdgeEffect.isHidden = true
        }
        scrollView.addSubview(candidatesContainer)

        expandButton.accessibilityIdentifier = "chinese-expand-candidates"
        expandButton.addTarget(self, action: #selector(expandTapped), for: .touchUpInside)
        updateExpandButton()
        addSubview(expandButton)

        pinyinOptionsView.onPick = { [weak self] pinyin in
            self?.setOptionsOpen(false)
            self?.onPickPinyin?(pinyin)
        }
        pinyinOptionsView.onClose = { [weak self] in self?.setOptionsOpen(false) }
        pinyinOptionsView.isHidden = true

        verticalPan.cancelsTouchesInView = false
        verticalPan.delegate = self
        addGestureRecognizer(verticalPan)

        applyPalette()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let line = lineY
        let compact = !isTwoLine
        let showsExpand = hasCandidates && !showingOptions && (!isExpanded || compact)
        expandButton.isHidden = !showsExpand
        let trailing = showsExpand ? expandWidth : 0
        if compact {
            let leading = (preeditLabel.text ?? "").isEmpty
                ? 0
                : min(bounds.width * 0.55, preeditLabel.intrinsicContentSize.width + 34)
            optionsScroll.frame = CGRect(x: 0, y: 0, width: leading, height: bounds.height)
            scrollView.frame = CGRect(x: leading, y: 0, width: max(0, bounds.width - leading - trailing), height: bounds.height)
        } else {
            optionsScroll.frame = CGRect(x: 0, y: 0, width: bounds.width, height: dividerY)
            scrollView.frame = CGRect(x: 0, y: dividerY, width: max(0, bounds.width - trailing), height: max(0, bounds.height - dividerY))
        }
        rowDivider.isHidden = compact || showingOptions
        rowDivider.frame = CGRect(x: 0, y: dividerY, width: bounds.width, height: 1 / max(1, traitCollection.displayScale))
        optionsScroll.isHidden = showingOptions
        scrollView.isHidden = showingOptions || (!compact && isExpanded)
        for index in 0..<activeOptionCount {
            optionButtons[index].isHidden = compact
            optionButtons[index].accessibilityIdentifier = compact ? nil : "chinese-pinyin-inline-\(index)"
        }
        optionsDivider.isHidden = compact || pinyinOptions.isEmpty

        if compact {
            let above = max(0, line - bounds.height / 2)
            let below = max(0, bounds.height - line - bounds.height / 2)
            scrollView.contentInset = UIEdgeInsets(top: above, left: 4, bottom: below, right: 4)
        } else {
            scrollView.contentInset = UIEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)
        }

        if showsExpand {
            let buttonHeight: CGFloat = compact ? min(44, bounds.height) : max(40, bounds.height - dividerY)
            let buttonY: CGFloat = compact ? max(0, line - buttonHeight / 2) : dividerY
            expandButton.frame = CGRect(x: bounds.width - expandWidth, y: buttonY, width: expandWidth, height: buttonHeight)
        }

        let scrollHeight = scrollView.bounds.height
        if candidateLayoutDirty || abs(scrollHeight - lastCandidateHeight) > 0.5 {
            layoutCandidates(height: scrollHeight)
        }

        optionsStack.layoutIfNeeded()
        optionsScroll.contentSize = optionsStack.bounds.size
        pinyinOptionsView.frame = bounds
        pinyinOptionsView.textCenterY = line
    }

    func reload(
        preedit: String,
        candidates: [String],
        pinyinOptions: [String] = [],
        emojiSuggestions: [String] = []
    ) {
        self.preedit = preedit
        self.pinyinOptions = pinyinOptions
        self.hasCandidates = !candidates.isEmpty

        attachRows()
        preeditLabel.text = preedit
        rebuildOptions()
        rebuildCandidates(candidates, emojiSuggestions: emojiSuggestions)
        if showingOptions {
            pinyinOptionsView.reload(options: pinyinOptions, preedit: preedit)
        }
        candidateLayoutDirty = true
        pendingScrollReset = true
        setNeedsLayout()
    }

    func append(candidates more: [String], startingAt startIndex: Int) {
        guard !more.isEmpty else { return }
        for (offset, text) in more.enumerated() {
            appendCandidateItem(title: text, item: .rime(startIndex + offset), accessibilityID: "chinese-candidate-\(startIndex + offset)")
        }
        candidateLayoutDirty = true
        setNeedsLayout()
    }

    func togglePinyinOptions() {
        guard !pinyinOptions.isEmpty else { return }
        setOptionsOpen(!showingOptions)
    }

    var isShowingPinyinOptions: Bool { showingOptions }

    func closePinyinOptions() {
        guard showingOptions else { return }
        setOptionsOpen(false)
    }

    private func attachRows() {
        var inserted = false
        if scrollView.superview == nil {
            insertSubview(scrollView, belowSubview: expandButton)
            inserted = true
        }
        if optionsScroll.superview == nil {
            insertSubview(optionsScroll, belowSubview: expandButton)
            inserted = true
        }
        if inserted {
            bringSubviewToFront(expandButton)
        }
        if showingOptions, pinyinOptionsView.superview != nil {
            bringSubviewToFront(pinyinOptionsView)
        }
    }

    private func updateExpandButton() {
        let image = UIImage(
            systemName: isExpanded ? "chevron.up" : "chevron.down",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        )
        expandButton.setImage(image, for: .normal)
        expandButton.tintColor = palette.textMuted
        expandButton.accessibilityLabel = String(localized: isExpanded ? "Collapse candidates" : "Expand candidates")
    }

    private func setOptionsOpen(_ open: Bool) {
        showingOptions = open && !pinyinOptions.isEmpty
        pinyinOptionsView.isHidden = !showingOptions
        if showingOptions {
            if pinyinOptionsView.superview == nil { addSubview(pinyinOptionsView) }
            bringSubviewToFront(pinyinOptionsView)
            pinyinOptionsView.reload(options: pinyinOptions, preedit: preedit)
        }
        optionsScroll.isHidden = showingOptions
        rowDivider.isHidden = showingOptions
        scrollView.isHidden = showingOptions
        setNeedsLayout()
    }

    private func rebuildOptions() {
        if preeditLabel.superview == nil {
            optionsStack.addArrangedSubview(preeditLabel)
        }
        if pinyinOptions.isEmpty {
            optionsDivider.isHidden = true
            for index in 0..<optionButtons.count {
                optionButtons[index].isHidden = true
                optionButtons[index].accessibilityIdentifier = nil
            }
            activeOptionCount = 0
            return
        }
        if optionsDivider.superview == nil {
            optionsStack.addArrangedSubview(optionsDivider)
        }
        optionsDivider.isHidden = !isTwoLine
        let visibleCount = min(4, pinyinOptions.count)
        let highlightColor = palette.stripText.withAlphaComponent(0.42)
        for (index, option) in pinyinOptions.prefix(4).enumerated() {
            let button: CandidateButton
            if index < optionButtons.count {
                button = optionButtons[index]
            } else {
                button = CandidateButton(type: .custom)
                button.horizontalPadding = 4
                button.addTarget(self, action: #selector(inlineOptionTapped(_:)), for: .touchUpInside)
                optionsStack.addArrangedSubview(button)
                optionButtons.append(button)
            }
            button.tag = index
            button.isHidden = !isTwoLine
            button.setTitle(option, for: .normal)
            button.setTitleColor(index == 0 ? palette.stripText : palette.textMuted, for: .normal)
            button.setTitleColor(highlightColor, for: .highlighted)
            button.titleLabel?.font = index == 0 ? Self.optionSelectedFont : Self.optionRegularFont
            button.accessibilityIdentifier = isTwoLine ? "chinese-pinyin-inline-\(index)" : nil
        }
        for index in visibleCount..<optionButtons.count {
            optionButtons[index].isHidden = true
            optionButtons[index].accessibilityIdentifier = nil
        }
        activeOptionCount = visibleCount
    }

    private func rebuildCandidates(_ candidates: [String], emojiSuggestions: [String]) {
        activeCandidateCount = 0
        candidateItems.removeAll(keepingCapacity: true)
        candidateTitles.removeAll(keepingCapacity: true)

        for (index, text) in candidates.enumerated() {
            appendCandidateItem(title: text, item: .rime(index), accessibilityID: "chinese-candidate-\(index)")
            if index == 0 {
                for (emojiIndex, emoji) in emojiSuggestions.enumerated() {
                    appendCandidateItem(title: emoji, item: .emoji(emoji), accessibilityID: "chinese-emoji-\(emojiIndex)")
                }
            }
        }

        for index in activeCandidateCount..<candidateButtons.count {
            candidateButtons[index].isHidden = true
            candidateButtons[index].accessibilityIdentifier = nil
        }
    }

    private func appendCandidateItem(title: String, item: CandidateItem, accessibilityID: String) {
        let slot = activeCandidateCount
        let button: CandidateButton
        if slot < candidateButtons.count {
            button = candidateButtons[slot]
        } else {
            button = CandidateButton(type: .custom)
            button.horizontalPadding = 8
            button.titleLabel?.font = Self.candidateFont
            button.titleLabel?.lineBreakMode = .byTruncatingTail
            button.contentHorizontalAlignment = .center
            button.setTitleColor(palette.stripText, for: .normal)
            button.setTitleColor(palette.stripText.withAlphaComponent(0.42), for: .highlighted)
            button.addTarget(self, action: #selector(candidateTapped(_:)), for: .touchUpInside)
            candidatesContainer.addSubview(button)
            candidateButtons.append(button)
        }
        button.tag = slot
        button.isHidden = false
        button.setTitle(title, for: .normal)
        button.accessibilityIdentifier = accessibilityID
        candidateItems.append(item)
        candidateTitles.append(title)
        activeCandidateCount += 1
    }

    private func layoutCandidates(height: CGFloat) {
        candidateLayoutDirty = false
        lastCandidateHeight = height
        let itemHeight = max(32, height)
        var x: CGFloat = 0
        let spacing: CGFloat = 8
        for index in 0..<activeCandidateCount {
            let text = candidateTitles[index]
            let measured = ceil((text as NSString).size(withAttributes: [.font: Self.candidateFont]).width)
            let width = max(32, measured + 16)
            candidateButtons[index].frame = CGRect(x: x, y: 0, width: width, height: itemHeight)
            x += width + spacing
        }
        let totalWidth = max(0, x - (activeCandidateCount > 0 ? spacing : 0))
        candidatesContainer.frame = CGRect(x: 0, y: 0, width: totalWidth, height: itemHeight)
        scrollView.contentSize = CGSize(width: totalWidth, height: itemHeight)
        if pendingScrollReset {
            pendingScrollReset = false
            scrollView.setContentOffset(CGPoint(x: -scrollView.contentInset.left, y: -scrollView.contentInset.top), animated: false)
        }
    }

    private func applyPalette() {
        preeditLabel.textColor = palette.stripText
        rowDivider.backgroundColor = palette.stripDivider.withAlphaComponent(0.55)
        optionsDivider.backgroundColor = palette.stripDivider
        expandButton.tintColor = palette.textMuted
        let highlightColor = palette.stripText.withAlphaComponent(0.42)
        for button in candidateButtons {
            button.setTitleColor(palette.stripText, for: .normal)
            button.setTitleColor(highlightColor, for: .highlighted)
        }
        for (index, button) in optionButtons.enumerated() {
            button.setTitleColor(index == 0 ? palette.stripText : palette.textMuted, for: .normal)
            button.setTitleColor(highlightColor, for: .highlighted)
        }
        pinyinOptionsView.palette = palette
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === self.scrollView, scrollView.contentSize.width > scrollView.bounds.width else { return }
        if scrollView.contentOffset.x + scrollView.bounds.width >= scrollView.contentSize.width - 120 {
            onLoadMore?()
        }
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        gestureRecognizer === verticalPan
    }

    @objc private func handleVerticalPan(_ recognizer: UIPanGestureRecognizer) {
        guard !showingOptions else { return }
        switch recognizer.state {
        case .began:
            didTriggerVerticalPan = false
            verticalPanLockedOut = false
        case .changed:
            guard !didTriggerVerticalPan, !verticalPanLockedOut else { return }
            let translation = recognizer.translation(in: self)
            let absX = abs(translation.x)
            let absY = abs(translation.y)
            if absX >= 12, absX > absY * 1.2 {
                verticalPanLockedOut = true
                return
            }
            guard absY >= 22, absY > absX * 1.5 else { return }
            if !isExpanded, hasCandidates, translation.y > 0 {
                didTriggerVerticalPan = true
                cancelHorizontalScrolls()
                triggerExpandChange(true)
            } else if isExpanded, translation.y < 0 {
                didTriggerVerticalPan = true
                cancelHorizontalScrolls()
                triggerExpandChange(false)
            }
        default:
            didTriggerVerticalPan = false
            verticalPanLockedOut = false
        }
    }

    private func cancelHorizontalScrolls() {
        for scroll in [scrollView, optionsScroll] {
            if scroll.panGestureRecognizer.isEnabled {
                scroll.panGestureRecognizer.isEnabled = false
                scroll.panGestureRecognizer.isEnabled = true
            }
        }
    }

    private func triggerExpandChange(_ expanded: Bool) {
        if let onSetExpanded {
            onSetExpanded(expanded)
        } else if expanded != isExpanded {
            onToggleExpand?()
        }
    }

    @objc private func preeditTapped() {
        togglePinyinOptions()
    }

    @objc private func candidateTapped(_ sender: UIButton) {
        let index = sender.tag
        guard candidateItems.indices.contains(index) else { return }
        switch candidateItems[index] {
        case .rime(let candidateIndex):
            onSelect?(candidateIndex)
        case .emoji(let emoji):
            onSelectEmoji?(emoji)
        }
    }

    @objc private func inlineOptionTapped(_ sender: UIButton) {
        let index = sender.tag
        guard pinyinOptions.indices.contains(index) else { return }
        onPickPinyin?(pinyinOptions[index])
    }

    @objc private func expandTapped() {
        onToggleExpand?()
    }
}

@MainActor
final class ChineseCandidatePanelView: UIView, UIScrollViewDelegate {
    var palette = FullKeyboardPalette(isDark: false) {
        didSet {
            if palette != oldValue {
                applyPalette()
            }
        }
    }

    var showsCollapseButton = true {
        didSet {
            if showsCollapseButton != oldValue {
                collapseButton.isHidden = !showsCollapseButton
                collapseBackdrop.isHidden = !showsCollapseButton
                lastLayoutKey = nil
                setNeedsLayout()
            }
        }
    }

    var topRowReservedLeading: CGFloat = 0 {
        didSet {
            if abs(topRowReservedLeading - oldValue) > 0.5 {
                lastLayoutKey = nil
                setNeedsLayout()
            }
        }
    }

    var topRowReservedTrailing: CGFloat = 0 {
        didSet {
            if abs(topRowReservedTrailing - oldValue) > 0.5 {
                lastLayoutKey = nil
                setNeedsLayout()
            }
        }
    }

    var onSelect: ((Int) -> Void)?
    var onCollapse: (() -> Void)?
    var onLoadMore: (() -> Void)?

    let scrollView = CandidateScrollView()
    private let collapseBackdrop = UIView()
    private let collapseButton = CandidateActionButton(type: .custom)
    private var buttons: [UIButton] = []
    private var activeButtonCount = 0
    private var separators: [UIView] = []
    private var candidates: [String] = []
    private var didTriggerCollapsePan = false
    private struct LayoutKey: Equatable {
        let width: CGFloat
        let showsCollapse: Bool
        let leading: CGFloat
        let trailing: CGFloat
        let count: Int
    }
    private var lastLayoutKey: LayoutKey?

    private static let candidateFont = UIFont.systemFont(ofSize: 19, weight: .regular)

    private let rowHeight: CGFloat = 44
    private var collapseWidth: CGFloat { ChineseCandidateBarView.expandButtonWidth }
    private let sideInset: CGFloat = 12
    private let itemSpacing: CGFloat = 14

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .keyboardTouchFill
        clipsToBounds = true

        scrollView.showsVerticalScrollIndicator = true
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.alwaysBounceVertical = true
        scrollView.delegate = self
        if #available(iOS 26.0, *) {
            scrollView.topEdgeEffect.isHidden = true
            scrollView.bottomEdgeEffect.isHidden = true
            scrollView.leftEdgeEffect.isHidden = true
            scrollView.rightEdgeEffect.isHidden = true
        }
        addSubview(scrollView)

        collapseBackdrop.isUserInteractionEnabled = false
        collapseBackdrop.layer.cornerRadius = 10
        collapseBackdrop.layer.cornerCurve = .continuous
        collapseBackdrop.alpha = 0
        addSubview(collapseBackdrop)

        let chevron = UIImage(
            systemName: "chevron.up",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        )
        collapseButton.setImage(chevron, for: .normal)
        collapseButton.accessibilityIdentifier = "chinese-collapse-candidates"
        collapseButton.accessibilityLabel = String(localized: "Collapse candidates")
        collapseButton.addTarget(self, action: #selector(collapseTapped), for: .touchUpInside)
        let collapsePan = UIPanGestureRecognizer(target: self, action: #selector(handleCollapsePan(_:)))
        collapsePan.cancelsTouchesInView = false
        collapseButton.addGestureRecognizer(collapsePan)
        addSubview(collapseButton)

        applyPalette()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func reload(candidates: [String], resetScroll: Bool = true) {
        self.candidates = candidates
        rebuildButtons()
        lastLayoutKey = nil
        setNeedsLayout()
        if resetScroll {
            scrollView.setContentOffset(.zero, animated: false)
            collapseBackdrop.alpha = 0
        }
    }

    func append(candidates more: [String]) {
        guard !more.isEmpty else { return }
        let start = candidates.count
        candidates.append(contentsOf: more)
        for (offset, text) in more.enumerated() {
            configureButton(at: start + offset, text: text)
        }
        activeButtonCount = candidates.count
        lastLayoutKey = nil
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        scrollView.frame = bounds
        let collapseFrame = CGRect(
            x: max(0, bounds.width - topRowReservedTrailing - collapseWidth),
            y: 0,
            width: collapseWidth,
            height: rowHeight
        )
        collapseButton.frame = collapseFrame
        collapseBackdrop.frame = collapseFrame.insetBy(dx: 3, dy: 5)
        guard bounds.width > 0 else { return }
        let key = LayoutKey(
            width: bounds.width,
            showsCollapse: showsCollapseButton,
            leading: topRowReservedLeading,
            trailing: topRowReservedTrailing,
            count: activeButtonCount
        )
        if lastLayoutKey != key || (activeButtonCount > 0 && buttons[0].frame.isEmpty) {
            lastLayoutKey = key
            layoutGrid()
        }
    }

    private func rebuildButtons() {
        for (index, text) in candidates.enumerated() {
            configureButton(at: index, text: text)
        }
        for index in candidates.count..<buttons.count {
            buttons[index].isHidden = true
            buttons[index].accessibilityIdentifier = nil
        }
        activeButtonCount = candidates.count
    }

    private func configureButton(at index: Int, text: String) {
        let button: UIButton
        if index < buttons.count {
            button = buttons[index]
        } else {
            button = UIButton(type: .custom)
            button.titleLabel?.font = Self.candidateFont
            button.titleLabel?.lineBreakMode = .byTruncatingTail
            button.contentHorizontalAlignment = .center
            button.setTitleColor(palette.stripText, for: .normal)
            button.setTitleColor(palette.stripText.withAlphaComponent(0.42), for: .highlighted)
            button.addTarget(self, action: #selector(candidateTapped(_:)), for: .touchUpInside)
            scrollView.addSubview(button)
            buttons.append(button)
        }
        button.isHidden = false
        button.tag = index
        button.setTitle(text, for: .normal)
        button.accessibilityIdentifier = "chinese-grid-candidate-\(index)"
    }

    private func layoutGrid() {
        guard activeButtonCount > 0 else {
            for separator in separators { separator.isHidden = true }
            scrollView.contentSize = .zero
            return
        }

        let hairline = 1 / max(1, traitCollection.displayScale)
        let widths = candidates.map { text -> CGFloat in
            let measured = ceil((text as NSString).size(withAttributes: [.font: Self.candidateFont]).width)
            return max(34, measured + 12)
        }

        var rowIndex = 0
        var i = 0
        while i < activeButtonCount {
            let leadingReserve = rowIndex == 0 ? max(sideInset, topRowReservedLeading) : sideInset
            let trailingReserve = rowIndex == 0
                ? (showsCollapseButton ? topRowReservedTrailing + collapseWidth : max(sideInset, topRowReservedTrailing))
                : sideInset
            let available = max(44, bounds.width - leadingReserve - trailingReserve)
            var rowEnd = i
            var used: CGFloat = 0
            while rowEnd < activeButtonCount {
                let w = min(widths[rowEnd], available)
                let needed = rowEnd == i ? w : used + itemSpacing + w
                if rowEnd > i && needed > available { break }
                used = needed
                rowEnd += 1
            }

            let y = CGFloat(rowIndex) * rowHeight
            let count = rowEnd - i
            let extra = count > 1 ? min(28, (available - used) / CGFloat(count)) : 0
            var x = leadingReserve
            for idx in i..<rowEnd {
                let w = min(widths[idx], available)
                buttons[idx].frame = CGRect(x: x, y: y, width: w, height: rowHeight)
                x += w + itemSpacing + extra
            }

            let sep: UIView
            if rowIndex < separators.count {
                sep = separators[rowIndex]
                sep.isHidden = false
            } else {
                sep = UIView()
                sep.backgroundColor = palette.stripDivider.withAlphaComponent(0.35)
                sep.isUserInteractionEnabled = false
                scrollView.addSubview(sep)
                separators.append(sep)
            }
            sep.frame = CGRect(x: sideInset, y: y + rowHeight - hairline, width: max(0, bounds.width - 2 * sideInset), height: hairline)

            rowIndex += 1
            i = rowEnd
        }

        for index in rowIndex..<separators.count {
            separators[index].isHidden = true
        }

        scrollView.contentSize = CGSize(width: bounds.width, height: CGFloat(rowIndex) * rowHeight + 8)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        let scrolled = scrollView.contentOffset.y > 2
        let targetAlpha: CGFloat = (scrolled && showsCollapseButton) ? 0.92 : 0
        if abs(collapseBackdrop.alpha - targetAlpha) > 0.01 {
            collapseBackdrop.alpha = targetAlpha
        }
        guard scrollView.contentSize.height > scrollView.bounds.height else { return }
        if scrollView.contentOffset.y + scrollView.bounds.height >= scrollView.contentSize.height - 120 {
            onLoadMore?()
        }
    }

    private func applyPalette() {
        collapseButton.tintColor = palette.textMuted
        collapseBackdrop.backgroundColor = palette.backdrop
        let highlightColor = palette.stripText.withAlphaComponent(0.42)
        for button in buttons {
            button.setTitleColor(palette.stripText, for: .normal)
            button.setTitleColor(highlightColor, for: .highlighted)
        }
        for separator in separators {
            separator.backgroundColor = palette.stripDivider.withAlphaComponent(0.35)
        }
    }

    @objc private func handleCollapsePan(_ recognizer: UIPanGestureRecognizer) {
        switch recognizer.state {
        case .began:
            didTriggerCollapsePan = false
        case .changed:
            guard !didTriggerCollapsePan else { return }
            let translation = recognizer.translation(in: self)
            if translation.y <= -16, abs(translation.y) > abs(translation.x) * 1.1 {
                didTriggerCollapsePan = true
                onCollapse?()
            }
        default:
            didTriggerCollapsePan = false
        }
    }

    @objc private func candidateTapped(_ sender: UIButton) {
        onSelect?(sender.tag)
    }

    @objc private func collapseTapped() {
        onCollapse?()
    }
}
