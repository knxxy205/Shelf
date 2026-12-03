import AppKit

/// A small native menu header. No polling or independent preference state.
@MainActor
final class ShelfStatusControls: NSView {
    let toggle = NSSwitch()
    private let title = NSTextField(labelWithString: "Shelf is on")
    private let detail = NSTextField(labelWithString: "Uses your saved preferences")

    init(target: AnyObject, action: Selector) {
        super.init(frame: NSRect(x: 0, y: 0, width: 260, height: 66))
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        toggle.target = target
        toggle.action = action
        toggle.setAccessibilityLabel("Enable Shelf")
        toggle.setAccessibilityHelp("Pause shake and shortcut. Open Shelf stays available.")
        for view in [title, detail, toggle] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            title.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            detail.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            detail.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 4),
            toggle.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            toggle.centerYAnchor.constraint(equalTo: centerYAnchor),
            title.trailingAnchor.constraint(lessThanOrEqualTo: toggle.leadingAnchor, constant: -12),
            detail.trailingAnchor.constraint(lessThanOrEqualTo: toggle.leadingAnchor, constant: -8)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(paused: Bool) {
        toggle.state = paused ? .off : .on
        title.stringValue = paused ? "Shelf is paused" : "Shelf is on"
        detail.stringValue = paused ? "Open manually anytime" : "Uses your saved preferences"
    }
}
