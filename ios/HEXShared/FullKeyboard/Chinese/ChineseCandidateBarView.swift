import UIKit

@MainActor
final class ChineseCandidateBarView: UIView {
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

    static let expandButtonWidth: CGFloat = 38

    var onSelect: ((Int) -> Void)?
    var onSelectEmoji: ((String) -> Void)?
    var onPickPinyin: ((String) -> Void)?
    var onToggleExpand: (() -> Void)?

    private enum CandidateItem {
        case rime(Int)
        case emoji(String)
    }

    private let optionsScroll = UIScrollView()
    private let optionsStack = UIStackView()
    private let preeditLabel = UILabel()
    private let optionsDivider = UIView()
    private let rowDivider = UIView()
    private let scrollView = UIScrollView()
    private let stack = UIStackView()
    private let expandButton = UIButton(type: .custom)
    private let pinyinOptionsView = ChinesePinyinOptionsView()

    private var candidateButtons: [UIButton] = []
    private var candidateItems: [CandidateItem] = []
    private var optionButtons: [UIButton] = []
    private var pinyinOptions: [String] = []
    private var preedit = ""
    private var hasCandidates = false
    private var showingOptions = false

    private var lineY: CGFloat { textCenterY ?? bounds.midY }
    private var dividerY: CGFloat { max(24, lineY - 20) }
    private var expandWidth: CGFloat { Self.expandButtonWidth }

