import AppKit
import WebUITunnelCore

extension NSViewController {
    /// Force the view to load. `loadViewIfNeeded()` is only available on
    /// macOS 14+ in this SDK, while the package targets macOS 12; touching
    /// `view` triggers `loadView()` on older systems just the same.
    func ensureViewLoaded() {
        if #available(macOS 14.0, *) {
            loadViewIfNeeded()
        } else {
            _ = view
        }
    }
}

/// Top-left-origin container used as `detailScroll.documentView` so the form
/// stays anchored at the top and sizes strictly to its intrinsic height.
private final class FlippedFormDocumentView: NSView {
    override var isFlipped: Bool { true }
}

/// The configuration tab: a list of tunnels on the left, a form on the right,
/// one "保存并应用" button at the bottom.
///
/// Every edit stays in the draft until that button is pressed. Saving validates
/// the whole draft, writes it once, and then asks the daemon to reload — the
/// two outcomes are reported separately, because a saved file and an applied
/// configuration are not the same thing.
///
/// The controller owns no window: it can be hosted by the configuration window
/// or placed as a tab inside a larger settings window.
final class ConfigTabViewController: NSViewController {
    private let model: ConfigEditorModel
    private let daemon: DaemonController
    private let onSaved: () -> Void

    private let tableView = NSTableView()
    private let emptyListLabel = NSTextField(labelWithString: "尚未配置隧道")
    private let statusLabel = NSTextField(labelWithString: "")
    private let conflictBannerContainer = NSView()
    private let conflictBanner = NSStackView()
    private let undoDeleteButton = NSButton()
    private let emptyFormLabel = NSTextField(labelWithString: "点击左下角「+」添加一条隧道")
    private var normalFormViews: [NSView] = []

    // form fields
    private let nameField = NSTextField()
    private let typePopup = NSPopUpButton()
    private let localPortField = NSTextField()
    private let sshTargetField = NSTextField()
    private let remotePortField = NSTextField()
    private let webKeyField = NSSecureTextField()
    private let urlTemplateField = NSTextField()
    /// Controls that only apply to Web UI tunnels and are hidden for Background.
    private var webUIOnlyViews: [NSView] = []
    private let showKeyButton = NSButton()
    private let keyVisibleField = NSTextField()
    private var keyIsVisible = false

    private let formStack = NSStackView()
    private var problemLabels: [NSTextField] = []
    private var displayedProblems = ConfigDraft.FieldProblems()
    private let brokenLineStack = NSStackView()
    private let brokenLineField = NSTextField()
    private let formTitleLabel = NSTextField(labelWithString: "")
    private let deleteButton = NSButton()
    private let moveUpButton = NSButton()
    private let moveDownButton = NSButton()

    private var selectedRowID: UUID?
    private var saveButton: NSButton!
    private var pendingNewRowID: UUID?
    /// Bumped on every reconciliation. A daemon acknowledgement started under
    /// an older generation is dropped: its "已应用" describes a file the window
    /// may no longer be showing, and would otherwise land on the status line
    /// after a reopen — the exact leftover this reconciliation clears.
    private var presentationGeneration = 0

    /// Called whenever the draft's unsaved state may have changed, with the
    /// current value of `hasUnsavedChanges`.
    var onUnsavedChangesChanged: ((Bool) -> Void)?

