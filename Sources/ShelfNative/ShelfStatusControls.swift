import AppKit

/// A small native menu header. No polling or independent preference state.
@MainActor
final class ShelfStatusControls: NSView {
    let toggle = NSSwitch()
    private static let enabledTitle = "Shelf is on"
    private static let pausedTitle = "Shelf is paused"
    private let title = NSTextField(labelWithString: ShelfStatusControls.enabledTitle)

    init(target: AnyObject, action: Selector) {
        super.init(frame: .zero)
        let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        let leading: CGFloat = 22
        let trailing: CGFloat = 14
        let spacing: CGFloat = 16
        title.font = font
        toggle.target = target
        toggle.action = action
        toggle.setAccessibilityLabel("Enable Shelf")
        toggle.setAccessibilityHelp("Pause shake and shortcut. Open Shelf stays available.")
        let enabledWidth = title.intrinsicContentSize.width
        title.stringValue = Self.pausedTitle
        let titleWidth = max(enabledWidth, title.intrinsicContentSize.width)
        title.stringValue = Self.enabledTitle
        let switchSize = toggle.intrinsicContentSize
        frame.size = NSSize(width: ceil(titleWidth) + leading + spacing + switchSize.width + trailing,
                            height: max(title.intrinsicContentSize.height, switchSize.height) + 12)
        autoresizingMask = [.width]
        for view in [title, toggle] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: leading),
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
            toggle.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -trailing),
            toggle.centerYAnchor.constraint(equalTo: centerYAnchor),
            title.trailingAnchor.constraint(lessThanOrEqualTo: toggle.leadingAnchor, constant: -spacing)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(paused: Bool) {
        toggle.state = paused ? .off : .on
        title.stringValue = paused ? Self.pausedTitle : Self.enabledTitle
    }
}
