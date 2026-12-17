import AppKit

/// The "General" tab of the settings window. Shows the launch-at-login switch
/// and, when the system needs the user to do something (approve the login item)
/// or when the feature is unavailable, an inline hint and an action button.
final class GeneralSettingsViewController: NSViewController {
    private let controller: LaunchAtLoginController

    private(set) var launchAtLoginSwitch: NSSwitch!
    private(set) var statusLabel: NSTextField!
    private(set) var openLoginItemsButton: NSButton!

    private let feedbackRow = NSStackView()

    init(controller: LaunchAtLoginController = LaunchAtLoginController()) {
        self.controller = controller
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 560, height: 200))

        let sectionHeader = NSTextField(labelWithString: "启动")
        sectionHeader.font = .systemFont(ofSize: 11, weight: .semibold)
        sectionHeader.textColor = .secondaryLabelColor

        let titleLabel = NSTextField(labelWithString: "开机自动启动")
        titleLabel.font = .systemFont(ofSize: 13, weight: .medium)
        titleLabel.textColor = .labelColor

        let subtitleLabel = NSTextField(labelWithString: "登录 macOS 时自动启动 WebUI-Tunnel 并恢复隧道")
        subtitleLabel.font = .systemFont(ofSize: 11)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byWordWrapping
        subtitleLabel.maximumNumberOfLines = 2
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let textStack = NSStackView(views: [titleLabel, subtitleLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2
        textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        launchAtLoginSwitch = NSSwitch()
        launchAtLoginSwitch.target = self
        launchAtLoginSwitch.action = #selector(toggleLaunchAtLogin(_:))
        launchAtLoginSwitch.setContentHuggingPriority(.required, for: .horizontal)
        launchAtLoginSwitch.setContentCompressionResistancePriority(.required, for: .horizontal)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let primaryRow = NSStackView(views: [textStack, spacer, launchAtLoginSwitch])
        primaryRow.orientation = .horizontal
        primaryRow.alignment = .centerY
        primaryRow.spacing = 12

        statusLabel = NSTextField(labelWithString: "")
        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byWordWrapping
        statusLabel.maximumNumberOfLines = 3
        statusLabel.isHidden = true
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        openLoginItemsButton = NSButton(title: "打开登录项设置",
                                        target: self,
                                        action: #selector(openLoginItems(_:)))
        openLoginItemsButton.bezelStyle = .rounded
        openLoginItemsButton.isHidden = true
        openLoginItemsButton.setContentHuggingPriority(.required, for: .horizontal)
        openLoginItemsButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        feedbackRow.orientation = .horizontal
        feedbackRow.alignment = .centerY
        feedbackRow.spacing = 8
        feedbackRow.detachesHiddenViews = true
        feedbackRow.addArrangedSubview(statusLabel)
        feedbackRow.addArrangedSubview(openLoginItemsButton)
        feedbackRow.isHidden = true

        let cardContent = NSStackView(views: [primaryRow, feedbackRow])
        cardContent.orientation = .vertical
        cardContent.alignment = .leading
        cardContent.spacing = 8
        cardContent.detachesHiddenViews = true
        cardContent.translatesAutoresizingMaskIntoConstraints = false

        let card = NSBox()
        card.boxType = .custom
        card.titlePosition = .noTitle
        card.cornerRadius = 10
        card.fillColor = .controlBackgroundColor
        card.borderColor = .separatorColor
        card.borderWidth = 0.5
        card.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(cardContent)

        let container = NSStackView(views: [sectionHeader, card])
        container.orientation = .vertical
        container.alignment = .leading
        container.spacing = 8
        container.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(container)

        let preferredWidth = container.widthAnchor.constraint(equalToConstant: 480)
        preferredWidth.priority = .defaultHigh

        NSLayoutConstraint.activate([
            container.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            container.leadingAnchor.constraint(greaterThanOrEqualTo: root.leadingAnchor, constant: 20),
            container.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -20),
            container.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),
            container.bottomAnchor.constraint(lessThanOrEqualTo: root.bottomAnchor, constant: -20),
            container.widthAnchor.constraint(lessThanOrEqualToConstant: 480),
            preferredWidth,
            card.widthAnchor.constraint(equalTo: container.widthAnchor),

            cardContent.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            cardContent.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
            cardContent.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            cardContent.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12),
            primaryRow.widthAnchor.constraint(equalTo: cardContent.widthAnchor),
            feedbackRow.widthAnchor.constraint(equalTo: cardContent.widthAnchor),
        ])

        view = root
        refresh()
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        refresh()
    }

    func refresh() {
        guard isViewLoaded else { return }
        apply(controller.status)
    }

    private func apply(_ current: LaunchAtLoginStatus) {
        launchAtLoginSwitch.state = current.isSwitchOn ? .on : .off
        launchAtLoginSwitch.isEnabled = current.isInteractive

        switch current {
        case .enabled, .disabled:
            statusLabel.stringValue = ""
            statusLabel.isHidden = true
            openLoginItemsButton.isHidden = true
        case .requiresApproval:
            statusLabel.stringValue = "需要在系统设置「通用 → 登录项」中允许 WebUI-Tunnel 在后台运行或开机启动。"
            statusLabel.textColor = .systemOrange
            statusLabel.isHidden = false
            openLoginItemsButton.isHidden = false
        case .unavailable(let reason):
            statusLabel.stringValue = reason
            statusLabel.textColor = .secondaryLabelColor
            statusLabel.isHidden = false
            openLoginItemsButton.isHidden = true
        }
        updateFeedbackRowVisibility()
    }

    private func updateFeedbackRowVisibility() {
        feedbackRow.isHidden = statusLabel.isHidden && openLoginItemsButton.isHidden
    }

    @objc private func toggleLaunchAtLogin(_ sender: Any?) {
        let desired = launchAtLoginSwitch.state == .on
        switch controller.setEnabled(desired) {
        case .success(let nextStatus):
            apply(nextStatus)
        case .failure(let error):
            let current = controller.status
            launchAtLoginSwitch.state = current.isSwitchOn ? .on : .off
            launchAtLoginSwitch.isEnabled = current.isInteractive
            statusLabel.stringValue = error.message
            statusLabel.textColor = .systemRed
            statusLabel.isHidden = false
            openLoginItemsButton.isHidden = current != .requiresApproval
            updateFeedbackRowVisibility()
        }
    }

    @objc private func openLoginItems(_ sender: Any?) {
        controller.openSystemSettings()
    }
}
