import Foundation

/// Splits a byte stream into complete lines without copying the data.
/// It keeps the incomplete tail line until more bytes arrive.
final class LineSplitter {
    private var buffer: UnsafeMutableRawPointer
    private var capacity: Int
    private var head = 0
    private var tail = 0
    private var discarding = false
    private let maxLine: Int
    private let minRoom: Int
    /// errno of the last failed read. nil if no read failed.
    private(set) var readError: Int32?
    /// Counters for tests.
    private(set) var moveCount = 0
    private(set) var growCount = 0

    init(initialCapacity: Int = 1 << 20, minRoom: Int = 64 * 1024, maxLine: Int = 16 << 20) {
        capacity = initialCapacity
        self.minRoom = minRoom
        self.maxLine = maxLine
        buffer = UnsafeMutableRawPointer.allocate(byteCount: initialCapacity, alignment: 16)
    }

    deinit { buffer.deallocate() }

    /// Drops the incomplete tail line.
    func reset() {
        head = 0
        tail = 0
        discarding = false
    }

    /// Reads from `fd` until EOF. Calls `onLine` for every complete line (without `\n`).
    /// Returns the number of bytes read. A failed read stops the loop and sets `readError`.
    @discardableResult
    func drain(fd: Int32, onLine: (UnsafeRawBufferPointer) -> Void) -> Int {
        var total = 0
        while true {
            if capacity - tail < minRoom { makeRoom() }
            let n = read(fd, buffer + tail, capacity - tail)
            if n < 0 {
                if errno == EINTR { continue }
                readError = errno
                break
            }
            if n == 0 { break }
            total += n
            tail += n
            emitLines(onLine)
        }
        return total
    }

    private func emitLines(_ onLine: (UnsafeRawBufferPointer) -> Void) {
        while head < tail {
            let count = tail - head
            guard let hit = memchr(buffer + head, 0x0A, count) else {
                if discarding || count > maxLine {
                    // Line too long: drop what we have and skip to the next newline.
                    discarding = true
                    head = tail
                }
                break
            }
            let end = buffer.distance(to: hit)
            if discarding {
                discarding = false
            } else {
                var len = end - head
                if len > 0, buffer.load(fromByteOffset: end - 1, as: UInt8.self) == 0x0D { len -= 1 }
                onLine(UnsafeRawBufferPointer(start: buffer + head, count: len))
            }
            head = end + 1
        }
        if head == tail {
            head = 0
            tail = 0
        }
    }

    private func makeRoom() {
        if head > 0 {
            memmove(buffer, buffer + head, tail - head)
            tail -= head
            head = 0
            moveCount += 1
            if capacity - tail >= minRoom { return }
        }
        growCount += 1
        let newCapacity = capacity * 2
        let newBuffer = UnsafeMutableRawPointer.allocate(byteCount: newCapacity, alignment: 16)
        memcpy(newBuffer, buffer, tail)
        buffer.deallocate()
        buffer = newBuffer
        capacity = newCapacity
    }
}

/// Follows one log file. The caller calls `poll()` about every 0.5 seconds.
/// It reads the file only. It passes complete lines to `onLine`.
public final class LogTailer {
    public let path: String
    public var onLine: (UnsafeRawBufferPointer) -> Void
    public var onClosed: () -> Void

    private var fd: Int32 = -1
    private var inode: UInt64 = 0
    private var offset: Int64 = 0
    private let splitter = LineSplitter()
    /// Set when a read fails. The tailer then stops reading.
    public private(set) var error: String?

    public init(
        path: String,
        onLine: @escaping (UnsafeRawBufferPointer) -> Void,
        onClosed: @escaping () -> Void
    ) {
        self.path = path
        self.onLine = onLine
        self.onClosed = onClosed
    }

    deinit { if fd >= 0 { close(fd) } }

    /// Releases the file handle without calling `onClosed`.
    public func stop() {
        if fd >= 0 { close(fd) }
        fd = -1
    }

    public func poll() {
        if error != nil { return }
        var st = stat()
        let pathOK = stat(path, &st) == 0

        if fd >= 0 {
            var mine = stat()
            let current = fstat(fd, &mine) == 0
            let replaced = !pathOK || UInt64(st.st_ino) != inode
            let truncated = pathOK && !replaced && current && Int64(st.st_size) < offset
            if replaced {
                offset += Int64(splitter.drain(fd: fd, onLine: onLine))
                if failIfNeeded() { return }
                finishFile()
            } else if truncated {
                finishFile()
            }
        }

        if fd < 0 {
            guard pathOK else { return }
            let newFd = open(path, O_RDONLY)
            if newFd < 0 { return }
            var opened = stat()
            if fstat(newFd, &opened) != 0 {
                close(newFd)
                return
            }
            fd = newFd
            inode = UInt64(opened.st_ino)
            offset = 0
            splitter.reset()
        }

        offset += Int64(splitter.drain(fd: fd, onLine: onLine))
        _ = failIfNeeded()
    }

    private func failIfNeeded() -> Bool {
        guard let code = splitter.readError else { return false }
        error = "로그를 읽을 수 없습니다 (errno \(code))"
        return true
    }

    private func finishFile() {
        if fd >= 0 { close(fd) }
        fd = -1
        splitter.reset()
        onClosed()
    }

    /// Reads a whole file once from the start. Does not call any close callback.
    /// Returns false if the file cannot be opened or a read fails.
    @discardableResult
    public static func readFile(at path: String, onLine: (UnsafeRawBufferPointer) -> Void) -> Bool {
        let fd = open(path, O_RDONLY)
        if fd < 0 { return false }
        defer { close(fd) }
        let splitter = LineSplitter()
        splitter.drain(fd: fd, onLine: onLine)
        return splitter.readError == nil
    }
}
