import AppKit
import UniformTypeIdentifiers

final class ScheduleTextView: NSTextView {
    var attachImage: ((Data) -> Void)?

    override func paste(_ sender: Any?) {
        let pasteboard = NSPasteboard.general
        if let image = NSImage(pasteboard: pasteboard),
           let tiffData = image.tiffRepresentation,
           let bitmap = NSBitmapImageRep(data: tiffData),
           let pngData = bitmap.representation(using: .png, properties: [:]) {
            attachImage?(pngData)
            return
        }
        super.paste(sender)
    }

    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(paste(_:)) {
            return NSPasteboard.general.canReadObject(forClasses: [NSImage.self], options: nil)
                || super.validateMenuItem(menuItem)
        }
        return super.validateMenuItem(menuItem)
    }
}

@MainActor
final class ScheduleComposer: NSObject, NSWindowDelegate {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 780),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable],
                          backing: .buffered, defer: false)
    private var response: CheckedContinuation<Bool, Never>?
    private var files: [URL] = []
    private weak var editor: ScheduleTextView?

    func configure(form: NSView, editor: ScheduleTextView, editing: Bool) {
        self.editor = editor
        window.title = editing ? "Edit Scheduled Message" : "Schedule Message"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.collectionBehavior = .fullScreenPrimary
        window.contentMinSize = NSSize(width: 460, height: 420)
        let save = NSButton(title: editing ? "Save" : "Schedule", target: self, action: #selector(submit))
        save.keyEquivalent = "\r"
        save.keyEquivalentModifierMask = .command
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(dismiss))
        cancel.keyEquivalent = "\u{1b}"
        let attach = NSButton(title: "Attach Image or Audio…", target: self, action: #selector(chooseFiles))
        attach.toolTip = "Insert a private local copy. Delete its path from the message to remove it."
        let buttons = NSStackView(views: [attach, NSView(), cancel, save])
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        form.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = form
        let root = window.contentView!
        for view in [scroll, buttons] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        let clip = scroll.contentView
        let fill = form.heightAnchor.constraint(equalTo: clip.heightAnchor)
        fill.priority = .defaultLow
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            scroll.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            scroll.bottomAnchor.constraint(equalTo: buttons.topAnchor, constant: -12),
            buttons.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            buttons.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            buttons.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
            form.widthAnchor.constraint(equalTo: clip.widthAnchor),
            form.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            form.topAnchor.constraint(equalTo: clip.topAnchor),
            form.heightAnchor.constraint(greaterThanOrEqualTo: clip.heightAnchor), fill
        ])
        editor.attachImage = { [weak self] data in
            self?.insert(name: "Image.png") { try data.write(to: $0) }
        }
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(editor)
    }

    func confirm() async -> Bool {
        await withCheckedContinuation { response = $0 }
    }

    @objc private func submit() { finish(true) }
    @objc private func dismiss() { window.performClose(nil) }
    func windowWillClose(_ notification: Notification) { finish(false) }

    private func finish(_ accepted: Bool) {
        response?.resume(returning: accepted)
        response = nil
    }

    @objc private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, .audio]
        panel.allowsMultipleSelection = true
        panel.beginSheetModal(for: window) { [weak self] result in
            guard result == .OK else { return }
            for file in panel.urls {
                self?.insert(name: file.lastPathComponent) { try FileManager.default.copyItem(at: file, to: $0) }
            }
        }
    }

    static let attachmentRoot = URL.applicationSupportDirectory.appending(path: "Agent Trace/Attachments")

    func insert(name: String, write: (URL) throws -> Void) {
        guard let editor else { return }
        let directory = Self.attachmentRoot.appending(path: "\(UUID().uuidString)", directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let file = directory.appending(component: name)
            try write(file)
            files.append(file)
            window.makeFirstResponder(editor)
            editor.insertText("\nLocal attachment: \(file.path)\n", replacementRange: editor.selectedRange())
        } catch {
            try? FileManager.default.removeItem(at: directory)
            NSAlert(error: error).beginSheetModal(for: window)
        }
    }

    func close(keeping prompts: [String]) {
        for file in files where !prompts.contains(where: { $0.contains(file.path) }) {
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
        }
        window.close()
    }
}