    var candidateRowTop: CGFloat { isTwoLine ? dividerY : bounds.height }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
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
        if #available(iOS 26.0, *) {
            scrollView.topEdgeEffect.isHidden = true
            scrollView.bottomEdgeEffect.isHidden = true
            scrollView.leftEdgeEffect.isHidden = true
            scrollView.rightEdgeEffect.isHidden = true
        }

        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 8
        scrollView.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            stack.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor),
        ])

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
            let leading = min(bounds.width * 0.55, preeditLabel.intrinsicContentSize.width + 34)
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
        for button in optionButtons { button.isHidden = compact }
        optionsDivider.isHidden = compact || pinyinOptions.isEmpty

        if compact {
            let above = max(0, line - bounds.height / 2)
            let below = max(0, bounds.height - line - bounds.height / 2)
            scrollView.contentInset = UIEdgeInsets(top: above, left: 4, bottom: below, right: 4)
        } else {
            scrollView.contentInset = UIEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)
        }

        if showsExpand {
            expandButton.frame = CGRect(x: bounds.width - expandWidth, y: line - 20, width: expandWidth, height: 40)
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
        setNeedsLayout()
        scrollView.setContentOffset(.zero, animated: false)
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
        if scrollView.superview == nil {
            insertSubview(scrollView, belowSubview: expandButton)
        }
        if optionsScroll.superview == nil {
            insertSubview(optionsScroll, belowSubview: expandButton)
        } else {
            bringSubviewToFront(optionsScroll)
        }
    }

    private func updateExpandButton() {
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: isExpanded ? "chevron.up" : "chevron.down")
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 6, bottom: 0, trailing: 6)
        config.baseForegroundColor = palette.textMuted
        expandButton.configuration = config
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
        for button in optionButtons {
            optionsStack.removeArrangedSubview(button)
            button.removeFromSuperview()
        }
        optionButtons.removeAll()
        for view in optionsStack.arrangedSubviews where view !== preeditLabel && view !== optionsDivider {
            optionsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        if preeditLabel.superview == nil {
            optionsStack.addArrangedSubview(preeditLabel)
        }
        guard !pinyinOptions.isEmpty else {
            optionsDivider.removeFromSuperview()
            return
        }
        if optionsDivider.superview == nil {
            optionsStack.addArrangedSubview(optionsDivider)
        }
        for (index, option) in pinyinOptions.prefix(4).enumerated() {
            let button = UIButton(type: .custom)
            var configuration = UIButton.Configuration.plain()
            configuration.title = option
            configuration.baseForegroundColor = index == 0 ? palette.stripText : palette.textMuted
            configuration.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4)
            configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
                var attributes = attributes
                attributes.font = .systemFont(ofSize: 15, weight: index == 0 ? .medium : .regular)
                return attributes
            }
            button.configuration = configuration
            button.accessibilityIdentifier = "chinese-pinyin-inline-\(index)"
            button.addTarget(self, action: #selector(inlineOptionTapped(_:)), for: .touchUpInside)
            optionsStack.addArrangedSubview(button)
            optionButtons.append(button)
        }
    }

    private func rebuildCandidates(_ candidates: [String], emojiSuggestions: [String]) {
        for button in candidateButtons {
            stack.removeArrangedSubview(button)
            button.removeFromSuperview()
        }
        candidateButtons.removeAll()
        candidateItems.removeAll()

        func appendButton(title: String, item: CandidateItem, accessibilityID: String) {
            let button = UIButton(type: .custom)
            var configuration = UIButton.Configuration.plain()
            configuration.title = title
            configuration.baseForegroundColor = palette.stripText
            configuration.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8)
            configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
                var attributes = attributes
                attributes.font = .systemFont(ofSize: 18.5, weight: .regular)
                return attributes
            }
            button.configuration = configuration
            button.accessibilityIdentifier = accessibilityID
            button.addTarget(self, action: #selector(candidateTapped(_:)), for: .touchUpInside)
            stack.addArrangedSubview(button)
            candidateButtons.append(button)
            candidateItems.append(item)
        }

        for (index, text) in candidates.enumerated() {
            appendButton(title: text, item: .rime(index), accessibilityID: "chinese-candidate-\(index)")
            if index == 0 {
                for (emojiIndex, emoji) in emojiSuggestions.enumerated() {
                    appendButton(title: emoji, item: .emoji(emoji), accessibilityID: "chinese-emoji-\(emojiIndex)")
                }
            }
        }
    }

    private func applyPalette() {
        preeditLabel.textColor = palette.stripText
        rowDivider.backgroundColor = palette.stripDivider.withAlphaComponent(0.55)
        optionsDivider.backgroundColor = palette.stripDivider
        expandButton.configuration?.baseForegroundColor = palette.textMuted
        for button in candidateButtons {
            button.configuration?.baseForegroundColor = palette.stripText
        }
        for (index, button) in optionButtons.enumerated() {
            button.configuration?.baseForegroundColor = index == 0 ? palette.stripText : palette.textMuted
        }
        pinyinOptionsView.palette = palette
    }

    @objc private func preeditTapped() {
        togglePinyinOptions()
    }

    @objc private func candidateTapped(_ sender: UIButton) {
        guard let index = candidateButtons.firstIndex(of: sender), candidateItems.indices.contains(index) else { return }
        switch candidateItems[index] {
        case .rime(let candidateIndex):
            onSelect?(candidateIndex)
        case .emoji(let emoji):
            onSelectEmoji?(emoji)
        }
    }

    @objc private func inlineOptionTapped(_ sender: UIButton) {
        guard let index = optionButtons.firstIndex(of: sender), pinyinOptions.indices.contains(index) else { return }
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

    private let scrollView = UIScrollView()
    private let collapseButton = UIButton(type: .custom)
    private var buttons: [UIButton] = []
    private var separators: [UIView] = []
    private var candidates: [String] = []
    private struct LayoutKey: Equatable {
        let width: CGFloat
        let showsCollapse: Bool
        let leading: CGFloat
        let trailing: CGFloat
    }
    private var lastLayoutKey: LayoutKey?

    private let rowHeight: CGFloat = 44
    private var collapseWidth: CGFloat { ChineseCandidateBarView.expandButtonWidth }
    private let sideInset: CGFloat = 12
    private let itemSpacing: CGFloat = 16

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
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

        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: "chevron.up")
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        collapseButton.configuration = config
        collapseButton.accessibilityIdentifier = "chinese-collapse-candidates"
        collapseButton.accessibilityLabel = String(localized: "Collapse candidates")
        collapseButton.addTarget(self, action: #selector(collapseTapped), for: .touchUpInside)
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
        }
    }

    func append(candidates more: [String]) {
        guard !more.isEmpty else { return }
        let start = candidates.count
        candidates.append(contentsOf: more)
        let font = UIFont.systemFont(ofSize: 19, weight: .regular)
        for (offset, text) in more.enumerated() {
            let button = makeCandidateButton(index: start + offset, text: text, font: font)
            scrollView.addSubview(button)
            buttons.append(button)
        }
        lastLayoutKey = nil
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        scrollView.frame = bounds
        collapseButton.frame = CGRect(
            x: max(0, bounds.width - topRowReservedTrailing - collapseWidth),
            y: 0,
            width: collapseWidth,
            height: rowHeight
        )
        guard bounds.width > 0 else { return }
        let key = LayoutKey(
            width: bounds.width,
            showsCollapse: showsCollapseButton,
            leading: topRowReservedLeading,
            trailing: topRowReservedTrailing
        )
        if lastLayoutKey != key || (!buttons.isEmpty && buttons[0].frame.isEmpty) {
            lastLayoutKey = key
            layoutGrid()
        }
    }

    private func rebuildButtons() {
        for button in buttons { button.removeFromSuperview() }
        buttons.removeAll()
        for separator in separators { separator.removeFromSuperview() }
        separators.removeAll()

        let font = UIFont.systemFont(ofSize: 19, weight: .regular)
        for (index, text) in candidates.enumerated() {
            let button = makeCandidateButton(index: index, text: text, font: font)
            scrollView.addSubview(button)
            buttons.append(button)
        }
    }

    private func makeCandidateButton(index: Int, text: String, font: UIFont) -> UIButton {
        let button = UIButton(type: .custom)
        button.setTitle(text, for: .normal)
        button.setTitleColor(palette.stripText, for: .normal)
        button.titleLabel?.font = font
        button.titleLabel?.lineBreakMode = .byTruncatingTail
        button.contentHorizontalAlignment = .center
        button.accessibilityIdentifier = "chinese-grid-candidate-\(index)"
        button.tag = index
        button.addTarget(self, action: #selector(candidateTapped(_:)), for: .touchUpInside)
        return button
    }

    private func layoutGrid() {
        for separator in separators { separator.removeFromSuperview() }
        separators.removeAll()
        guard !buttons.isEmpty else {
            scrollView.contentSize = .zero
            return
        }

        let hairline = 1 / max(1, traitCollection.displayScale)
        let font = UIFont.systemFont(ofSize: 19, weight: .regular)
        let widths = candidates.map { text -> CGFloat in
            let measured = ceil((text as NSString).size(withAttributes: [.font: font]).width)
            return max(34, measured + 12)
        }

        var rowIndex = 0
        var i = 0
        while i < buttons.count {
            let leadingReserve = rowIndex == 0 ? max(sideInset, topRowReservedLeading) : sideInset
            let trailingReserve = rowIndex == 0
                ? (showsCollapseButton ? topRowReservedTrailing + collapseWidth : max(sideInset, topRowReservedTrailing))
                : sideInset
            let available = max(44, bounds.width - leadingReserve - trailingReserve)
            var rowEnd = i
            var used: CGFloat = 0
            while rowEnd < buttons.count {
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

            let sep = UIView(frame: CGRect(x: sideInset, y: y + rowHeight - hairline, width: max(0, bounds.width - 2 * sideInset), height: hairline))
            sep.backgroundColor = palette.stripDivider.withAlphaComponent(0.35)
            sep.isUserInteractionEnabled = false
            scrollView.addSubview(sep)
            separators.append(sep)

            rowIndex += 1
            i = rowEnd
        }

        scrollView.contentSize = CGSize(width: bounds.width, height: CGFloat(rowIndex) * rowHeight + 8)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView.contentSize.height > scrollView.bounds.height else { return }
        if scrollView.contentOffset.y + scrollView.bounds.height >= scrollView.contentSize.height - 80 {
            onLoadMore?()
        }
    }

    private func applyPalette() {
        collapseButton.configuration?.baseForegroundColor = palette.textMuted
        for button in buttons {
            button.setTitleColor(palette.stripText, for: .normal)
        }
        for separator in separators {
            separator.backgroundColor = palette.stripDivider.withAlphaComponent(0.35)
        }
    }

    @objc private func candidateTapped(_ sender: UIButton) {
        onSelect?(sender.tag)
    }

    @objc private func collapseTapped() {
        onCollapse?()
    }
}
