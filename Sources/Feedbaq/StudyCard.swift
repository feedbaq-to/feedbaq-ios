#if canImport(UIKit) && canImport(WebKit) && !os(watchOS) && !os(tvOS)
import UIKit

extension UIKitPlatform {
    /// The card goes at the bottom of the top screen's window, over the app. The app around it stays usable.
    func presentCard(_ card: StudyCardInfo, core: StudyCore) -> StudyCardView? {
        guard let window = UIKitPlatform.topViewController()?.view.window else { return nil }
        let view = StudyCardUIView(card: card, core: core)
        view.show(in: window)
        return view
    }
}

/// The small card that asks first, drawn as on the web (lib/embed/trigger-host.ts): the title, the
/// text, Start and Not now, and a close button.
@MainActor
final class StudyCardUIView: UIView, StudyCardView {
    private weak var core: StudyCore?

    init(card: StudyCardInfo, core: StudyCore) {
        self.core = core
        super.init(frame: .zero)
        backgroundColor = .white
        layer.cornerRadius = 16
        layer.shadowColor = UIColor(white: 0.08, alpha: 1).cgColor
        layer.shadowOpacity = 0.22
        layer.shadowRadius = 24
        layer.shadowOffset = CGSize(width: 0, height: 12)
        accessibilityViewIsModal = false
        overrideUserInterfaceStyle = .light

        let title = UILabel()
        title.text = card.title
        title.font = .systemFont(ofSize: 16, weight: .semibold)
        title.textColor = UIColor(red: 0.106, green: 0.106, blue: 0.106, alpha: 1)
        title.numberOfLines = 0
        title.accessibilityTraits = .header

        let text = UILabel()
        text.text = card.text
        text.font = .systemFont(ofSize: 14)
        text.textColor = UIColor(red: 0.29, green: 0.29, blue: 0.28, alpha: 1)
        text.numberOfLines = 0
        text.isHidden = card.text.isEmpty

        let start = Self.button("Start", primary: true, fill: Self.color(card.accent), ink: Self.color(card.accentInk))
        start.addAction(UIAction { [weak self] _ in MainActor.assumeIsolated { self?.core?.startCard() } }, for: .touchUpInside)
        let later = Self.button("Not now", primary: false)
        later.addAction(UIAction { [weak self] _ in MainActor.assumeIsolated { self?.core?.dismissCard() } }, for: .touchUpInside)
        let buttons = UIStackView(arrangedSubviews: [start, later, UIView()])
        buttons.spacing = 8

        let stack = UIStackView(arrangedSubviews: [title, text, buttons])
        stack.axis = .vertical
        stack.spacing = 4
        stack.setCustomSpacing(14, after: text.isHidden ? title : text)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        let close = UIButton(type: .system)
        close.setImage(UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)), for: .normal)
        close.tintColor = UIColor(red: 0.42, green: 0.42, blue: 0.41, alpha: 1)
        close.accessibilityLabel = "Close"
        close.addAction(UIAction { [weak self] _ in MainActor.assumeIsolated { self?.core?.dismissCard() } }, for: .touchUpInside)
        close.translatesAutoresizingMaskIntoConstraints = false
        addSubview(close)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 18),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
            title.trailingAnchor.constraint(lessThanOrEqualTo: stack.trailingAnchor, constant: -28),
            close.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            close.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            close.widthAnchor.constraint(equalToConstant: 36),
            close.heightAnchor.constraint(equalToConstant: 36),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// A #rrggbb colour. The core has checked the shape.
    private static func color(_ hex: String) -> UIColor {
        let value = UInt32(hex.dropFirst(), radix: 16) ?? 0x1b1b1b
        return UIColor(red: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255, blue: CGFloat(value & 255) / 255, alpha: 1)
    }

    private static func button(_ title: String, primary: Bool, fill: UIColor = UIColor(red: 0.106, green: 0.106, blue: 0.106, alpha: 1), ink: UIColor = .white) -> UIButton {
        var config = primary ? UIButton.Configuration.filled() : UIButton.Configuration.plain()
        config.title = title
        config.baseBackgroundColor = fill
        config.baseForegroundColor = primary ? ink : UIColor(red: 0.29, green: 0.29, blue: 0.28, alpha: 1)
        config.cornerStyle = .fixed
        config.background.cornerRadius = 12
        config.contentInsets = NSDirectionalEdgeInsets(top: 11, leading: primary ? 18 : 12, bottom: 11, trailing: primary ? 18 : 12)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 15, weight: .semibold)
            return out
        }
        return UIButton(configuration: config)
    }

    func show(in window: UIWindow) {
        translatesAutoresizingMaskIntoConstraints = false
        window.addSubview(self)
        let guide = window.safeAreaLayoutGuide
        let width = widthAnchor.constraint(equalToConstant: 420)
        width.priority = .defaultHigh
        NSLayoutConstraint.activate([
            centerXAnchor.constraint(equalTo: guide.centerXAnchor),
            leadingAnchor.constraint(greaterThanOrEqualTo: guide.leadingAnchor, constant: 12),
            trailingAnchor.constraint(lessThanOrEqualTo: guide.trailingAnchor, constant: -12),
            width,
            bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -12),
        ])
        alpha = 0
        transform = CGAffineTransform(translationX: 0, y: 12)
        UIView.animate(withDuration: 0.24, delay: 0, options: [.curveEaseOut]) {
            self.alpha = 1
            self.transform = .identity
        }
        UIAccessibility.post(notification: .screenChanged, argument: self)
    }

    func dismiss() {
        UIView.animate(withDuration: 0.18, animations: { self.alpha = 0 }) { _ in
            MainActor.assumeIsolated { self.removeFromSuperview() }
        }
    }
}
#endif
