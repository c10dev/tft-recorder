import AppKit
import CoreGraphics
import Foundation
import ImageIO
import Darwin
import ScreenCaptureKit
import UniformTypeIdentifiers

// MARK: - Schedule (pure)

/// When to take screenshots. Pure functions.
public enum CaptureSchedule {
    public static let normalInterval: TimeInterval = 2.0
    public static let augmentInterval: TimeInterval = 0.5
    /// Round marks after which the preparation of 2-1, 3-2 or 4-2 starts.
    public static let augmentMarkCounts: Set<Int> = [4, 12, 19]

    /// True from the 4th, 12th or 19th draft/combat mark until the next `planning` mark.
    public static func isAugmentWindow(roundMarks: Int, lastPhase: Phase?) -> Bool {
        augmentMarkCounts.contains(roundMarks) && lastPhase != .planning
    }

    /// nil outside a match: no screenshots.
    public static func interval(for state: LiveState) -> TimeInterval? {
        guard state.matchId != nil else { return nil }
        return isAugmentWindow(roundMarks: state.roundMarks, lastPhase: state.lastPhase)
            ? augmentInterval : normalInterval
    }

    /// The next time on the grid of `interval` after `previousDue` that is later than `now`.
    /// A late capture skips the turns that it missed.
    public static func nextDue(previousDue: TimeInterval, now: TimeInterval, interval: TimeInterval) -> TimeInterval {
        var due = previousDue + interval
        if due <= now {
            let missed = ((now - due) / interval).rounded(.down) + 1
            due += missed * interval
        }
        return due
    }
}

// MARK: - Disk and names (pure)

public enum CaptureRules {
    /// Below this much free space nothing is captured.
    public static let minimumFreeBytes: Int64 = 5_000_000_000

    /// Match ids that may become folder names.
    public static func isSafeMatchId(_ id: String) -> Bool {
        !id.isEmpty && id.range(of: "^[A-Za-z0-9-]+$", options: .regularExpression) != nil
    }

    /// File name of a screenshot taken at an epoch time in milliseconds.
    public static func fileName(epochMs: Int64) -> String { "\(epochMs).heic" }

    /// 13 digits and `.heic`: the only names that analysis and cleanup touch.
    public static func isFrameFileName(_ name: String) -> Bool {
        name.range(of: "^[0-9]{13}\\.heic$", options: .regularExpression) != nil
    }

    public static func epochMs(ofFrameFileName name: String) -> Int64? {
        isFrameFileName(name) ? Int64(name.prefix(13)) : nil
    }

    public static func framesDirectory(dataDir: URL, matchId: String) -> URL {
        dataDir.appendingPathComponent("frames", isDirectory: true).appendingPathComponent(matchId, isDirectory: true)
    }

    /// `frames/<id>/.keep`: an empty file that says "never clean up the screenshots of this match".
    public static func keepMarker(dataDir: URL, matchId: String) -> URL {
        framesDirectory(dataDir: dataDir, matchId: matchId).appendingPathComponent(".keep")
    }