    init(paths: TunnelPaths, daemon: DaemonController, onSaved: @escaping () -> Void) {
        self.model = ConfigEditorModel(path: paths.configPath)
        self.daemon = daemon
        self.onSaved = onSaved
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - view

    override func loadView() {
        let root = NSView()
        view = root
        buildContent(in: root)
        reloadList()
    }

    // MARK: - presentation

    /// Reconcile the tab's draft with the file on disk before it is shown again.
    ///
    /// The window outlives its visibility: the controller (and its draft) stays
    /// alive after the red button closes it, while the daemon and any outside
    /// editor keep changing the file. Re-showing the window therefore has to
    /// reconcile the two, and the three possible outcomes are enumerated on
    /// `ConfigWindowController.PresentationAction` so the rule is testable
    /// without AppKit.
    func reconcileForPresentation() {
        ensureViewLoaded()

        // Any acknowledgement still in flight belongs to the presentation that
        // started it. Bumping the counter makes its completion a no-op, so a
        // late "已应用" cannot land on a window that has moved on to a newer
        // file (and cannot overwrite the conflict status set just below).
        presentationGeneration += 1

        // Decide before anything is visible. Everything here is state-only: no
        // write, no modal dialog and no first responder, because presenting a
        // window must never apply a draft or ask the user to resolve something
        // they did not just do.
        let action = ConfigWindowController.presentationAction(
            hasUnsavedChanges: model.hasUnsavedChanges(),
            isSnapshotStale: model.snapshot.isStale()
        )
        switch action {
        case .keepDraftConflict:
            // The draft is kept and the banner explains why saving will not
            // proceed; only the user's own "重新载入" throws it away.
            conflictBannerContainer.isHidden = false
        case .keepDraftClean:
            // List and draft stay exactly as they were — there is nothing on
            // disk to adopt, and nothing here may touch the draft. The banner
            // is hidden because the snapshot still matches the file.
            conflictBannerContainer.isHidden = true
        case .reloadFromDisk:
            // Reachable only with no draft of the user's to lose, so adopting
            // the file is safe: that is what makes a tunnel added outside the
            // app — the daemon starts it, the panel lists it — show up here.
            reloadFromDiskForPresentation()
            conflictBannerContainer.isHidden = true
        }
        // Every branch replaces the line instead of keeping it: the label
        // outlives the window, so a "已应用" left from an earlier presentation
        // would describe an outcome that no longer says anything about the file.
        statusLabel.stringValue = ConfigWindowController.presentationStatusText(for: action)
        statusLabel.textColor = action == .keepDraftConflict ? .systemOrange : .secondaryLabelColor
        onUnsavedChangesChanged?(hasUnsavedChanges)
    }

    /// Re-read the file for a draft-free window, keeping the selected tunnel
    /// across the reload when it still exists.
    private func reloadFromDiskForPresentation() {
        let previousName = selectedRowID.flatMap { id in
            model.rows.first { $0.id == id && !$0.isBroken }?.title
        }
        model.reload()
        // Clear before `reloadList` so the table's selection notification cannot
        // write the old form into the freshly loaded draft.
        selectedRowID = nil
        reloadList(selecting: ConfigWindowController.rowID(named: previousName, in: model.rows))
    }

    /// Entry from the panel's empty state: select the new row so the user lands
    /// directly in the form.
    func startNewTunnel() {
        ensureViewLoaded()
        addTunnel(nil)
    }

    var hasUnsavedChanges: Bool { model.hasUnsavedChanges() }

    // MARK: - layout

    private func buildContent(in root: NSView) {
        // MARK: top collapsible conflict banner

        conflictBanner.orientation = .horizontal
        conflictBanner.alignment = .centerY
        conflictBanner.spacing = 10
        conflictBanner.translatesAutoresizingMaskIntoConstraints = false
        let conflictLabel = NSTextField(labelWithString: "配置文件已在别处被修改。草稿保留在这里，不会覆盖那次修改。")
        conflictLabel.font = .systemFont(ofSize: 11)
        conflictLabel.textColor = .systemOrange
        conflictLabel.lineBreakMode = .byWordWrapping
        conflictLabel.maximumNumberOfLines = 2
        conflictLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let conflictSpacer = NSView()
        conflictSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let reloadButton = NSButton(title: "重新载入", target: self, action: #selector(reloadFromDisk(_:)))
        reloadButton.bezelStyle = .rounded
        reloadButton.controlSize = .small
        reloadButton.setContentHuggingPriority(.required, for: .horizontal)
        conflictBanner.setViews([conflictLabel, conflictSpacer, reloadButton], in: .leading)

        let conflictCard = NSBox()
        conflictCard.boxType = .custom
        conflictCard.titlePosition = .noTitle
        conflictCard.cornerRadius = 8
        conflictCard.borderWidth = 1
        conflictCard.borderColor = NSColor.systemOrange.withAlphaComponent(0.35)
        conflictCard.fillColor = NSColor.systemOrange.withAlphaComponent(0.10)
        conflictCard.translatesAutoresizingMaskIntoConstraints = false
        conflictCard.addSubview(conflictBanner)
        NSLayoutConstraint.activate([
            conflictBanner.leadingAnchor.constraint(equalTo: conflictCard.leadingAnchor, constant: 12),
            conflictBanner.trailingAnchor.constraint(equalTo: conflictCard.trailingAnchor, constant: -12),
            conflictBanner.topAnchor.constraint(equalTo: conflictCard.topAnchor, constant: 8),
            conflictBanner.bottomAnchor.constraint(equalTo: conflictCard.bottomAnchor, constant: -8),
        ])

        conflictBannerContainer.translatesAutoresizingMaskIntoConstraints = false
        conflictBannerContainer.addSubview(conflictCard)
        NSLayoutConstraint.activate([
            conflictCard.leadingAnchor.constraint(equalTo: conflictBannerContainer.leadingAnchor, constant: 16),
            conflictCard.trailingAnchor.constraint(equalTo: conflictBannerContainer.trailingAnchor, constant: -16),
            conflictCard.topAnchor.constraint(equalTo: conflictBannerContainer.topAnchor, constant: 12),
            conflictCard.bottomAnchor.constraint(equalTo: conflictBannerContainer.bottomAnchor),
        ])
        conflictBannerContainer.isHidden = true

        let bannerStack = NSStackView(views: [conflictBannerContainer])
        bannerStack.orientation = .vertical
        bannerStack.alignment = .leading
        bannerStack.spacing = 0
        bannerStack.detachesHiddenViews = true
        bannerStack.translatesAutoresizingMaskIntoConstraints = false

        // MARK: left tunnel sidebar card

        tableView.headerView = nil
        tableView.allowsEmptySelection = true
        tableView.allowsMultipleSelection = false
        tableView.style = .plain
        tableView.backgroundColor = .clear
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.rowSizeStyle = .custom
        tableView.rowHeight = 38
        tableView.intercellSpacing = NSSize(width: 0, height: 0)
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.delegate = self
        tableView.dataSource = self
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("tunnel"))
        column.title = "隧道"
        column.width = 234
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)

        let listScroll = NSScrollView()
        listScroll.documentView = tableView
        listScroll.hasVerticalScroller = true
        listScroll.autohidesScrollers = true
        listScroll.borderType = .noBorder
        listScroll.drawsBackground = false
        listScroll.translatesAutoresizingMaskIntoConstraints = false

        emptyListLabel.textColor = .secondaryLabelColor
        emptyListLabel.font = .systemFont(ofSize: 12)
        emptyListLabel.alignment = .center
        emptyListLabel.isHidden = true
        emptyListLabel.translatesAutoresizingMaskIntoConstraints = false
        listScroll.addSubview(emptyListLabel)
        NSLayoutConstraint.activate([
            emptyListLabel.centerXAnchor.constraint(equalTo: listScroll.centerXAnchor),
            emptyListLabel.centerYAnchor.constraint(equalTo: listScroll.centerYAnchor),
        ])

        func makeListIconButton(symbolName: String,
                                accessibilityLabel: String,
                                toolTip: String,
                                action: Selector) -> NSButton {
            let button = NSButton()
            configureListIconButton(button,
                                    symbolName: symbolName,
                                    accessibilityLabel: accessibilityLabel,
                                    toolTip: toolTip,
                                    action: action)
            return button
        }

        func configureListIconButton(_ button: NSButton,
                                     symbolName: String,
                                     accessibilityLabel: String,
                                     toolTip: String,
                                     action: Selector) {
            button.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: accessibilityLabel)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11, weight: .medium))
            button.imagePosition = .imageOnly
            button.imageScaling = .scaleProportionallyDown
            button.bezelStyle = .inline
            button.isBordered = false
            button.target = self
            button.action = action
            button.toolTip = toolTip
            button.setAccessibilityLabel(accessibilityLabel)
            button.translatesAutoresizingMaskIntoConstraints = false
            button.widthAnchor.constraint(equalToConstant: 26).isActive = true
            button.heightAnchor.constraint(equalToConstant: 24).isActive = true
        }

        let addButton = makeListIconButton(symbolName: "plus",
                                           accessibilityLabel: "新增",
                                           toolTip: "新增隧道",
                                           action: #selector(addTunnel(_:)))
        configureListIconButton(deleteButton,
                                symbolName: "minus",
                                accessibilityLabel: "删除",
                                toolTip: "删除选中隧道",
                                action: #selector(deleteTunnel(_:)))
        let groupDivider = NSBox()
        groupDivider.boxType = .separator
        groupDivider.translatesAutoresizingMaskIntoConstraints = false
        groupDivider.widthAnchor.constraint(equalToConstant: 1).isActive = true
        groupDivider.heightAnchor.constraint(equalToConstant: 14).isActive = true
        configureListIconButton(moveUpButton,
                                symbolName: "chevron.up",
                                accessibilityLabel: "上移",
                                toolTip: "上移选中隧道",
                                action: #selector(moveTunnelUp(_:)))
        configureListIconButton(moveDownButton,
                                symbolName: "chevron.down",
                                accessibilityLabel: "下移",
                                toolTip: "下移选中隧道",
                                action: #selector(moveTunnelDown(_:)))

        undoDeleteButton.title = "撤销删除"
        undoDeleteButton.target = self
        undoDeleteButton.action = #selector(undoDelete(_:))
        undoDeleteButton.bezelStyle = .inline
        undoDeleteButton.isBordered = false
        undoDeleteButton.font = .systemFont(ofSize: 11)
        undoDeleteButton.contentTintColor = .controlAccentColor
        undoDeleteButton.setContentHuggingPriority(.required, for: .horizontal)
        undoDeleteButton.isHidden = true

        let listActionSpacer = NSView()
        listActionSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let listButtons = NSStackView(views: [
            addButton, deleteButton, groupDivider, moveUpButton, moveDownButton,
            listActionSpacer, undoDeleteButton,
        ])
        listButtons.orientation = .horizontal
        listButtons.alignment = .centerY
        listButtons.spacing = 2
        listButtons.setCustomSpacing(4, after: deleteButton)
        listButtons.setCustomSpacing(4, after: groupDivider)
        listButtons.detachesHiddenViews = true
        listButtons.translatesAutoresizingMaskIntoConstraints = false

        let listBarDivider = NSBox()
        listBarDivider.boxType = .separator
        listBarDivider.translatesAutoresizingMaskIntoConstraints = false

        let listActionBar = NSView()
        listActionBar.translatesAutoresizingMaskIntoConstraints = false
        listActionBar.addSubview(listButtons)
        NSLayoutConstraint.activate([
            listActionBar.heightAnchor.constraint(equalToConstant: 28),
            listButtons.leadingAnchor.constraint(equalTo: listActionBar.leadingAnchor, constant: 6),
            listButtons.trailingAnchor.constraint(equalTo: listActionBar.trailingAnchor, constant: -8),
            listButtons.centerYAnchor.constraint(equalTo: listActionBar.centerYAnchor),
        ])

        let listCard = NSBox()
        listCard.boxType = .custom
        listCard.titlePosition = .noTitle
        listCard.cornerRadius = 8
        listCard.borderWidth = 1
        listCard.borderColor = .separatorColor
        listCard.fillColor = .controlBackgroundColor
        listCard.wantsLayer = true
        listCard.layer?.masksToBounds = true
        listCard.translatesAutoresizingMaskIntoConstraints = false
        listCard.addSubview(listScroll)
        listCard.addSubview(listBarDivider)
        listCard.addSubview(listActionBar)
        NSLayoutConstraint.activate([
            listCard.widthAnchor.constraint(equalToConstant: 236),
            listScroll.leadingAnchor.constraint(equalTo: listCard.leadingAnchor),
            listScroll.trailingAnchor.constraint(equalTo: listCard.trailingAnchor),
            listScroll.topAnchor.constraint(equalTo: listCard.topAnchor),
            listScroll.bottomAnchor.constraint(equalTo: listBarDivider.topAnchor),
            listScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 220),
            listBarDivider.leadingAnchor.constraint(equalTo: listCard.leadingAnchor),
            listBarDivider.trailingAnchor.constraint(equalTo: listCard.trailingAnchor),
            listBarDivider.heightAnchor.constraint(equalToConstant: 1),
            listBarDivider.bottomAnchor.constraint(equalTo: listActionBar.topAnchor),
            listActionBar.leadingAnchor.constraint(equalTo: listCard.leadingAnchor),
            listActionBar.trailingAnchor.constraint(equalTo: listCard.trailingAnchor),
            listActionBar.bottomAnchor.constraint(equalTo: listCard.bottomAnchor),
        ])

        // MARK: right form inside top-pinned scroll document

        formTitleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        formTitleLabel.textColor = .labelColor
        formTitleLabel.setContentHuggingPriority(.required, for: .vertical)

        let formSeparator = NSBox()
        formSeparator.boxType = .separator
        formSeparator.translatesAutoresizingMaskIntoConstraints = false

        let formHeaderBlock = NSStackView(views: [formTitleLabel, formSeparator])
        formHeaderBlock.orientation = .vertical
        formHeaderBlock.alignment = .leading
        formHeaderBlock.spacing = 8
        formHeaderBlock.setContentHuggingPriority(.required, for: .vertical)
        formSeparator.widthAnchor.constraint(equalTo: formHeaderBlock.widthAnchor).isActive = true

        emptyFormLabel.font = .systemFont(ofSize: 12)
        emptyFormLabel.textColor = .secondaryLabelColor
        emptyFormLabel.isHidden = true
        emptyFormLabel.setContentHuggingPriority(.required, for: .vertical)

        nameField.placeholderString = "例如 TC2C4G2026"
        localPortField.placeholderString = "3430"
        sshTargetField.placeholderString = "user@host"
        remotePortField.placeholderString = "443"
        webKeyField.placeholderString = "可留空"
        keyVisibleField.placeholderString = "可留空"
        urlTemplateField.placeholderString = "留空 = magpie 链接；例：http://127.0.0.1:{port}/"
        typePopup.addItems(withTitles: TunnelType.allCases.map(\.displayName))
        typePopup.font = .systemFont(ofSize: 12)
        typePopup.controlSize = .regular
        typePopup.setContentHuggingPriority(.required, for: .vertical)
        for field in [nameField, localPortField, sshTargetField, remotePortField,
                      webKeyField, keyVisibleField, urlTemplateField] {
            field.font = .systemFont(ofSize: 12)
            field.controlSize = .regular
            field.setContentHuggingPriority(.required, for: .vertical)
        }

        showKeyButton.title = "显示密钥"
        showKeyButton.bezelStyle = .inline
        showKeyButton.isBordered = false
        showKeyButton.font = .systemFont(ofSize: 11)
        showKeyButton.contentTintColor = .controlAccentColor
        showKeyButton.setContentHuggingPriority(.required, for: .horizontal)
        showKeyButton.target = self
        showKeyButton.action = #selector(toggleKeyVisibility(_:))
        keyVisibleField.isHidden = true

        var fieldStacks: [NSView] = []
        @discardableResult
        func addField(_ title: String, _ control: NSView, hint: String? = nil) -> NSStackView {
            let label = NSTextField(labelWithString: title)
            label.font = .systemFont(ofSize: 11)
            label.textColor = .secondaryLabelColor
            label.setContentHuggingPriority(.required, for: .vertical)
            let stack = NSStackView()
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 4
            stack.setContentHuggingPriority(.required, for: .vertical)
            stack.addArrangedSubview(label)
            stack.addArrangedSubview(control)
            control.translatesAutoresizingMaskIntoConstraints = false
            control.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            if let hint {
                let hintLabel = NSTextField(labelWithString: hint)
                hintLabel.font = .systemFont(ofSize: 10)
                hintLabel.textColor = .tertiaryLabelColor
                hintLabel.lineBreakMode = .byWordWrapping
                hintLabel.maximumNumberOfLines = 2
                hintLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                hintLabel.setContentHuggingPriority(.required, for: .vertical)
                stack.addArrangedSubview(hintLabel)
            }
            fieldStacks.append(stack)
            return stack
        }

        addField("名称", nameField)
        addField("类型", typePopup, hint: "Web UI 可在浏览器打开；Background 仅后台运行")

        let portsRow = NSStackView()
        portsRow.orientation = .horizontal
        portsRow.spacing = 12
        portsRow.distribution = .fillEqually
        portsRow.setContentHuggingPriority(.required, for: .vertical)
        let localStack = NSStackView()
        localStack.orientation = .vertical
        localStack.alignment = .leading
        localStack.spacing = 4
        localStack.setContentHuggingPriority(.required, for: .vertical)
        let localLabel = NSTextField(labelWithString: "本机端口")
        localLabel.font = .systemFont(ofSize: 11)
        localLabel.textColor = .secondaryLabelColor
        localPortField.translatesAutoresizingMaskIntoConstraints = false
        localStack.addArrangedSubview(localLabel)
        localStack.addArrangedSubview(localPortField)
        localPortField.widthAnchor.constraint(equalTo: localStack.widthAnchor).isActive = true

        let remoteStack = NSStackView()
        remoteStack.orientation = .vertical
        remoteStack.alignment = .leading
        remoteStack.spacing = 4
        remoteStack.setContentHuggingPriority(.required, for: .vertical)
        let remoteLabel = NSTextField(labelWithString: "远端端口")
        remoteLabel.font = .systemFont(ofSize: 11)
        remoteLabel.textColor = .secondaryLabelColor
        remotePortField.translatesAutoresizingMaskIntoConstraints = false
        remoteStack.addArrangedSubview(remoteLabel)
        remoteStack.addArrangedSubview(remotePortField)
        remotePortField.widthAnchor.constraint(equalTo: remoteStack.widthAnchor).isActive = true

        portsRow.addArrangedSubview(localStack)
        portsRow.addArrangedSubview(remoteStack)
        fieldStacks.append(portsRow)

        addField("SSH 目标", sshTargetField)

        let keyRow = NSStackView()
        keyRow.orientation = .vertical
        keyRow.alignment = .leading
        keyRow.spacing = 4
        keyRow.setContentHuggingPriority(.required, for: .vertical)
        let keyLabel = NSTextField(labelWithString: "Web 密钥")
        keyLabel.font = .systemFont(ofSize: 11)
        keyLabel.textColor = .secondaryLabelColor
        let keyHeaderSpacer = NSView()
        keyHeaderSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let keyHeader = NSStackView(views: [keyLabel, keyHeaderSpacer, showKeyButton])
        keyHeader.orientation = .horizontal
        keyHeader.alignment = .centerY
        keyHeader.spacing = 8
        keyHeader.translatesAutoresizingMaskIntoConstraints = false

        let keyInputHost = NSView()
        keyInputHost.translatesAutoresizingMaskIntoConstraints = false
        keyInputHost.setContentHuggingPriority(.required, for: .vertical)
        webKeyField.translatesAutoresizingMaskIntoConstraints = false
        keyVisibleField.translatesAutoresizingMaskIntoConstraints = false
        keyInputHost.addSubview(webKeyField)
        keyInputHost.addSubview(keyVisibleField)
        NSLayoutConstraint.activate([
            webKeyField.leadingAnchor.constraint(equalTo: keyInputHost.leadingAnchor),
            webKeyField.trailingAnchor.constraint(equalTo: keyInputHost.trailingAnchor),
            webKeyField.topAnchor.constraint(equalTo: keyInputHost.topAnchor),
            webKeyField.bottomAnchor.constraint(equalTo: keyInputHost.bottomAnchor),
            keyVisibleField.leadingAnchor.constraint(equalTo: keyInputHost.leadingAnchor),
            keyVisibleField.trailingAnchor.constraint(equalTo: keyInputHost.trailingAnchor),
            keyVisibleField.topAnchor.constraint(equalTo: keyInputHost.topAnchor),
            keyVisibleField.bottomAnchor.constraint(equalTo: keyInputHost.bottomAnchor),
        ])

        keyRow.addArrangedSubview(keyHeader)
        keyRow.addArrangedSubview(keyInputHost)
        keyHeader.widthAnchor.constraint(equalTo: keyRow.widthAnchor).isActive = true
        keyInputHost.widthAnchor.constraint(equalTo: keyRow.widthAnchor).isActive = true
        fieldStacks.append(keyRow)
        webUIOnlyViews.append(keyRow)

        let templateStack = addField("打开地址（可选）", urlTemplateField,
                 hint: "{port} 会换成这条隧道的本机端口；留空则用 http://127.0.0.1:{port}/?k=密钥")
        webUIOnlyViews.append(templateStack)

        let problemStack = NSStackView()
        problemStack.orientation = .vertical
        problemStack.alignment = .leading
        problemStack.spacing = 2
        problemStack.detachesHiddenViews = true
        problemStack.setContentHuggingPriority(.required, for: .vertical)
        for _ in 0..<5 {
            let label = NSTextField(labelWithString: "")
            label.font = .systemFont(ofSize: 11)
            label.textColor = .systemRed
            label.lineBreakMode = .byWordWrapping
            label.maximumNumberOfLines = 2
            label.isHidden = true
            problemStack.addArrangedSubview(label)
            problemLabels.append(label)
        }

        brokenLineStack.orientation = .vertical
        brokenLineStack.alignment = .leading
        brokenLineStack.spacing = 6
        brokenLineStack.setContentHuggingPriority(.required, for: .vertical)
        let brokenHint = NSTextField(labelWithString: "这一行无法解析。修改原文使其符合 name|本机端口|ssh|远端端口|密钥|打开地址 的格式：")
        brokenHint.font = .systemFont(ofSize: 11)
        brokenHint.textColor = .secondaryLabelColor
        brokenHint.lineBreakMode = .byWordWrapping
        brokenHint.maximumNumberOfLines = 3
        brokenLineStack.addArrangedSubview(brokenHint)
        brokenLineField.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        brokenLineStack.addArrangedSubview(brokenLineField)
        brokenLineField.translatesAutoresizingMaskIntoConstraints = false
        brokenLineField.widthAnchor.constraint(equalTo: brokenLineStack.widthAnchor).isActive = true
        let applyBrokenButton = NSButton(title: "应用这一行", target: self, action: #selector(applyBrokenLine(_:)))
        applyBrokenButton.bezelStyle = .rounded
        brokenLineStack.addArrangedSubview(applyBrokenButton)
        brokenLineStack.isHidden = true

        normalFormViews = fieldStacks + [problemStack]

        formStack.orientation = .vertical
        formStack.alignment = .leading
        formStack.spacing = 12
        formStack.detachesHiddenViews = true
        formStack.setViews([formHeaderBlock, emptyFormLabel, brokenLineStack] + normalFormViews, in: .leading)
        formStack.translatesAutoresizingMaskIntoConstraints = false
        for item in formStack.arrangedSubviews {
            item.translatesAutoresizingMaskIntoConstraints = false
            item.widthAnchor.constraint(equalTo: formStack.widthAnchor).isActive = true
        }

        let formDocumentView = FlippedFormDocumentView()
        formDocumentView.translatesAutoresizingMaskIntoConstraints = false
        formDocumentView.addSubview(formStack)

        let detailScroll = NSScrollView()
        detailScroll.borderType = .noBorder
        detailScroll.drawsBackground = false
        detailScroll.hasVerticalScroller = true
        detailScroll.autohidesScrollers = true
        detailScroll.documentView = formDocumentView
        detailScroll.translatesAutoresizingMaskIntoConstraints = false

        let bodyContainer = NSView()
        bodyContainer.translatesAutoresizingMaskIntoConstraints = false
        bodyContainer.addSubview(listCard)
        bodyContainer.addSubview(detailScroll)

        // MARK: bottom docked footer

        let footerSeparator = NSBox()
        footerSeparator.boxType = .separator
        footerSeparator.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        saveButton = NSButton(title: "保存并应用", target: self, action: #selector(saveAndApply(_:)))
        saveButton.bezelStyle = .rounded
        saveButton.keyEquivalent = "\r"
        saveButton.setContentHuggingPriority(.required, for: .horizontal)
        saveButton.translatesAutoresizingMaskIntoConstraints = false

        let footerBar = NSView()
        footerBar.translatesAutoresizingMaskIntoConstraints = false
        footerBar.addSubview(statusLabel)
        footerBar.addSubview(saveButton)

        root.addSubview(bannerStack)
        root.addSubview(bodyContainer)
        root.addSubview(footerSeparator)
        root.addSubview(footerBar)

        NSLayoutConstraint.activate([
            bannerStack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bannerStack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bannerStack.topAnchor.constraint(equalTo: root.topAnchor),
            conflictBannerContainer.widthAnchor.constraint(equalTo: bannerStack.widthAnchor),

            bodyContainer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            bodyContainer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            bodyContainer.topAnchor.constraint(equalTo: bannerStack.bottomAnchor, constant: 14),
            bodyContainer.bottomAnchor.constraint(equalTo: footerSeparator.topAnchor, constant: -12),

            listCard.leadingAnchor.constraint(equalTo: bodyContainer.leadingAnchor),
            listCard.topAnchor.constraint(equalTo: bodyContainer.topAnchor),
            listCard.bottomAnchor.constraint(equalTo: bodyContainer.bottomAnchor),

            detailScroll.leadingAnchor.constraint(equalTo: listCard.trailingAnchor, constant: 20),
            detailScroll.trailingAnchor.constraint(equalTo: bodyContainer.trailingAnchor),
            detailScroll.topAnchor.constraint(equalTo: bodyContainer.topAnchor),
            detailScroll.bottomAnchor.constraint(equalTo: bodyContainer.bottomAnchor),
            detailScroll.widthAnchor.constraint(greaterThanOrEqualToConstant: 360),

            formDocumentView.topAnchor.constraint(equalTo: detailScroll.contentView.topAnchor),
            formDocumentView.leadingAnchor.constraint(equalTo: detailScroll.contentView.leadingAnchor),
            formDocumentView.widthAnchor.constraint(equalTo: detailScroll.contentView.widthAnchor),
            formStack.leadingAnchor.constraint(equalTo: formDocumentView.leadingAnchor),
            formStack.trailingAnchor.constraint(equalTo: formDocumentView.trailingAnchor, constant: -4),
            formStack.topAnchor.constraint(equalTo: formDocumentView.topAnchor),
            formDocumentView.bottomAnchor.constraint(equalTo: formStack.bottomAnchor, constant: 8),

            footerSeparator.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            footerSeparator.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            footerSeparator.heightAnchor.constraint(equalToConstant: 1),
            footerSeparator.bottomAnchor.constraint(equalTo: footerBar.topAnchor),

            footerBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            footerBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            footerBar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: footerBar.leadingAnchor, constant: 16),
            statusLabel.centerYAnchor.constraint(equalTo: saveButton.centerYAnchor),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: saveButton.leadingAnchor, constant: -12),
            saveButton.trailingAnchor.constraint(equalTo: footerBar.trailingAnchor, constant: -16),
            saveButton.topAnchor.constraint(equalTo: footerBar.topAnchor, constant: 10),
            saveButton.bottomAnchor.constraint(equalTo: footerBar.bottomAnchor, constant: -10),
        ])

        for field in [nameField, localPortField, sshTargetField, remotePortField,
                      webKeyField, keyVisibleField, urlTemplateField] {
            field.target = self
            field.action = #selector(formEdited(_:))
            field.delegate = self
        }
        typePopup.target = self
        typePopup.action = #selector(formEdited(_:))
        brokenLineField.delegate = self
    }

    // MARK: - list

    private func reloadList(selecting desired: UUID? = nil) {
        let previous = desired ?? selectedRowID
        tableView.reloadData()
        let rows = model.rows
        if let previous, let index = rows.firstIndex(where: { $0.id == previous }) {
            tableView.selectRowIndexes([index], byExtendingSelection: false)
            selectedRowID = previous
            showFormForSelection()
        } else if let first = rows.first {
            tableView.selectRowIndexes([0], byExtendingSelection: false)
            selectedRowID = first.id
            showFormForSelection()
        } else {
            selectedRowID = nil
            clearForm()
        }
        emptyListLabel.isHidden = !rows.isEmpty
        undoDeleteButton.isHidden = !model.canUndoDelete()
        updateListActionButtons()
        updateSaveButton()
    }

    private func updateListActionButtons() {
        let id = selectedRowID
        deleteButton.isEnabled = id != nil
        moveUpButton.isEnabled = id.map { model.canMoveUp(id: $0) } ?? false
        moveDownButton.isEnabled = id.map { model.canMoveDown(id: $0) } ?? false
    }

    private func showFormForSelection() {
        guard let id = selectedRowID, let row = model.rows.first(where: { $0.id == id }) else {
            clearForm()
            return
        }
        formTitleLabel.stringValue = row.isBroken
            ? "第 \(row.lineNumber) 行需要修正"
            : "编辑「\(row.title)」"

        let isBroken = row.isBroken
        emptyFormLabel.isHidden = true
        brokenLineStack.isHidden = !isBroken
        for view in normalFormViews {
            view.isHidden = isBroken
        }
        if isBroken {
            brokenLineField.stringValue = model.brokenText(for: id) ?? ""
            clearProblemLabels()
            return
        }

        guard let form = model.form(for: id) else { clearProblemLabels(); return }
        nameField.stringValue = form.name
        localPortField.stringValue = form.localPort
        sshTargetField.stringValue = form.sshTarget
        remotePortField.stringValue = form.remotePort
        if keyIsVisible {
            keyVisibleField.stringValue = form.webKey
        } else {
            webKeyField.stringValue = form.webKey
        }
        urlTemplateField.stringValue = form.urlTemplate
        typePopup.selectItem(at: TunnelType.allCases.firstIndex(of: form.type) ?? 0)
        updateTypeDependentFields()
        updateKeyFieldMode()
        var initialProblems = ConfigDraft.FieldProblems()
        initialProblems.localPort = model.problems(for: id, form: form).localPort
        showProblems(initialProblems)
    }

    private func clearForm() {
        formTitleLabel.stringValue = "尚未选择隧道"
        brokenLineStack.isHidden = true
        emptyFormLabel.isHidden = false
        for view in normalFormViews {
            view.isHidden = true
        }
        for field in [nameField, localPortField, sshTargetField, remotePortField,
                      webKeyField, keyVisibleField, urlTemplateField] {
            field.stringValue = ""
        }
        typePopup.selectItem(at: 0)
        clearProblemLabels()
    }

    private func clearProblemLabels() {
        displayedProblems = ConfigDraft.FieldProblems()
        for label in problemLabels { label.isHidden = true }
    }

    private func showProblems(_ problems: ConfigDraft.FieldProblems) {
        displayedProblems = problems
        let messages = [problems.name, problems.localPort, problems.sshTarget,
                        problems.remotePort, problems.urlTemplate]
        for (index, label) in problemLabels.enumerated() {
            if index < messages.count, let message = messages[index] {
                label.stringValue = message
                label.isHidden = false
            } else {
                label.isHidden = true
            }
        }
    }

    private func selectedType() -> TunnelType {
        let index = typePopup.indexOfSelectedItem
        return index >= 0 && index < TunnelType.allCases.count ? TunnelType.allCases[index] : .webUI
    }

    /// URL/key fields are meaningless for a Background tunnel: hide them so the
    /// form only shows what applies to the selected type.
    private func updateTypeDependentFields() {
        let isBackground = selectedType() == .background
        for view in webUIOnlyViews {
            view.isHidden = isBackground
        }
    }

    private func updateKeyFieldMode() {
        // Keep the value in whichever field is currently visible; a key that is
        // being edited is never thrown away by toggling the visibility.
        webKeyField.isHidden = keyIsVisible
        keyVisibleField.isHidden = !keyIsVisible
        showKeyButton.title = keyIsVisible ? "隐藏密钥" : "显示密钥"
    }

    /// Write the visible fields back into the draft. Called on every keystroke,
    /// so switching rows or closing the window never loses typed text.
    private func commitFormToDraft() {
        guard let id = selectedRowID else { return }
        if model.rows.first(where: { $0.id == id })?.isBroken == true { return }
        // The form always reads from the field that is currently visible, so a
        // hidden secure field never overwrites what the user just typed.
        model.apply(currentForm(), to: id)
        updateSaveButton()
    }

    /// Write any pending form edits into the draft without saving to disk.
    func commitPendingEdits() {
        ensureViewLoaded()
        commitFormToDraft()
    }

    func currentForm() -> TunnelForm {
        ensureViewLoaded()
        return TunnelForm(name: nameField.stringValue,
                          localPort: localPortField.stringValue,
                          sshTarget: sshTargetField.stringValue,
                          remotePort: remotePortField.stringValue,
                          webKey: keyIsVisible ? keyVisibleField.stringValue : webKeyField.stringValue,
                          urlTemplate: urlTemplateField.stringValue,
                          type: selectedType())
    }

    private func updateSaveButton() {
        saveButton.isEnabled = !model.rows.isEmpty || model.hasUnsavedChanges()
        if model.hasUnsavedChanges() {
            statusLabel.stringValue = ConfigWindowController.unsavedStatusText
            statusLabel.textColor = .secondaryLabelColor
        }
        onUnsavedChangesChanged?(model.hasUnsavedChanges())
    }

    // MARK: - actions

    @objc private func addTunnel(_ sender: Any?) {
        commitFormToDraft()
        let id = model.addTunnel()
        pendingNewRowID = id
        reloadList(selecting: id)
        view.window?.makeFirstResponder(nameField)
        updateSaveButton()
    }

    @objc private func deleteTunnel(_ sender: Any?) {
        guard let id = selectedRowID else { return }
        commitFormToDraft()
        _ = model.delete(id: id)
        selectedRowID = nil
        reloadList()
        updateSaveButton()
    }

    @objc private func moveTunnelUp(_ sender: Any?) {
        moveSelectedTunnel(by: -1)
    }

    @objc private func moveTunnelDown(_ sender: Any?) {
        moveSelectedTunnel(by: 1)
    }

    private func moveSelectedTunnel(by offset: Int) {
        guard let id = selectedRowID else { return }
        commitFormToDraft()
        guard model.move(id: id, offset: offset) else { return }
        reloadList(selecting: id)
        updateSaveButton()
    }

    @objc private func undoDelete(_ sender: Any?) {
        model.undoDelete()
        reloadList(selecting: selectedRowID)
        updateSaveButton()
    }

    @objc private func formEdited(_ sender: Any?) {
        commitFormToDraft()
        updateTypeDependentFields()
        if let id = selectedRowID, model.rows.first(where: { $0.id == id })?.isBroken == false {
            showProblems(model.problems(for: id, form: currentForm()))
        }
    }

    @objc private func toggleKeyVisibility(_ sender: Any?) {
        let current = keyIsVisible ? keyVisibleField.stringValue : webKeyField.stringValue
        keyIsVisible.toggle()
        if keyIsVisible {
            keyVisibleField.stringValue = current
        } else {
            webKeyField.stringValue = current
        }
        updateKeyFieldMode()
    }

    @objc private func applyBrokenLine(_ sender: Any?) {
        guard let id = selectedRowID else { return }
        _ = model.repairBroken(id: id, text: brokenLineField.stringValue)
        if let row = model.rows.first(where: { $0.id == id }), row.isBroken {
            statusLabel.stringValue = "这一行仍无法解析：\(row.subtitle)"
            statusLabel.textColor = .systemRed
        }
        reloadList(selecting: id)
        updateSaveButton()
    }

    @objc private func reloadFromDisk(_ sender: Any?) {
        model.reload()
        conflictBannerContainer.isHidden = true
        selectedRowID = nil
        reloadList()
        statusLabel.stringValue = "已重新载入磁盘上的配置"
        statusLabel.textColor = .secondaryLabelColor
    }

    @objc private func saveAndApply(_ sender: Any?) {
        commitFormToDraft()
        guard let id = selectedRowID, model.rows.first(where: { $0.id == id })?.isBroken == false else {
            performSave()
            return
        }
        let problems = model.problems(for: id, form: currentForm())
        guard problems.isEmpty else {
            showProblems(problems)
            statusLabel.stringValue = "请先修正标出的字段"
            statusLabel.textColor = .systemRed
            return
        }
        performSave()
    }

    private func performSave() {
        // Deletions are one click away from being undone, but saving a draft
        // that removes tunnels deserves an explicit confirmation.
        if !model.pendingDeletionNames.isEmpty {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "保存后这些隧道会被删除"
            alert.informativeText = model.pendingDeletionNames.joined(separator: "、")
            alert.addButton(withTitle: "保存并应用")
            alert.addButton(withTitle: "取消")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }

        switch model.save() {
        case .blocked(let problems):
            let lines = problems.map { "第 \($0.line) 行：\($0.message)" }.joined(separator: "\n")
            statusLabel.stringValue = "配置未通过校验，未写入"
            statusLabel.textColor = .systemRed
            presentMessage("无法保存配置", lines)
            commitFormToDraft()
            reloadList(selecting: selectedRowID)
            return
        case .conflict:
            conflictBannerContainer.isHidden = false
            statusLabel.stringValue = "配置文件已被别处修改，未覆盖"
            statusLabel.textColor = .systemOrange
            return
        case .failed(let message):
            statusLabel.stringValue = "写入失败：\(message)"
            statusLabel.textColor = .systemRed
            return
        case .written:
            break
        }

        onSaved()
        let digest = model.savedDigest ?? ""
        statusLabel.stringValue = "配置已保存，正在请求守护进程应用…"
        statusLabel.textColor = .secondaryLabelColor
        conflictBannerContainer.isHidden = true

        // The acknowledgement is only meaningful for the window state it was
        // requested from: if the window is reconciled again while the daemon is
        // still answering, that answer belongs to an older presentation and
        // must not repaint the status line over a newer one.
        let generation = presentationGeneration

        daemon.applyConfiguration(digest: digest) { [weak self] outcome in
            guard let self, self.presentationGeneration == generation else { return }
            self.statusLabel.stringValue = outcome.statusText
            self.statusLabel.textColor = outcome.isApplied ? .secondaryLabelColor : .systemOrange
            self.updateSaveButton()
        }
        reloadList(selecting: selectedRowID)
        updateSaveButton()
    }

    private func presentMessage(_ headline: String, _ detail: String) {
        let alert = NSAlert()
        alert.messageText = headline
        alert.informativeText = detail
        alert.alertStyle = .warning
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    // MARK: - quit support

    func saveForQuit() -> String? {
        ensureViewLoaded()
        commitFormToDraft()
        let failure: String?
        switch model.save() {
        case .written(let text):
            let digest = ConfigDigest.digest(text)
            _ = daemon.applyConfiguration(digest: digest, timeout: 5)
            failure = nil
        case .blocked(let problems):
            failure = problems.map { "第 \($0.line) 行：\($0.message)" }.joined(separator: "\n")
        case .conflict:
            failure = "配置文件已在别处被修改。保存前请先在配置窗口重新载入。"
        case .failed(let message):
            failure = message
        }
        onUnsavedChangesChanged?(hasUnsavedChanges)
        return failure
    }

    func discardDraftForQuit() {
        ensureViewLoaded()
        model.reload()
        selectedRowID = nil
        reloadList()
        onUnsavedChangesChanged?(false)
    }

    // MARK: - window close

    func confirmCloseIfNeeded() -> Bool {
        ensureViewLoaded()
        guard model.hasUnsavedChanges() else {
            // Nothing to lose: let AppKit close it. (Calling performClose from
            // here would re-enter this delegate and loop.)
            return true
        }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "保存对隧道配置的改动？"
        alert.informativeText = "关闭窗口前可以保存、放弃，或者继续编辑。"
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "放弃更改")
        alert.addButton(withTitle: "取消")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            commitFormToDraft()
            switch model.save() {
            case .written:
                performApplyAndForget()
                onUnsavedChangesChanged?(hasUnsavedChanges)
                return true
            case .blocked(let problems):
                statusLabel.stringValue = "配置未通过校验，窗口没有关闭"
                statusLabel.textColor = .systemRed
                presentMessage("无法保存配置",
                               problems.map { "第 \($0.line) 行：\($0.message)" }.joined(separator: "\n"))
                return false
            case .conflict:
                conflictBannerContainer.isHidden = false
                statusLabel.stringValue = "配置文件已被别处修改，窗口没有关闭"
                statusLabel.textColor = .systemOrange
                return false
            case .failed(let message):
                statusLabel.stringValue = "写入失败：\(message)"
                statusLabel.textColor = .systemRed
                return false
            }
        case .alertSecondButtonReturn:
            model.reload()
            selectedRowID = nil
            reloadList()
            onUnsavedChangesChanged?(hasUnsavedChanges)
            return true
        default:
            return false
        }
    }

    private func performApplyAndForget() {
        guard let digest = model.savedDigest else { return }
        // This runs while the window is closing, so the acknowledgement lands
        // with the window gone. The generation it captured makes it a no-op
        // once the window is presented again — otherwise the reopened window
        // would show "已应用" for a save the user cannot see any more.
        let generation = presentationGeneration
        daemon.applyConfiguration(digest: digest) { [weak self] outcome in
            guard let self, self.presentationGeneration == generation else { return }
            self.statusLabel.stringValue = outcome.statusText
            self.statusLabel.textColor = outcome.isApplied ? .secondaryLabelColor : .systemOrange
        }
    }
}

