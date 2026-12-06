import UIKit

/// The nine-key pinyin picker: the syllables the open digit run can be, longest first, in a
/// horizontally scrolling row that takes the candidate bar's place while it is open. Picking one
/// narrows the candidates through `PinyinSession.pickPinyin`; the chevron closes it again.
@MainActor
final class ChinesePinyinOptionsView: UIView {
    var palette = FullKeyboardPalette(isDark: false) { didSet { if palette != oldValue { applyPalette() } } }

    /// The strip's line, from this view's top (`ChineseCandidateBarView.textCenterY`), so the row
    /// reads where the candidates and the suggestion strip do.
    var textCenterY: CGFloat? { didSet { if textCenterY != oldValue { setNeedsLayout() } } }

    var onPick: ((String) -> Void)?
    var onClose: (() -> Void)?

    private let scrollView = CandidateScrollView()
    private let stack = UIStackView()
    private let titleLabel = UILabel()
    private let closeButton = UIButton(type: .custom)
    private var optionButtons: [UIButton] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .keyboardTouchFill
        clipsToBounds = true

        scrollView.showsHorizontalScrollIndicator = false
        scrollView.alwaysBounceHorizontal = true
        scrollView.contentInset = UIEdgeInsets(top: 0, left: 10, bottom: 0, right: 6)
        if #available(iOS 26.0, *) {
            scrollView.topEdgeEffect.isHidden = true
            scrollView.bottomEdgeEffect.isHidden = true
            scrollView.leftEdgeEffect.isHidden = true
            scrollView.rightEdgeEffect.isHidden = true
        }
        addSubview(scrollView)

        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 2
        scrollView.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            stack.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor),
        ])

        titleLabel.text = String(localized: "Pinyin")
        titleLabel.font = .systemFont(ofSize: 15, weight: .regular)
        stack.addArrangedSubview(titleLabel)

        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: "chevron.down")
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8)
        closeButton.configuration = configuration
        closeButton.accessibilityIdentifier = "chinese-pinyin-options-close"
        closeButton.accessibilityLabel = String(localized: "Close pinyin choices")
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        addSubview(closeButton)

        applyPalette()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let closeWidth: CGFloat = 36
        let midY = textCenterY ?? bounds.height * 0.5
        let half = max(0, min(midY, bounds.height - midY))
        let line = CGRect(x: 0, y: midY - half, width: bounds.width, height: 2 * half)
        scrollView.frame = CGRect(x: 0, y: line.minY, width: max(0, bounds.width - closeWidth), height: line.height)
        closeButton.frame = CGRect(x: bounds.width - closeWidth, y: line.minY, width: closeWidth, height: line.height)
        stack.layoutIfNeeded()
        scrollView.contentSize = stack.bounds.size
    }

    func reload(options: [String], preedit: String) {
        for button in optionButtons {
            stack.removeArrangedSubview(button)
            button.removeFromSuperview()
        }
        optionButtons.removeAll()
        titleLabel.text = preedit.isEmpty ? String(localized: "Pinyin") : preedit
        for (index, option) in options.enumerated() {
            let button = UIButton(type: .custom)
            var configuration = UIButton.Configuration.plain()
            configuration.title = option
            configuration.baseForegroundColor = palette.stripText
            configuration.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8)
            configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
                var attributes = attributes
                attributes.font = .systemFont(ofSize: 17, weight: index == 0 ? .semibold : .regular)
                return attributes
            }
            button.configuration = configuration
            button.accessibilityIdentifier = "chinese-pinyin-option-\(index)"
            button.addTarget(self, action: #selector(optionTapped(_:)), for: .touchUpInside)
            stack.addArrangedSubview(button)
            optionButtons.append(button)
        }
        applyPalette()
        setNeedsLayout()
        scrollView.setContentOffset(.zero, animated: false)
    }

    private func applyPalette() {
        titleLabel.textColor = palette.textMuted
        closeButton.configuration?.baseForegroundColor = palette.stripText
        for button in optionButtons {
            button.configuration?.baseForegroundColor = palette.stripText
        }
    }

    @objc private func optionTapped(_ sender: UIButton) {
        if let title = sender.configuration?.title { onPick?(title) }
    }

    @objc private func closeTapped() {
        onClose?()
    }
}
