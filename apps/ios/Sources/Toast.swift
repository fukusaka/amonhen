import UIKit

/// 終わった操作を一言だけ数秒出す、画面の下の小さな札（macOS のステータスバーの flash にあたる）。
/// 押せない（下の画面の操作を妨げない）。前の札があれば置き換える。
@MainActor
enum Toast {
    private static let tag = 0x7_0A57

    static func show(_ text: String, symbol: String = "checkmark.circle", in view: UIView) {
        view.viewWithTag(tag)?.removeFromSuperview()
        let icon = UIImageView(image: UIImage(systemName: symbol))
        icon.tintColor = .systemGreen
        let label = UILabel()
        label.text = text
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 2
        let stack = UIStackView(arrangedSubviews: [icon, label])
        stack.spacing = 8
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        let card = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
        card.tag = tag
        card.isUserInteractionEnabled = false
        card.layer.cornerRadius = 20
        card.layer.cornerCurve = .continuous
        card.clipsToBounds = true
        card.translatesAutoresizingMaskIntoConstraints = false
        card.contentView.addSubview(stack)
        card.accessibilityLabel = text
        view.addSubview(card)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: card.contentView.topAnchor, constant: 10),
            stack.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor, constant: -10),
            card.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            card.leadingAnchor.constraint(greaterThanOrEqualTo: view.layoutMarginsGuide.leadingAnchor),
            card.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -64),
        ])
        UIAccessibility.post(notification: .announcement, argument: text)
        card.alpha = 0
        UIView.animate(withDuration: 0.2) { card.alpha = 1 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak card] in
            UIView.animate(withDuration: 0.3, animations: { card?.alpha = 0 }) { _ in card?.removeFromSuperview() }
        }
    }
}