/// The configuration window: a thin wrapper around `ConfigTabViewController`
/// that owns the `NSWindow` and preserves the window-controller API.
final class ConfigWindowController: NSWindowController, NSWindowDelegate {
    let tabController: ConfigTabViewController

    init(paths: TunnelPaths, daemon: DaemonController, onSaved: @escaping () -> Void) {
        let tabController = ConfigTabViewController(paths: paths, daemon: daemon, onSaved: onSaved)
        self.tabController = tabController

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 480),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "隧道配置 — \(PanelState.appDisplayName)"
        window.minSize = NSSize(width: 640, height: 420)
        super.init(window: window)
        window.delegate = self
        tabController.ensureViewLoaded()
        window.contentView = tabController.view
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - presentation rules

    /// What `present()` must do to the window's state, decided before anything
    /// on screen is touched.
    enum PresentationAction: Equatable {
        /// Unsaved edits, and the file changed underneath them: keep the draft
        /// and warn, never reload over it.
        case keepDraftConflict
        /// Unsaved edits, file unchanged: keep the draft, only drop the status
        /// line left over from the previous presentation.
        case keepDraftClean
        /// Nothing unsaved: adopt the file on disk.
        case reloadFromDisk
    }

    static func presentationAction(hasUnsavedChanges: Bool, isSnapshotStale: Bool) -> PresentationAction {
        guard hasUnsavedChanges else {
            // With no draft to lose, disk always wins: the window has to show
            // what the daemon is actually running, including tunnels added
            // outside while it was closed. There is no conflict to resolve when
            // the in-memory copy is not something the user typed.
            return .reloadFromDisk
        }
        // A draft is the user's work, so it survives even a changed file. The
        // conflict is only worth a banner when the file really is different
        // from the snapshot the draft was built on.
        return isSnapshotStale ? .keepDraftConflict : .keepDraftClean
    }