    public static func isKept(dataDir: URL, matchId: String) -> Bool {
        var st = stat()
        return lstat(keepMarker(dataDir: dataDir, matchId: matchId).path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG
    }

    /// Creates the marker (mode 0600) and the folders (0700). Returns false if that failed.
    @discardableResult
    public static func markKept(dataDir: URL, matchId: String) -> Bool {
        guard isSafeMatchId(matchId) else { return false }
        let dir = framesDirectory(dataDir: dataDir, matchId: matchId)
        let fm = FileManager.default
        do {
            try fm.createDirectory(
                at: dir.deletingLastPathComponent(), withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch { return false }
        chmod(dir.path, 0o700)
        let fd = open(keepMarker(dataDir: dataDir, matchId: matchId).path, O_WRONLY | O_CREAT | O_NOFOLLOW, 0o600)
        if fd < 0 { return isKept(dataDir: dataDir, matchId: matchId) }
        close(fd)
        return true
    }

    /// Deletes `<13 digits>.heic.part` files that a stopped capture left in `frames/<id>/`.
    /// Plain files only, directly in the match folders. Call it with the watch lock held.
    @discardableResult
    public static func removeStaleParts(dataDir: URL) -> Int {
        let fm = FileManager.default
        let root = dataDir.appendingPathComponent("frames", isDirectory: true)
        var count = 0
        for id in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] where isSafeMatchId(id) {
            let dir = root.appendingPathComponent(id, isDirectory: true)
            var dst = stat()
            guard lstat(dir.path, &dst) == 0, (dst.st_mode & S_IFMT) == S_IFDIR else { continue }
            for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
            where name.range(of: "^[0-9]{13}\\.heic\\.part$", options: .regularExpression) != nil {
                let path = dir.appendingPathComponent(name).path
                var st = stat()
                if lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, unlink(path) == 0 { count += 1 }
            }
        }
        return count
    }

    public static func freeBytes(at url: URL) -> Int64? {
        var fs = statfs()
        var probe = url
        while !FileManager.default.fileExists(atPath: probe.path), probe.pathComponents.count > 1 {
            probe.deleteLastPathComponent()
        }
        guard statfs(probe.path, &fs) == 0 else { return nil }
        return Int64(fs.f_bavail) * Int64(fs.f_bsize)
    }
}

// MARK: - Processes

public enum ProcessCheck {
    /// True if a process with this executable name runs. Only the name is read, never the arguments.
    public static func isRunning(executableName: String) -> Bool {
        var count = proc_listallpids(nil, 0)
        guard count > 0 else { return false }
        var pids = [pid_t](repeating: 0, count: Int(count) + 32)
        count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard count > 0 else { return false }
        var path = [CChar](repeating: 0, count: 4096)
        for pid in pids.prefix(Int(count)) where pid > 0 {
            // The path of the executable has the whole name. `proc_name` may cut it short.
            guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { continue }
            if URL(fileURLWithPath: String(decoding: path.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)).lastPathComponent == executableName { return true }
        }
        return false
    }
}

// MARK: - Screen recording permission

public enum ScreenPermission {
    /// Asks once if the permission is missing. Returns whether the permission is there now.
    public static func ensure() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        _ = CGRequestScreenCaptureAccess()
        return CGPreflightScreenCaptureAccess()
    }

    public static let guidance = """
    화면 기록 권한이 없어 화면을 저장하지 않고 로그만 기록합니다.
    시스템 설정 > 개인정보 보호 및 보안 > 화면 및 시스템 오디오 녹음에서 이 프로그램을 실행한 터미널 앱을 켠 뒤, 그 터미널 앱을 다시 시작하세요.
    """
}

// MARK: - Capture

public enum CaptureOutcome: Equatable, Sendable {
    case saved(URL)
    /// No TFT window on screen. Not an error.
    case noWindow
    case failed(String)
}

/// Takes a screenshot of the TFT window only, and nothing else on the screen.
/// The caller must call `_ = NSApplication.shared` once before the first capture.
public final class WindowCapture: Sendable {
    public static let bundleId = "com.riotgames.league.teamfighttactics"
    public static let timeoutSeconds = 10.0

    public let dataDir: URL
    /// Leave a `.keep` marker in the folder of every match that is captured.
    public let keepFrames: Bool

    public init(dataDir: URL, keepFrames: Bool = false) {
        self.dataDir = dataDir
        self.keepFrames = keepFrames
    }

    private final class Box<T>: @unchecked Sendable {
        var value: T?
    }

    /// Blocks until the screenshot is saved. `requestedAt` names the file.
    public func capture(matchId: String, requestedAt: Date) -> CaptureOutcome {
        guard CaptureRules.isSafeMatchId(matchId) else { return .failed("판 id가 폴더 이름으로 쓸 수 없는 형식입니다") }
        let contentBox = Box<Result<SCShareableContent, Error>>()
        let contentDone = DispatchSemaphore(value: 0)
        SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: true) { content, error in
            if let content { contentBox.value = .success(content) } else if let error { contentBox.value = .failure(error) }
            contentDone.signal()
        }
        guard contentDone.wait(timeout: .now() + Self.timeoutSeconds) == .success, let found = contentBox.value else {
            return .failed("창 목록을 받지 못했습니다")
        }
        let content: SCShareableContent
        switch found {
        case .success(let c): content = c
        case .failure(let e): return .failed("창 목록 오류: \(e.localizedDescription)")
        }
        let windows = content.windows.filter {
            $0.owningApplication?.bundleIdentifier == Self.bundleId && $0.frame.height > 300
        }
        guard let window = windows.max(by: { $0.frame.width < $1.frame.width }) else { return .noWindow }

        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        config.width = Int(filter.contentRect.width * CGFloat(filter.pointPixelScale))
        config.height = Int(filter.contentRect.height * CGFloat(filter.pointPixelScale))
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true

