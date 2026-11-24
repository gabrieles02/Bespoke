import AppKit
import UniformTypeIdentifiers

/// Checkbox plus a compact icon row. Hover an icon for its name; click to remove.
@MainActor
final class FnControlAppPicker: NSView {
    var onHeightChange: (() -> Void)?

    private let store: SettingsStore
    private let checkbox = NSButton(
        checkboxWithTitle: "Use Fn as Control", target: nil, action: nil)
    private let icons = NSStackView()
    private let addButton = NSButton(title: "Add App", target: nil, action: nil)
    private let appsRow = NSStackView()
    private let caption = NSTextField(labelWithString: "")
    private static let idleCaption = "⌘Fn sends F-keys"

    init(store: SettingsStore) {
        self.store = store
        super.init(frame: .zero)
        let box = NSStackView()
        box.orientation = .vertical
        box.alignment = .centerX
        box.spacing = 6
        box.translatesAutoresizingMaskIntoConstraints = false
        addSubview(box)
        NSLayoutConstraint.activate([
            box.leadingAnchor.constraint(equalTo: leadingAnchor),
            box.trailingAnchor.constraint(equalTo: trailingAnchor),
            box.topAnchor.constraint(equalTo: topAnchor),
            box.bottomAnchor.constraint(equalTo: bottomAnchor),
            widthAnchor.constraint(equalToConstant: 250),
        ])

        checkbox.target = self
        checkbox.action = #selector(toggled(_:))
        checkbox.font = .systemFont(ofSize: 13)
        checkbox.setAccessibilityLabel("Use Fn as Control")
        box.addArrangedSubview(checkbox)

        icons.orientation = .horizontal
        icons.alignment = .centerY
        icons.spacing = 4
        icons.setHuggingPriority(.required, for: .horizontal)

        addButton.target = self
        addButton.action = #selector(showAddMenu(_:))
        addButton.bezelStyle = .rounded
        addButton.font = .systemFont(ofSize: 13)
        addButton.setAccessibilityLabel("Add app where Fn is Control")

        appsRow.orientation = .horizontal
        appsRow.alignment = .centerY
        appsRow.spacing = 8
        appsRow.addArrangedSubview(icons)
        appsRow.addArrangedSubview(addButton)
        box.addArrangedSubview(appsRow)

        caption.font = .systemFont(ofSize: 11)
        caption.textColor = .secondaryLabelColor
        caption.alignment = .center
        caption.lineBreakMode = .byTruncatingTail
        caption.preferredMaxLayoutWidth = 250
        caption.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        box.addArrangedSubview(caption)
        rebuild()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func rebuild() {
        checkbox.state = store.fnControlEnabled ? .on : .off
        for view in icons.arrangedSubviews {
            icons.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        for app in store.fnControlApps {
            icons.addArrangedSubview(makeIcon(for: app))
        }
        icons.isHidden = store.fnControlApps.isEmpty
        caption.stringValue = Self.idleCaption
        let active: CGFloat = store.fnControlEnabled ? 1 : 0.45
        appsRow.alphaValue = active
        caption.alphaValue = active
        onHeightChange?()
    }

    private func makeIcon(for app: FnControlApp) -> NSView {
        let button = AppIconButton()
        button.bezelStyle = .inline
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleProportionallyDown
        let image = NSWorkspace.shared.icon(forFile: app.bundlePath)
        image.size = NSSize(width: 20, height: 20)
        button.image = image
        button.identifier = NSUserInterfaceItemIdentifier(app.id)
        button.toolTip = "Remove \(app.displayName)"
        button.setAccessibilityLabel("Remove \(app.displayName)")
        button.target = self
        button.action = #selector(removeApp(_:))
        button.onHover = { [weak self] hovering in
            self?.caption.stringValue = hovering ? app.displayName : Self.idleCaption
        }
        button.wantsLayer = true
        button.layer?.cornerRadius = 4
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 24),
            button.heightAnchor.constraint(equalToConstant: 24),
        ])
        return button
    }

    @objc private func toggled(_ sender: NSButton) {
        let enabled = sender.state == .on
        store.setFnControlEnabled(enabled)
        if enabled { Permissions.ensureAccessibility() }
        rebuild()
    }

    @objc private func removeApp(_ sender: NSButton) {
        store.removeFnControlApp(id: sender.identifier?.rawValue ?? "")
        rebuild()
    }

    @objc private func showAddMenu(_ sender: NSButton) {
        let menu = NSMenu()
        let selected = Set(store.fnControlApps.map(\.id))
        let running = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .filter { $0.bundleIdentifier != "com.bespoke.app" }
            .sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }
        var seen = Set<String>()
        for app in running {
            let id = app.bundleIdentifier ?? app.bundleURL?.path ?? ""
            guard !id.isEmpty, seen.insert(id).inserted, !selected.contains(id) else { continue }
            let item = NSMenuItem(
                title: app.localizedName ?? id, action: #selector(pickRunning(_:)),
                keyEquivalent: "")
            item.target = self
            item.representedObject = app
            if let icon = app.icon {
                icon.size = NSSize(width: 16, height: 16)
                item.image = icon
            }
            menu.addItem(item)
        }
        if menu.numberOfItems > 0 { menu.addItem(.separator()) }
        let choose = NSMenuItem(
            title: "Choose…", action: #selector(chooseAppFile(_:)), keyEquivalent: "")
        choose.target = self
        menu.addItem(choose)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height), in: sender)
    }

    @objc private func pickRunning(_ sender: NSMenuItem) {
        guard let app = sender.representedObject as? NSRunningApplication,
            let path = app.bundleURL?.path,
            let picked = FnControlApp.make(fromAppPath: path)
        else { return }
        store.addFnControlApp(picked)
        Permissions.ensureAccessibility()
        rebuild()
    }

    @objc private func chooseAppFile(_ sender: NSMenuItem) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.message = "Choose an app where Fn should act as Control."
        guard let window = window else {
            if panel.runModal() == .OK, let url = panel.url {
                add(url: url)
            }
            return
        }
        panel.beginSheetModal(for: window) { [weak self] response in
            if response == .OK, let url = panel.url {
                self?.add(url: url)
            }
        }
    }

    private func add(url: URL) {
        guard let picked = FnControlApp.make(fromAppPath: url.path) else { return }
        store.addFnControlApp(picked)
        Permissions.ensureAccessibility()
        rebuild()
    }
}

/// Image-only app button that reports hover so the caption can show the name.
private final class AppIconButton: NSButton {
    var onHover: ((Bool) -> Void)?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
        onHover?(true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        layer?.backgroundColor = nil
        onHover?(false)
    }
}