    /// The status line each presentation branch leaves behind.
    static func presentationStatusText(for action: PresentationAction) -> String {
        switch action {
        case .keepDraftConflict:
            return "配置文件已在别处被修改，草稿保留在这里"
        case .keepDraftClean:
            return unsavedStatusText
        case .reloadFromDisk:
            return ""
        }
    }

    /// The one wording for "the draft has edits that are not on disk", shared by
    /// `updateSaveButton` and the presentation reconciliation so the two cannot
    /// drift apart.
    static let unsavedStatusText = "有未保存的改动"

    /// Whether re-presenting has to reconcile at all.
    static func needsPresentationReconciliation(isVisible: Bool, isMiniaturized: Bool) -> Bool {
        !isVisible || isMiniaturized
    }

    /// The row to re-select after a reload, matched by tunnel name.
    static func rowID(named name: String?, in rows: [EditorRow]) -> UUID? {
        guard let name else { return nil }
        return rows.first { !$0.isBroken && $0.title == name }?.id
    }

    enum EditedField: Equatable {
        case name
        case localPort
        case sshTarget
        case remotePort
        case urlTemplate
    }

    /// Update the visible field-problem set while typing.
    static func liveProblems(afterEditing field: EditedField,
                             currentDisplayed: ConfigDraft.FieldProblems,
                             evaluated: ConfigDraft.FieldProblems) -> ConfigDraft.FieldProblems {
        var next = currentDisplayed
        switch field {
        case .localPort:
            next.localPort = evaluated.localPort
        case .name:
            if next.name != nil { next.name = evaluated.name }
        case .sshTarget:
            if next.sshTarget != nil { next.sshTarget = evaluated.sshTarget }
        case .remotePort:
            if next.remotePort != nil { next.remotePort = evaluated.remotePort }
        case .urlTemplate:
            if next.urlTemplate != nil { next.urlTemplate = evaluated.urlTemplate }
        }
        return next
    }