        let imageBox = Box<Result<CGImage, Error>>()
        let imageDone = DispatchSemaphore(value: 0)
        SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) { image, error in
            if let image { imageBox.value = .success(image) } else if let error { imageBox.value = .failure(error) }
            imageDone.signal()
        }
        guard imageDone.wait(timeout: .now() + Self.timeoutSeconds) == .success, let shot = imageBox.value else {
            return .failed("화면을 받지 못했습니다")
        }
        let image: CGImage
        switch shot {
        case .success(let i): image = i
        case .failure(let e): return .failed("캡처 오류: \(e.localizedDescription)")
        }
        return save(image, matchId: matchId, requestedAt: requestedAt)
    }

    /// Writes HEIC (quality 0.85) to a temporary name and renames it. Folders 0700, files 0600.
    func save(_ image: CGImage, matchId: String, requestedAt: Date) -> CaptureOutcome {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.heic.identifier as CFString, 1, nil)
        else { return .failed("HEIC로 저장할 수 없습니다") }
        CGImageDestinationAddImage(
            destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return .failed("HEIC로 저장할 수 없습니다") }

        let fm = FileManager.default
        let dir = CaptureRules.framesDirectory(dataDir: dataDir, matchId: matchId)
        do {
            try fm.createDirectory(
                at: dir.deletingLastPathComponent(), withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            return .failed("화면 폴더를 만들 수 없습니다: \(error.localizedDescription)")
        }
        chmod(dir.deletingLastPathComponent().path, 0o700)
        chmod(dir.path, 0o700)

        // The mark comes with the first screenshot, before any analysis.
        if keepFrames { CaptureRules.markKept(dataDir: dataDir, matchId: matchId) }
        let ms = Int64((requestedAt.timeIntervalSince1970 * 1000).rounded())
        let final = dir.appendingPathComponent(CaptureRules.fileName(epochMs: ms))
        let temp = dir.appendingPathComponent(CaptureRules.fileName(epochMs: ms) + ".part")
        let fd = open(temp.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        guard fd >= 0 else { return .failed("화면 파일을 만들 수 없습니다") }
        var written = 0
        let ok = (data as Data).withUnsafeBytes { raw -> Bool in
            while written < raw.count {
                let n = write(fd, raw.baseAddress! + written, raw.count - written)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                written += n
            }
            return true
        }
        close(fd)
        guard ok, rename(temp.path, final.path) == 0 else {
            unlink(temp.path)
            return .failed("화면 파일을 저장할 수 없습니다")
        }
        return .saved(final)
    }
}

// MARK: - Runner

/// Takes screenshots on its own thread while a match is running. It never touches the database.
public final class CaptureRunner: @unchecked Sendable {
    private let live: LiveStateBox
    private let dataDir: URL
    private let capture: @Sendable (String, Date) -> CaptureOutcome
    private let freeBytes: @Sendable (URL) -> Int64?
    private let notify: @Sendable (String) -> Void
    private let lock = NSLock()
    private var stopped = false
    private var thread: Thread?
    /// Number of files saved. For tests and summaries.
    private var savedCount = 0
    private var busy = false

    public init(
        dataDir: URL, live: LiveStateBox,
        capture: @escaping @Sendable (String, Date) -> CaptureOutcome,
        freeBytes: @escaping @Sendable (URL) -> Int64? = { CaptureRules.freeBytes(at: $0) },
        notify: @escaping @Sendable (String) -> Void
    ) {
        self.dataDir = dataDir
        self.live = live
        self.capture = capture
        self.freeBytes = freeBytes
        self.notify = notify
    }

    public var saved: Int { lock.lock(); defer { lock.unlock() }; return savedCount }

    private var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }

    public func start() {
        let t = Thread { [self] in run() }
        t.qualityOfService = .utility
        t.name = "tft-recorder.capture"
        lock.lock()
        thread = t
        lock.unlock()
        t.start()
    }

    public func stop() {
        lock.lock()
        stopped = true
        lock.unlock()
    }

    /// Stops and waits for a capture in progress, up to `timeout` seconds. Returns true if idle.
    @discardableResult
    public func stopAndWait(timeout: TimeInterval = 2) -> Bool {
        stop()
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            lock.lock()
            let idle = !busy
            lock.unlock()
            if idle { return true }
            Thread.sleep(forTimeInterval: 0.02)
        }
        lock.lock(); defer { lock.unlock() }
        return !busy
    }

    private func run() {
        var currentMatch: String?
        var reported = Set<String>()
        var diskWarned = false
        var due = 0.0
        var lastStart = 0.0
        while !isStopped {
            let state = live.value
            guard let id = state.matchId, let interval = CaptureSchedule.interval(for: state) else {
                currentMatch = nil
                Thread.sleep(forTimeInterval: 0.2)
                continue
            }
            let now = Date().timeIntervalSince1970
            if id != currentMatch {
                currentMatch = id
                reported = []
                diskWarned = false
                due = now
                lastStart = 0
            }
            // A shorter interval (augment window) pulls the next turn in.
            if lastStart > 0 { due = min(due, lastStart + interval) }
            if now < due {
                Thread.sleep(forTimeInterval: min(0.05, due - now))
                continue
            }
            if let free = freeBytes(dataDir), free < CaptureRules.minimumFreeBytes {
                if !diskWarned {
                    diskWarned = true
                    notify("남은 디스크가 5GB 미만이라 화면 저장을 멈춥니다.")
                }
            } else {
                let requested = Date()
                lock.lock()
                busy = true
                lock.unlock()
                let outcome = capture(id, requested)
                lock.lock()
                busy = false
                lock.unlock()
                switch outcome {
                case .saved:
                    lock.lock()
                    savedCount += 1
                    lock.unlock()
                case .noWindow:
                    break
                case .failed(let message):
                    // The same error is reported once per match.
                    if reported.insert(message).inserted { notify("화면 저장 오류: \(message)") }
                }
            }
            lastStart = now
            due = CaptureSchedule.nextDue(
                previousDue: due, now: Date().timeIntervalSince1970, interval: interval)
        }
    }
}
