import UIKit

/// A page's quiet footer (PLAN 4.5 pages): the chapter's title on the leading side and the
/// page's number in its chapter, "n / N", on the trailing side, small and in the text's
/// colour faded as far as WCAG AA allows (`ReaderPalette.footerText`). A number not known
/// yet, while the chapter is still being laid out, reads "…". Part of the page, like its
/// text: it keeps its size whatever Dynamic Type says, and VoiceOver hears the page number
/// when a page turns instead.
final class PageFooterView: UIView {
    private let title = UILabel()
    private let number = UILabel()

    static let fontSize: CGFloat = 12

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        title.font = .systemFont(ofSize: Self.fontSize)
        title.lineBreakMode = .byTruncatingTail
        number.font = .monospacedDigitSystemFont(ofSize: Self.fontSize, weight: .regular)
        number.textAlignment = .right
        number.setContentCompressionResistancePriority(.required, for: .horizontal)
        addSubview(title)
        addSubview(number)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("PageFooterView is not decoded from archives")
    }

    /// `page` and `count` are nil while not known.
    func show(title text: String, page: Int?, of count: Int?, color: UIColor) {
        title.text = text
        number.text = "\(Self.figure(page)) / \(Self.figure(count))"
        title.textColor = color
        number.textColor = color
        setNeedsLayout()
    }

    private static func figure(_ value: Int?) -> String {
        value.map { $0.formatted() } ?? "…"
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let numberWidth = ceil(number.sizeThatFits(bounds.size).width)
        let isRightToLeft = effectiveUserInterfaceLayoutDirection == .rightToLeft
        let gap: CGFloat = 12
        let titleWidth = max(bounds.width - numberWidth - gap, 0)
        number.frame = CGRect(x: isRightToLeft ? 0 : bounds.width - numberWidth, y: 0, width: numberWidth, height: bounds.height)
        title.frame = CGRect(x: isRightToLeft ? numberWidth + gap : 0, y: 0, width: titleWidth, height: bounds.height)
    }
}
