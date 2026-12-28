import AppKit

enum SettingsWindow { static let id = "settings" }

@MainActor
final class SettingsViewController: NSViewController, NSTextFieldDelegate {
    private let settings = AppSettings.shared
    private let providers = ProviderRegistry.all
    private static let customTag = -1

    private let launchSwitch = NSSwitch()
    private let refreshPopup = NSPopUpButton()
    private let customRow = NSStackView()
    private let customLabel = NSTextField(labelWithString: "")
    private let customStepper = NSStepper()
    private let pauseDispatchSwitch = NSSwitch()
    private let countdownSwitch = NSSwitch()
    private let sessionMonitoringSwitch = NSSwitch()
    private let sessionNotificationsSwitch = NSSwitch()
    private let sessionAuditLogSwitch = NSSwitch()
    private let t3MCPTokenField = NSSecureTextField()
    private let auditStatusLabel = NSTextField(labelWithString: "")
    private let preventSleepSwitch = NSSwitch()
    private let preventSleepOnBatterySwitch = NSSwitch()
    private let batteryPercentStepper = NSStepper()
    private let batteryPercentLabel = NSTextField(labelWithString: "")
    private let batteryRow = NSStackView()
    private var providerSwitches: [(providers: [any UsageProvider], toggle: NSSwitch)] = []
    private var customMode = false

