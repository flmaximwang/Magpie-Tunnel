import Darwin
import Foundation

/// Watches the tunnel status directory via kqueue vnode events and invokes
/// `onChange` after a short debounce so bursts of concurrent tunnel transitions
/// coalesce into one UI refresh.
final class StatusDirectoryWatcher {
    let directory: String
    let debounceInterval: TimeInterval
    private let queue: DispatchQueue
    private let onChange: () -> Void

    private let lock = NSLock()
    private var isStarted = false
    private var source: DispatchSourceFileSystemObject?
    private var pendingWorkItem: DispatchWorkItem?

    init(directory: String,
         debounceInterval: TimeInterval = 0.1,
         queue: DispatchQueue = .main,
         onChange: @escaping () -> Void) {
        self.directory = directory
        self.debounceInterval = debounceInterval
        self.queue = queue
        self.onChange = onChange
    }

    deinit {
        stop()
    }

    /// Starts watching `directory`, creating it if necessary.
    @discardableResult
    func start() -> Bool {
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        lock.lock()
        isStarted = true
        if source != nil {
            lock.unlock()
            return true
        }
        lock.unlock()
        return armSource()
    }

    /// Stops watching and cancels any pending debounced notification.
    func stop() {
        lock.lock()
        isStarted = false
        let work = pendingWorkItem
        pendingWorkItem = nil
        let existingSource = source
        source = nil
        lock.unlock()

        work?.cancel()
        existingSource?.cancel()
    }

    private func armSource() -> Bool {
        let fd = open(directory, O_EVTONLY)
        guard fd >= 0 else { return false }

        let vnodeSource = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .delete, .rename, .revoke],
            queue: queue
        )
        vnodeSource.setCancelHandler {
            close(fd)
        }
        vnodeSource.setEventHandler { [weak self, weak vnodeSource] in
            guard let self, let vnodeSource else { return }
            let events = vnodeSource.data
            if events.contains(.delete) || events.contains(.rename) || events.contains(.revoke) {
                self.rearmIfNeeded(after: vnodeSource)
            }
            self.scheduleDebouncedNotification()
        }

        lock.lock()
        guard isStarted, source == nil else {
            lock.unlock()
            vnodeSource.cancel()
            return false
        }
        source = vnodeSource
        lock.unlock()

        vnodeSource.resume()
        return true
    }

    private func rearmIfNeeded(after expiredSource: DispatchSourceFileSystemObject) {
        lock.lock()
        guard isStarted, source === expiredSource else {
            lock.unlock()
            return
        }
        source = nil
        lock.unlock()

        expiredSource.cancel()
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        _ = armSource()
    }

    private func scheduleDebouncedNotification() {
        lock.lock()
        guard isStarted else {
            lock.unlock()
            return
        }
        pendingWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.fireIfStarted()
        }
        pendingWorkItem = item
        lock.unlock()

        queue.asyncAfter(deadline: .now() + debounceInterval, execute: item)
    }

    private func fireIfStarted() {
        lock.lock()
        let shouldFire = isStarted
        pendingWorkItem = nil
        lock.unlock()

        guard shouldFire else { return }
        onChange()
    }
}