    // MARK: - presentation

    func present() {
        guard let window else { return }

        guard Self.needsPresentationReconciliation(isVisible: window.isVisible,
                                                   isMiniaturized: window.isMiniaturized) else {
            // Already on screen: this is a repeated click from the panel, so
            // only raise it. Reloading here would re-read the file under the
            // user's hands and could blank the form — a broken line's repair
            // text reaches the model only through "应用这一行".
            window.makeKeyAndOrderFront(nil)
            return
        }

        tabController.reconcileForPresentation()

        showWindow(nil)
        // Bringing a parked (Dock-minimized) window back is part of presenting
        // it; `makeKeyAndOrderFront` alone would leave it in the Dock.
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }

    func present(startWithNewTunnel: Bool) {
        present()
        if startWithNewTunnel {
            tabController.startNewTunnel()
        }
    }

    var hasUnsavedChanges: Bool { tabController.hasUnsavedChanges }

    func currentForm() -> TunnelForm { tabController.currentForm() }

    func saveForQuit() -> String? { tabController.saveForQuit() }

    func discardDraftForQuit() { tabController.discardDraftForQuit() }

    // MARK: - window delegate

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        tabController.confirmCloseIfNeeded()
    }

    func windowWillClose(_ notification: Notification) {
        // Closing the window must never lose the draft silently: the model is
        // owned by the controller and the window is re-presented with it.
        NotificationCenter.default.post(name: .configWindowClosed, object: self)
    }
}

