import AppKit
import SwitcherCore
import UniformTypeIdentifiers

/// Settings: toolbar panes, label–control rows, changes apply at once.
@MainActor
final class SettingsWindowController: NSWindowController {
    init() {
        let tabs = NSTabViewController()
        tabs.tabStyle = .toolbar
        tabs.transitionOptions = []
        for (vc, symbol) in [(GeneralPane(title: "General"), "gearshape"), (AppearancePane(title: "Appearance"), "paintbrush"),
                             (ExcludedPane(title: "Excluded Apps"), "nosign")] as [(NSViewController, String)] {
            let item = NSTabViewItem(viewController: vc)
            item.label = vc.title ?? ""
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: vc.title)
            tabs.addTabViewItem(item)
        }
        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable]
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("Settings")
        super.init(window: window)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show() {
        NSApp.activate()
        if window?.isVisible != true { window?.center() }
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()  // Activation alone can be refused for a menu bar app.
    }
}

/// Builds the standard form: right-aligned labels, controls on the left edge of a second column.
@MainActor
private enum Form {
    static let width: CGFloat = 460

    static func grid(_ rows: [[NSView]]) -> NSGridView {
        let grid = NSGridView(views: rows)
        grid.rowSpacing = 10
        grid.columnSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 1).xPlacement = .leading
        // Let VoiceOver read each control with its label.
        for row in rows where row.count == 2 {
            if let label = row[0] as? NSTextField { row[1].setAccessibilityTitleUIElement(label) }
        }
        // Centered rows: baseline alignment stretches rows that hold wrapping notes.
        grid.rowAlignment = .none
        grid.yPlacement = .center
        return grid
    }

    static func label(_ text: String) -> NSTextField { NSTextField(labelWithString: text) }

    /// Secondary text under a control.
    static func note(_ text: String) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        field.textColor = .secondaryLabelColor
        field.preferredMaxLayoutWidth = 300
        field.widthAnchor.constraint(equalToConstant: 300).isActive = true
        field.setContentHuggingPriority(.required, for: .vertical)
        return field
    }

    static func page(_ content: NSView) -> NSView {
        let page = NSView()
        content.translatesAutoresizingMaskIntoConstraints = false
        page.addSubview(content)
        NSLayoutConstraint.activate([
            page.widthAnchor.constraint(equalToConstant: width),
            content.topAnchor.constraint(equalTo: page.topAnchor, constant: 20),
            content.bottomAnchor.constraint(equalTo: page.bottomAnchor, constant: -20),
            content.centerXAnchor.constraint(equalTo: page.centerXAnchor),
            content.leadingAnchor.constraint(greaterThanOrEqualTo: page.leadingAnchor, constant: 20),
        ])
        return page
    }
}

/// A settings pane that sizes the window to fit its content.
private class Pane: NSViewController {
    init(title: String) {
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewWillAppear() {
        super.viewWillAppear()
        preferredContentSize = view.fittingSize
    }
}

private final class GeneralPane: Pane {

    private let shortcut = NSPopUpButton()
    private let shortcutNote = Form.note("")
    private let delay = NSSlider(value: 50, minValue: 0, maxValue: 200, target: nil, action: nil)
    private let delayValue = NSTextField(labelWithString: "")
    private let login = NSButton(checkboxWithTitle: "Open Flick at login", target: nil, action: nil)

    override func loadView() {
        for key in TriggerKey.allCases { shortcut.addItem(withTitle: key.label) }
        shortcut.selectItem(at: TriggerKey.allCases.firstIndex(of: Settings.trigger) ?? 0)
        shortcut.target = self
        shortcut.action = #selector(shortcutChanged)

        delay.integerValue = Settings.revealDelay
        delay.numberOfTickMarks = 5
        delay.target = self
        delay.action = #selector(delayChanged)
        delay.widthAnchor.constraint(equalToConstant: 200).isActive = true
        delayValue.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)

        login.state = Settings.launchAtLogin ? .on : .off
        login.target = self
        login.action = #selector(loginChanged)

        let delayRow = NSStackView(views: [delay, delayValue])
        delayRow.spacing = 8
        delay.setAccessibilityTitle("Show switcher after")
        let grid = Form.grid([
            [Form.label("Shortcut:"), shortcut],
            [NSGridCell.emptyContentView, shortcutNote],
            [Form.label("Show switcher after:"), delayRow],
            [NSGridCell.emptyContentView, Form.note("Release sooner to switch to your previous window without showing the switcher.")],
            [NSGridCell.emptyContentView, login],
        ])
        grid.row(at: 2).topPadding = 8
        grid.row(at: 4).topPadding = 8
        update()
        view = Form.page(grid)
    }

    private func update() {
        let key = Settings.trigger
        shortcutNote.stringValue = "Hold Shift to go backward. Hold \(key.stayOpenName) as well to keep the switcher open after you let go of \(key.name)."
        delayValue.stringValue = "\(delay.integerValue) ms"
    }

    @objc private func shortcutChanged() {
        Settings.trigger = TriggerKey.allCases[shortcut.indexOfSelectedItem]
        update()
    }

    @objc private func delayChanged() {
        Settings.revealDelay = delay.integerValue
        update()
    }