    override func loadView() {
        customMode = !AppSettings.refreshPresets.contains(settings.refreshIntervalMinutes)

        let root = NSView()
        root.translatesAutoresizingMaskIntoConstraints = false

        // General section
        launchSwitch.state = settings.launchAtLogin ? .on : .off
        launchSwitch.target = self
        launchSwitch.action = #selector(handleLaunchAtLogin)

        refreshPopup.bezelStyle = .rounded
        refreshPopup.isBordered = false
        refreshPopup.target = self
        refreshPopup.action = #selector(handleRefreshPopup)
        for minutes in AppSettings.refreshPresets {
            refreshPopup.addItem(withTitle: intervalLabel(minutes))
            refreshPopup.lastItem?.tag = minutes
        }
        refreshPopup.menu?.addItem(.separator())
        refreshPopup.addItem(withTitle: "Custom…")
        refreshPopup.lastItem?.tag = Self.customTag
        refreshPopup.selectItem(withTag: customMode ? Self.customTag : settings.refreshIntervalMinutes)

        customStepper.minValue = Double(AppSettings.refreshRange.lowerBound)
        customStepper.maxValue = Double(AppSettings.refreshRange.upperBound)
        customStepper.increment = 1
        customStepper.integerValue = settings.refreshIntervalMinutes
        customStepper.target = self
        customStepper.action = #selector(handleCustomStepper)

        customLabel.font = .systemFont(ofSize: 13)
        customLabel.textColor = .labelColor
        customLabel.stringValue = "Every \(intervalLabel(settings.refreshIntervalMinutes))"

        let customSpacer = NSView()
        customSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        customRow.orientation = .horizontal
        customRow.alignment = .centerY
        customRow.addArrangedSubview(customLabel)
        customRow.addArrangedSubview(customSpacer)
        customRow.addArrangedSubview(customStepper)
        customRow.isHidden = !customMode

        let generalRows: [NSView] = [
            makeRow(title: "Launch at login", control: launchSwitch),
            makeRow(title: "Refresh every", control: refreshPopup),
            customRow,
        ]
        let generalSection = makeSection(title: "General", rows: generalRows)

        // Display section
        countdownSwitch.state = settings.showResetCountdown ? .on : .off
        countdownSwitch.target = self
        countdownSwitch.action = #selector(handleCountdownToggle)
        let displaySection = makeSection(title: "Display", rows: [
            makeRow(title: "Show reset countdown", control: countdownSwitch),
        ])

        // Sessions section
        pauseDispatchSwitch.state = settings.unattendedDispatchPaused ? .on : .off
        pauseDispatchSwitch.target = self
        pauseDispatchSwitch.action = #selector(handlePauseDispatch)
        pauseDispatchSwitch.toolTip = "Hold automatic messages. Active runs continue and Run Now remains available."

        sessionMonitoringSwitch.state = settings.sessionMonitoringEnabled ? .on : .off
        sessionMonitoringSwitch.target = self
        sessionMonitoringSwitch.action = #selector(handleSessionMonitoringToggle)

        sessionNotificationsSwitch.state = settings.sessionNotificationsEnabled ? .on : .off
        sessionNotificationsSwitch.target = self
        sessionNotificationsSwitch.action = #selector(handleSessionNotificationsToggle)

        sessionAuditLogSwitch.state = settings.sessionAuditLogEnabled ? .on : .off
        sessionAuditLogSwitch.target = self
        sessionAuditLogSwitch.action = #selector(handleSessionAuditLogToggle)

        t3MCPTokenField.placeholderString = "T3 Code MCP bearer token"
        t3MCPTokenField.stringValue = settings.t3MCPToken
        t3MCPTokenField.font = .systemFont(ofSize: 12)
        t3MCPTokenField.controlSize = .small
        t3MCPTokenField.delegate = self
        t3MCPTokenField.translatesAutoresizingMaskIntoConstraints = false
        t3MCPTokenField.widthAnchor.constraint(equalToConstant: 190).isActive = true

        auditStatusLabel.font = .systemFont(ofSize: 11)
        auditStatusLabel.textColor = .secondaryLabelColor
        auditStatusLabel.lineBreakMode = .byTruncatingMiddle
        auditStatusLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        auditStatusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        auditStatusLabel.stringValue = auditSummaryText()
        auditStatusLabel.toolTip = auditStatusLabel.stringValue

        let revealAuditButton = NSButton(title: "Reveal Log", target: self, action: #selector(handleRevealAuditLog))
        revealAuditButton.bezelStyle = .rounded
        revealAuditButton.controlSize = .small
        revealAuditButton.font = .systemFont(ofSize: 11)

        let auditSpacer = NSView()
        auditSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let auditStatusRow = NSStackView(views: [auditStatusLabel, auditSpacer, revealAuditButton])
        auditStatusRow.orientation = .horizontal
        auditStatusRow.alignment = .centerY
        auditStatusRow.translatesAutoresizingMaskIntoConstraints = false

        let sessionsSection = makeSection(title: "Sessions", rows: [
            makeRow(title: "Pause scheduled sends", control: pauseDispatchSwitch),
            makeRow(title: "Monitor T3 Code sessions", control: sessionMonitoringSwitch),
            makeRow(title: "Notify on completion / attention", control: sessionNotificationsSwitch),
            makeRow(title: "Record session audit log", control: sessionAuditLogSwitch),
            auditStatusRow,
        ])

        // Power section
        preventSleepSwitch.state = settings.preventIdleSleepWhileWorking ? .on : .off
        preventSleepSwitch.target = self
        preventSleepSwitch.action = #selector(handlePreventSleepToggle)

        preventSleepOnBatterySwitch.state = settings.preventSleepOnBattery ? .on : .off
        preventSleepOnBatterySwitch.target = self
        preventSleepOnBatterySwitch.action = #selector(handlePreventSleepOnBatteryToggle)

        batteryPercentStepper.minValue = 5
        batteryPercentStepper.maxValue = 95
        batteryPercentStepper.increment = 5
        batteryPercentStepper.integerValue = settings.preventSleepMinBatteryPercent
        batteryPercentStepper.target = self
        batteryPercentStepper.action = #selector(handleBatteryPercentStepper)

        batteryPercentLabel.font = .systemFont(ofSize: 13)
        batteryPercentLabel.textColor = .labelColor
        batteryPercentLabel.stringValue = "Min battery \(settings.preventSleepMinBatteryPercent)%"

        let batterySpacer = NSView()
        batterySpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        batteryRow.orientation = .horizontal
        batteryRow.alignment = .centerY
        batteryRow.addArrangedSubview(batteryPercentLabel)
        batteryRow.addArrangedSubview(batterySpacer)
        batteryRow.addArrangedSubview(batteryPercentStepper)
        batteryRow.isHidden = !settings.preventSleepOnBattery

        let powerSection = makeSection(title: "Power", rows: [
            makeRow(title: "Prevent idle sleep while working", control: preventSleepSwitch),
            makeRow(title: "Allow on battery", control: preventSleepOnBatterySwitch),
            batteryRow,
        ])

        // Providers section (one toggle per logical provider, grouping multi-account entries)
        var providerGroups: [(key: String, providers: [any UsageProvider])] = []
        for provider in providers {
            let key = provider.logoResource
            if let existing = providerGroups.firstIndex(where: { $0.key == key }) {
                providerGroups[existing].providers.append(provider)
            } else {
                providerGroups.append((key: key, providers: [provider]))
            }
        }
        var providerRows: [NSView] = []
        for (index, group) in providerGroups.enumerated() {
            guard let primary = group.providers.first else { continue }
            let toggle = NSSwitch()
            toggle.state = group.providers.contains { settings.isVisible($0) } ? .on : .off
            toggle.tag = index
            toggle.target = self
            toggle.action = #selector(handleProviderToggle(_:))
            providerSwitches.append((group.providers, toggle))
            providerRows.append(makeRow(title: primary.displayName, control: toggle))
        }
        let providersSection = makeSection(title: "Providers", rows: providerRows)

        let stack = NSStackView(views: [generalSection, displaySection, sessionsSection, powerSection, providersSection])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 18
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)

        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: 360),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -20),
            generalSection.widthAnchor.constraint(equalTo: stack.widthAnchor),
            displaySection.widthAnchor.constraint(equalTo: stack.widthAnchor),
            sessionsSection.widthAnchor.constraint(equalTo: stack.widthAnchor),
            powerSection.widthAnchor.constraint(equalTo: stack.widthAnchor),
            providersSection.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])

        self.view = root
        root.layoutSubtreeIfNeeded()
        preferredContentSize = root.fittingSize
    }

    private func makeSection(title: String, rows: [NSView]) -> NSView {
        let heading = NSTextField(labelWithString: title)
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        heading.textColor = .labelColor

        let box = NSBox()
        box.boxType = .primary
        box.titlePosition = .noTitle
        box.contentViewMargins = NSSize(width: 12, height: 8)
        box.translatesAutoresizingMaskIntoConstraints = false

        let inner = NSStackView()
        inner.orientation = .vertical
        inner.alignment = .leading
        inner.spacing = 8
        inner.translatesAutoresizingMaskIntoConstraints = false

        for (index, row) in rows.enumerated() {
            if index > 0 && !row.isHidden {
                let sep = NSBox()
                sep.boxType = .separator
                sep.translatesAutoresizingMaskIntoConstraints = false
                inner.addArrangedSubview(sep)
                sep.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true
            }
            inner.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true
        }

        if let boxContent = box.contentView {
            boxContent.addSubview(inner)
            NSLayoutConstraint.activate([
                inner.topAnchor.constraint(equalTo: boxContent.topAnchor),
                inner.leadingAnchor.constraint(equalTo: boxContent.leadingAnchor),
                inner.trailingAnchor.constraint(equalTo: boxContent.trailingAnchor),
                inner.bottomAnchor.constraint(equalTo: boxContent.bottomAnchor),
            ])
        }

        let section = NSStackView(views: [heading, box])
        section.orientation = .vertical
        section.alignment = .leading
        section.spacing = 6
        section.translatesAutoresizingMaskIntoConstraints = false
        box.widthAnchor.constraint(equalTo: section.widthAnchor).isActive = true
        return section
    }

    private func makeRow(title: String, control: NSView) -> NSStackView {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 13)
        label.textColor = .labelColor
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        label.lineBreakMode = .byTruncatingTail

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let row = NSStackView(views: [label, spacer, control])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        return row
    }

    private func intervalLabel(_ minutes: Int) -> String {
        minutes == 1 ? "1 minute" : "\(minutes) minutes"
    }

    private func resizeWindow() {
        view.layoutSubtreeIfNeeded()
        preferredContentSize = view.fittingSize
        view.window?.setContentSize(preferredContentSize)
    }

    @objc private func handleLaunchAtLogin() {
        settings.setLaunchAtLogin(launchSwitch.state == .on)
        launchSwitch.state = settings.launchAtLogin ? .on : .off
    }

    @objc private func handleRefreshPopup() {
        let tag = refreshPopup.selectedTag()
        if tag == Self.customTag {
            customMode = true
            customRow.isHidden = false
            customStepper.integerValue = settings.refreshIntervalMinutes
            customLabel.stringValue = "Every \(intervalLabel(settings.refreshIntervalMinutes))"
        } else {
            customMode = false
            customRow.isHidden = true
            settings.refreshIntervalMinutes = tag
        }
        resizeWindow()
    }

    @objc private func handleCustomStepper() {
        let minutes = customStepper.integerValue
        settings.refreshIntervalMinutes = minutes
        customLabel.stringValue = "Every \(intervalLabel(minutes))"
    }

    @objc private func handlePauseDispatch() {
        settings.unattendedDispatchPaused = pauseDispatchSwitch.state == .on
        if !settings.unattendedDispatchPaused {
            Task { await ContinuationStore.shared.evaluateDue() }
        }
    }

    @objc private func handleCountdownToggle() {
        settings.showResetCountdown = (countdownSwitch.state == .on)
    }

    @objc private func handleSessionMonitoringToggle() {
        settings.sessionMonitoringEnabled = (sessionMonitoringSwitch.state == .on)
    }

    @objc private func handleSessionNotificationsToggle() {
        let enabled = sessionNotificationsSwitch.state == .on
        settings.sessionNotificationsEnabled = enabled
        if enabled {
            SessionNotifier.shared.requestAuthorizationIfNeeded()
        }
    }

    @objc private func handleSessionAuditLogToggle() {
        settings.sessionAuditLogEnabled = (sessionAuditLogSwitch.state == .on)
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSSecureTextField, field === t3MCPTokenField else { return }
        settings.t3MCPToken = field.stringValue
    }

    @objc private func handleRevealAuditLog() {
        let url = SessionAuditLogger.shared.logURL
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            let dir = url.deletingLastPathComponent()
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            NSWorkspace.shared.open(dir)
        }
    }

    private func auditSummaryText() -> String {
        let logger = SessionAuditLogger.shared
        let pipeline = logger.readActiveRTKPipelineName() ?? "none"
        let url = logger.logURL
        if let data = try? Data(contentsOf: url), !data.isEmpty {
            let lines = data.reduce(0) { $0 + ($1 == 0x0A ? 1 : 0) }
            let kb = max(1, (data.count + 512) / 1024)
            return "RTK: \(pipeline) · \(lines) entries (\(kb) KB)"
        }
        return "RTK: \(pipeline) · no entries yet"
    }

    @objc private func handlePreventSleepToggle() {
        settings.preventIdleSleepWhileWorking = (preventSleepSwitch.state == .on)
    }

    @objc private func handlePreventSleepOnBatteryToggle() {
        settings.preventSleepOnBattery = (preventSleepOnBatterySwitch.state == .on)
        batteryRow.isHidden = !settings.preventSleepOnBattery
        resizeWindow()
    }

    @objc private func handleBatteryPercentStepper() {
        settings.preventSleepMinBatteryPercent = batteryPercentStepper.integerValue
        batteryPercentLabel.stringValue = "Min battery \(settings.preventSleepMinBatteryPercent)%"
    }

    @objc private func handleProviderToggle(_ sender: NSSwitch) {
        guard sender.tag >= 0, sender.tag < providerSwitches.count else { return }
        let isOn = (sender.state == .on)
        for provider in providerSwitches[sender.tag].providers {
            settings.setVisible(provider, isOn)
        }
    }
}
