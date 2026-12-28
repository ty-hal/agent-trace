import Foundation

final class ConfigFileWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.agenttrace.configwatcher", qos: .utility)
    private let debounceInterval: TimeInterval
    private var sources: [DispatchSourceFileSystemObject] = []
    private var debounceWorkItem: DispatchWorkItem?
    private var onChange: (@Sendable () -> Void)?
    private let homeDir: URL

    init(
        homeDir: URL = FileManager.default.homeDirectoryForCurrentUser,
        debounceInterval: TimeInterval = 1.0
    ) {
        self.homeDir = homeDir
        self.debounceInterval = debounceInterval
    }

    deinit {
        stop()
    }

    func start(onChange: @escaping @Sendable () -> Void) {
        queue.sync {
            stopLocked()
            self.onChange = onChange

            let relativePaths = [
                ".claude",
                ".codex",
                ".codex_secondary",
                ".gemini",
                ".config/opencode"
            ]

            let fm = FileManager.default
            for rel in relativePaths {
                let dirURL = homeDir.appendingPathComponent(rel, isDirectory: true)
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: dirURL.path, isDirectory: &isDir), isDir.boolValue else {
                    continue
                }
                let fd = open(dirURL.path, O_EVTONLY)
                guard fd >= 0 else { continue }

                let source = DispatchSource.makeFileSystemObjectSource(
                    fileDescriptor: fd,
                    eventMask: [.write, .rename, .delete],
                    queue: queue
                )
                source.setEventHandler { [weak self] in
                    self?.scheduleChangeLocked()
                }
                source.setCancelHandler {
                    close(fd)
                }
                source.resume()
                sources.append(source)
            }
        }
    }

    func stop() {
        queue.sync {
            stopLocked()
        }
    }

    private func stopLocked() {
        debounceWorkItem?.cancel()
        debounceWorkItem = nil
        for source in sources {
            source.cancel()
        }
        sources.removeAll()
        onChange = nil
    }

    private func scheduleChangeLocked() {
        debounceWorkItem?.cancel()
        let callback = onChange
        let workItem = DispatchWorkItem {
            guard let callback else { return }
            Task { @MainActor in
                callback()
            }
        }
        debounceWorkItem = workItem
        queue.asyncAfter(deadline: .now() + debounceInterval, execute: workItem)
    }
}