    @objc private func loginChanged() {
        Settings.wantsLaunchAtLogin = login.state == .on
        Settings.launchAtLogin = login.state == .on
        login.state = Settings.launchAtLogin ? .on : .off  // Registering can fail.
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        login.state = Settings.launchAtLogin ? .on : .off  // May have changed in System Settings.
    }
}

private final class AppearancePane: Pane {

    private let size = NSSegmentedControl(labels: ["Small", "Medium", "Large"], trackingMode: .selectOne,
                                          target: nil, action: nil)
    private let theme = NSSegmentedControl(labels: Theme.allCases.map(\.label), trackingMode: .selectOne,
                                           target: nil, action: nil)

    override func loadView() {
        size.selectedSegment = SizePreset.allCases.firstIndex(of: Settings.size) ?? 1
        size.target = self
        size.action = #selector(sizeChanged)
        theme.selectedSegment = Theme.allCases.firstIndex(of: Settings.theme) ?? 0
        theme.target = self
        theme.action = #selector(themeChanged)
        let grid = Form.grid([
            [Form.label("Preview size:"), size],
            [NSGridCell.emptyContentView, Form.note("Smaller previews fit more windows before the switcher scrolls.")],
            [Form.label("Theme:"), theme],
        ])
        grid.row(at: 2).topPadding = 8
        view = Form.page(grid)
    }

    @objc private func sizeChanged() { Settings.size = SizePreset.allCases[size.selectedSegment] }
    @objc private func themeChanged() { Settings.theme = Theme.allCases[theme.selectedSegment] }
}

private final class ExcludedPane: Pane, NSTableViewDataSource, NSTableViewDelegate {

    private let table = NSTableView()
    private let buttons = NSSegmentedControl()
    private let empty = NSTextField(labelWithString: "No excluded apps")
    private var ids: [String] = Settings.excludedBundleIDs

    override func loadView() {
        let column = NSTableColumn(identifier: .init("app"))
        table.addTableColumn(column)
        table.headerView = nil
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 24
        table.style = .fullWidth
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder

        // The standard add/remove control attached under the list.
        buttons.segmentStyle = .smallSquare
        buttons.trackingMode = .momentary
        buttons.segmentCount = 2
        buttons.setImage(NSImage(systemSymbolName: "plus", accessibilityDescription: "Add"), forSegment: 0)
        buttons.setImage(NSImage(systemSymbolName: "minus", accessibilityDescription: "Remove"), forSegment: 1)
        buttons.setWidth(28, forSegment: 0)
        buttons.setWidth(28, forSegment: 1)
        buttons.target = self
        buttons.action = #selector(buttonClicked)

        empty.textColor = .tertiaryLabelColor
        let intro = NSTextField(labelWithString: "Windows from these apps don’t appear in the switcher.")
        for v in [intro, scroll, buttons, empty] { v.translatesAutoresizingMaskIntoConstraints = false }
        let page = NSView()
        [intro, scroll, buttons, empty].forEach(page.addSubview)
        NSLayoutConstraint.activate([
            page.widthAnchor.constraint(equalToConstant: Form.width),
            intro.topAnchor.constraint(equalTo: page.topAnchor, constant: 20),
            intro.leadingAnchor.constraint(equalTo: page.leadingAnchor, constant: 20),
            scroll.topAnchor.constraint(equalTo: intro.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: page.leadingAnchor, constant: 20),
            scroll.trailingAnchor.constraint(equalTo: page.trailingAnchor, constant: -20),
            scroll.heightAnchor.constraint(equalToConstant: 180),
            buttons.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: -1),
            buttons.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            buttons.bottomAnchor.constraint(equalTo: page.bottomAnchor, constant: -20),
            empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
        ])
        view = page
        reload()
    }

    private func reload() {
        table.reloadData()
        empty.isHidden = !ids.isEmpty
        buttons.setEnabled(table.selectedRow >= 0, forSegment: 1)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { ids.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = ids[row]
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
        let cell = NSTableCellView()
        let icon = NSImageView(image: url.map { NSWorkspace.shared.icon(forFile: $0.path) }
            ?? NSWorkspace.shared.icon(for: .application))
        let name = NSTextField(labelWithString: url.map { FileManager.default.displayName(atPath: $0.path) } ?? id)
        name.lineBreakMode = .byTruncatingTail
        for v in [icon, name] { v.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview(v) }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
            icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 18),
            icon.heightAnchor.constraint(equalToConstant: 18),
            name.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            name.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -4),
            name.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        buttons.setEnabled(table.selectedRow >= 0, forSegment: 1)
    }

    @objc private func buttonClicked() {
        buttons.selectedSegment == 0 ? add() : remove()
    }

    private func add() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        panel.prompt = "Exclude"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            if let id = Bundle(url: url)?.bundleIdentifier, !ids.contains(id) { ids.append(id) }
        }
        Settings.excludedBundleIDs = ids
        reload()
    }

    private func remove() {
        let row = table.selectedRow
        guard ids.indices.contains(row) else { return }
        ids.remove(at: row)
        Settings.excludedBundleIDs = ids
        reload()
    }
}
