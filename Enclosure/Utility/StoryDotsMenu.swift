import SwiftUI
import UIKit

/// The story viewer's ⋮ (three coloured dots) with a UIKit menu, so the viewer knows when the
/// menu opens and closes (SwiftUI's Menu doesn't say). The story holds still while it's open.
struct StoryDotsMenu: UIViewRepresentable {
    struct Item {
        let title: String
        var destructive = false
        let action: () -> Void
    }

    let items: [Item]
    let onOpen: () -> Void
    let onClose: () -> Void

    func makeUIView(context: Context) -> DotsButton {
        let b = DotsButton(type: .custom)
        b.showsMenuAsPrimaryAction = true
        b.accessibilityLabel = "More"
        b.accessibilityIdentifier = "storyMenu"
        b.setContentHuggingPriority(.required, for: .horizontal)
        update(b)
        return b
    }

    func updateUIView(_ b: DotsButton, context: Context) { update(b) }

    private func update(_ b: DotsButton) {
        b.onOpen = onOpen
        b.onClose = onClose
        b.actions = items.map(\.action)
        // the viewer redraws every frame: rebuild the UIMenu only when its rows change
        let signature = items.map { "\($0.title)|\($0.destructive)" }.joined(separator: "\n")
        guard signature != b.signature else { return }
        b.signature = signature
        b.menu = UIMenu(children: items.enumerated().map { i, item in
            UIAction(title: item.title, attributes: item.destructive ? .destructive : []) { [weak b] _ in
                if let b, i < b.actions.count { b.actions[i]() }
            }
        })
    }

    final class DotsButton: UIButton {
        var onOpen: (() -> Void)?
        var onClose: (() -> Void)?
        var actions: [() -> Void] = []
        var signature = ""

        override init(frame: CGRect) {
            super.init(frame: frame)
            let colors: [UIColor] = [
                UIColor(named: "menuPointColor") ?? .white,
                UIColor(Color(hex: Constant.themeColor)),
                UIColor(red: 0x9E/255, green: 0xA6/255, blue: 0xB9/255, alpha: 1),
            ]
            let stack = UIStackView(arrangedSubviews: colors.map { c in
                let d = UIView()
                d.backgroundColor = c
                d.layer.cornerRadius = 2
                d.translatesAutoresizingMaskIntoConstraints = false
                d.widthAnchor.constraint(equalToConstant: 4).isActive = true
                d.heightAnchor.constraint(equalToConstant: 4).isActive = true
                return d
            })
            stack.axis = .vertical
            stack.spacing = 3
            stack.isUserInteractionEnabled = false
            stack.translatesAutoresizingMaskIntoConstraints = false
            addSubview(stack)
            NSLayoutConstraint.activate([
                stack.centerXAnchor.constraint(equalTo: centerXAnchor),
                stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override var intrinsicContentSize: CGSize { CGSize(width: 24, height: 24) }

        override func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                             willDisplayMenuFor configuration: UIContextMenuConfiguration,
                                             animator: UIContextMenuInteractionAnimating?) {
            super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
            onOpen?()
        }

        override func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                             willEndFor configuration: UIContextMenuConfiguration,
                                             animator: UIContextMenuInteractionAnimating?) {
            super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
            onClose?()
        }
    }
}