// MARK: - table

/// A two-line list cell: the tunnel name on the first line, `127.0.0.1:port`
/// (or the broken-line reason) on the second.
///
/// Both labels are stored properties. The cell deliberately exposes no KVC
/// keys beyond `NSTableCellView`'s own: `NSTableCellView` has no `titleLabel`
/// property, so `setValue(_:forKey:)` on it raises `NSUnknownKeyException`,
/// and that exception is thrown from inside `NSTableView`'s layout pass —
/// every row then stays unrendered and the window shows as a blank white
/// rectangle. Reading the labels off the view tree (`.subviews.first?…`) is
/// equally fragile, so callers write to the fields directly.
final class TunnelCellView: NSTableCellView {
    let titleField: NSTextField
    let subtitleField: NSTextField

    init(identifier: NSUserInterfaceItemIdentifier) {
        let title = NSTextField(labelWithString: "")
        title.font = .systemFont(ofSize: 12, weight: .medium)
        title.lineBreakMode = .byTruncatingTail
        let subtitle = NSTextField(labelWithString: "")
        subtitle.font = .systemFont(ofSize: 10)
        subtitle.textColor = .secondaryLabelColor
        subtitle.lineBreakMode = .byTruncatingTail
        self.titleField = title
        self.subtitleField = subtitle
        super.init(frame: .zero)
        self.identifier = identifier

        let stack = NSStackView(views: [title, subtitle])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 1
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        // NSTableCellView's established convention: `textField` is the primary
        // label, which AppKit uses for editing and accessibility.
        textField = title
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

extension ConfigTabViewController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { model.rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let entry = model.rows[row]
        let identifier = NSUserInterfaceItemIdentifier("tunnelCell")
        let cell = (tableView.makeView(withIdentifier: identifier, owner: self) as? TunnelCellView)
            ?? TunnelCellView(identifier: identifier)
        cell.titleField.stringValue = entry.title
        cell.titleField.textColor = entry.isBroken ? .systemRed : .labelColor
        cell.subtitleField.stringValue = entry.subtitle
        cell.subtitleField.textColor = entry.isBroken ? .systemOrange : .secondaryLabelColor
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = tableView.selectedRow
        guard row >= 0, row < model.rows.count else { return }
        if selectedRowID != model.rows[row].id {
            commitFormToDraft()
        }
        selectedRowID = model.rows[row].id
        showFormForSelection()
        updateListActionButtons()
    }
}

extension ConfigTabViewController: NSTextFieldDelegate {
    func controlTextDidChange(_ obj: Notification) {
        commitFormToDraft()
        guard let id = selectedRowID,
              model.rows.first(where: { $0.id == id })?.isBroken == false,
              let field = obj.object as? NSTextField,
              let edited = editedField(for: field) else { return }
        let evaluated = model.problems(for: id, form: currentForm())
        let next = ConfigWindowController.liveProblems(afterEditing: edited,
                                                       currentDisplayed: displayedProblems,
                                                       evaluated: evaluated)
        showProblems(next)
    }

    private func editedField(for control: NSTextField) -> ConfigWindowController.EditedField? {
        if control === localPortField { return .localPort }
        if control === nameField { return .name }
        if control === sshTargetField { return .sshTarget }
        if control === remotePortField { return .remotePort }
        if control === urlTemplateField { return .urlTemplate }
        return nil
    }
}

extension Notification.Name {
    static let configWindowClosed = Notification.Name("webui.configWindowClosed")
}
