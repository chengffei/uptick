import CryptoKit
import Foundation
import Security

/// The app found inside a downloaded update.
public struct InspectedApp: Sendable {
    public let bundleID: String
    public internal(set) var version: String
    public let build: String?
    public let teamID: String?
}

public enum InspectError: Error, LocalizedError, CustomStringConvertible {
    case unsupportedFormat(String)
    case noApp
    case tool(String)
    /// The server answered with an error status instead of the package.
    case httpStatus(Int)
    /// The server sent a web page (often an error or login page) instead of the package.
    case webPage
    /// The address is not https, so anyone on the way could change the file.
    case insecureAddress
    /// The dmg or zip holds an installer package, not an app (Installomator's pkgInDmg,
    /// pkgInZip). The package was copied out to this file for the Installer to open.
    case innerPackage(URL)

    /// Looked up in the main bundle, so the app's Localizable.strings translates them.
    public var errorDescription: String? {
        func text(_ key: String, _ args: CVarArg...) -> String {
            String(format: NSLocalizedString(key, comment: ""), arguments: args)
        }
        switch self {
        case .unsupportedFormat(let format): return text("The download is not a zip or dmg (%@).", format)
        case .noApp: return text("No app was found inside the download.")
        case .tool(let message): return message
        case .httpStatus(let code): return text("The download server answered with error %d.", code)
        case .webPage: return text("The download server sent a web page instead of the app. The vendor may block direct downloads.")
        case .insecureAddress: return text("The download address does not use https, so nothing was downloaded.")
        case .innerPackage: return text("No app was found inside the download.")
        }
    }

    public var description: String { errorDescription ?? "" }
}

/// An unpacked update: the app inside a zip or a mounted dmg. Call `close()` when done.
public final class PreparedPackage {
    public let app: URL
    public private(set) var info: InspectedApp
    let work: URL
    let mount: URL?

    init(app: URL, info: InspectedApp, work: URL, mount: URL?) {
        self.app = app
        self.info = info
        self.work = work
        self.mount = mount
    }

    /// Reads the version where the installed copy's was read.
    func apply(_ rule: VersionRule?) {
        if let version = rule?.version(in: app) { info.version = version }
    }

    public func close() {
        if let mount { try? PackageInspector.run("/usr/bin/hdiutil", ["detach", "-force", mount.path]) }
        try? FileManager.default.removeItem(at: work)
    }
}

/// Downloads an update package (zip or dmg), finds the app inside, and reads its identity.
public enum PackageInspector {
    /// Reads what an update contains without installing anything.
    public static func inspect(_ url: URL, rule: VersionRule? = nil, session: URLSession = .shared) async throws -> InspectedApp {
        let file = try await download(url, session: session)
        let package = try prepare(file)
        defer { package.close() }
        package.apply(rule)
        return package.info
    }

    /// Downloads into a fresh temporary folder and returns the file. The folder belongs to the caller.
    /// `progress` gets bytes received and the expected total, a few times a second.
    public static func download(_ url: URL, session: URLSession = .shared,
                                progress: (@Sendable (Int64, Int64?) -> Void)? = nil) async throws -> URL {
        guard url.scheme?.lowercased() == "https" else { throw InspectError.insecureAddress }
        let work = try workFolder()
        var request = URLRequest(url: url, timeoutInterval: 120)
        request.setValue("Uptick", forHTTPHeaderField: "User-Agent")
        let downloaded: URL, response: URLResponse
        do {
            if let progress {
                (downloaded, response) = try await ProgressDownload.run(
                    request, to: work.appendingPathComponent("incoming"), report: progress)
            } else {
                (downloaded, response) = try await session.download(for: request)
            }
        } catch {
            try? FileManager.default.removeItem(at: work)
            throw error
        }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            try? FileManager.default.removeItem(at: work)
            throw InspectError.httpStatus(http.statusCode)
        }
        let file = work.appendingPathComponent("package")
        try FileManager.default.moveItem(at: downloaded, to: file)
        return file
    }

    /// A new temporary folder, named after this process so `removeLeftovers` can tell whose it is.
    static func workFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("uptick-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// The process that made the folder is still there: this one, or `uptick install` in a terminal.
    static func isInUse(_ folder: URL) -> Bool {
        let parts = folder.lastPathComponent.split(separator: "-")
        // "uptick-<pid>-<UUID>"; up to 0.10.2 the pid was missing.
        guard parts.count == 7, let pid = pid_t(parts[1]), pid > 0 else { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try autoreleasepool(invoking: { try handle.read(upToCount: 1 << 20) }), !chunk.isEmpty {
            hash.update(data: chunk)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// The sum a `shasum` file ("<hash>  <name>" lines) gives for `name`.
    static func sha256(for name: String, in list: String) -> String? {
        for line in list.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: " ", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if fields.count == 2, fields[1] == name, fields[0].count == 64 { return fields[0].lowercased() }
        }
        return nil
    }

    /// Removes download folders a previous run left behind (quit mid-download, or crashed),
    /// detaching any disk image still mounted inside. Leaves those of running processes alone.
    public static func removeLeftovers(in temp: URL = FileManager.default.temporaryDirectory) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: temp, includingPropertiesForKeys: [.isDirectoryKey]) else { return }
        for dir in items where dir.lastPathComponent.hasPrefix("uptick-") && !isInUse(dir)
            && (try? dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            let mount = dir.appendingPathComponent("mount")
            if fm.fileExists(atPath: mount.path) { try? run("/usr/bin/hdiutil", ["detach", "-force", mount.path]) }
            try? fm.removeItem(at: dir)
        }
    }

    /// Unpacks a downloaded zip or dmg. Throws `unsupportedFormat` for anything else (e.g. pkg).
    public static func prepare(_ file: URL) throws -> PreparedPackage {
        let work = file.deletingLastPathComponent()
        do {
            switch try format(of: file) {
            case "zip":
                let out = work.appendingPathComponent("unzipped")
                try run("/usr/bin/ditto", ["-x", "-k", file.path, out.path], cancellable: true)
                let app = try findApp(in: out, orPackage: true)
                return PreparedPackage(app: app, info: try read(app), work: work, mount: nil)
            case "dmg":
                let mount = work.appendingPathComponent("mount")
                do {
                    try run("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-noverify", "-noautoopen",
                                                 "-mountpoint", mount.path, file.path], timeout: 300, cancellable: true)
                    let app = try findApp(in: mount, orPackage: true)
                    return PreparedPackage(app: app, info: try read(app), work: work, mount: mount)
                } catch {
                    try? run("/usr/bin/hdiutil", ["detach", "-force", mount.path])
                    throw error
                }
            case "web":
                throw InspectError.webPage
            case let other:
                throw InspectError.unsupportedFormat(other)
            }
        } catch InspectError.unsupportedFormat(let format) {
            throw InspectError.unsupportedFormat(format)   // keep the download for the caller
        } catch InspectError.innerPackage(let pkg) {
            try? FileManager.default.removeItem(at: work)
            throw InspectError.innerPackage(pkg)
        } catch {
            try? FileManager.default.removeItem(at: work)
            throw error
        }
    }

    /// Identifies the archive by its magic bytes; download URLs often hide the extension.
    static func format(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let head = try handle.read(upToCount: 4) ?? Data()
        if head.starts(with: [0x50, 0x4B]) { return "zip" }
        if head.starts(with: [0x78, 0x61, 0x72, 0x21]) { return "pkg" }
        if let text = String(data: head, encoding: .ascii), text.hasPrefix("<") || text.hasPrefix("{") { return "web" }
        // UDIF disk images end with a 512-byte "koly" trailer.
        let size = try handle.seekToEnd()
        if size >= 512 {
            try handle.seek(toOffset: size - 512)
            if try handle.read(upToCount: 4) == Data("koly".utf8) { return "dmg" }
        }
        return "unknown"
    }

    /// With `orPackage`, a folder holding no app but an installer package throws `innerPackage`
    /// with a copy of that package, made outside `folder` so it outlives the mount.
    static func findApp(in folder: URL, orPackage: Bool) throws -> URL {
        do {
            return try findApp(in: folder)
        } catch InspectError.noApp where orPackage {
            let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            guard let pkg = items.first(where: { ["pkg", "mpkg"].contains($0.pathExtension) }) else { throw InspectError.noApp }
            let holder = try workFolder()
            let copy = holder.appendingPathComponent(pkg.lastPathComponent)
            try run("/usr/bin/ditto", [pkg.path, copy.path])
            throw InspectError.innerPackage(copy)
        }
    }

    /// Shallowest .app wins, so helper apps nested inside the main bundle are ignored.
    static func findApp(in folder: URL) throws -> URL {
        let fm = FileManager.default
        var level = [folder]
        for _ in 0..<3 {
            var next: [URL] = []
            for dir in level {
                let items = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isSymbolicLinkKey])) ?? []
                if let app = items.first(where: { $0.pathExtension == "app" }) { return app }
                next += items.filter {
                    (try? $0.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]))
                        .map { $0.isDirectory == true && $0.isSymbolicLink != true } ?? false
                }
            }
            level = next
        }
        throw InspectError.noApp
    }

    public static func read(_ app: URL) throws -> InspectedApp {
        guard let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) as? [String: Any],
              let bundleID = info["CFBundleIdentifier"] as? String else { throw InspectError.noApp }
        return InspectedApp(bundleID: bundleID,
                            version: info["CFBundleShortVersionString"] as? String ?? "",
                            build: info["CFBundleVersion"] as? String,
                            teamID: teamID(of: app))
    }

    public static func teamID(of app: URL) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess
        else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }

    /// Whether Apple notarized the app; nil when that could not be found out. Asks Apple when no ticket is
    /// attached, as many notarized apps come without one.
    static func isNotarized(_ app: URL) -> Bool? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        process.arguments = ["--verify", "--check-notarization", "-R=notarized", app.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let ended = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in ended.signal() }
        guard (try? process.run()) != nil else { return nil }
        guard ended.wait(timeout: .now() + 60) == .success else {
            process.terminate()
            return nil
        }
        // 3: the signature is fine but does not meet the requirement. 1: some other failure.
        switch process.terminationStatus {
        case 0: return true
        case 3: return false
        default: return nil
        }
    }

    /// What `pkgutil --check-signature` says about an installer package.
    struct PackageSignature: Equatable, Sendable {
        /// Signed with a certificate that chains to Apple.
        let isSigned: Bool
        let teamID: String?
    }

    /// An installer package runs its scripts as root, so who signed it is checked before it is opened.
    static func packageSignature(of pkg: URL) -> PackageSignature {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/pkgutil")
        process.arguments = ["--check-signature", pkg.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        guard (try? process.run()) != nil else { return PackageSignature(isSigned: false, teamID: nil) }
        // Read before waiting: a full pipe would block pkgutil forever.
        let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        process.waitUntilExit()
        return packageSignature(status: process.terminationStatus, output: output)
    }

    /// pkgutil exits 0 only for a signature it trusts. The signer is the first certificate in the
    /// chain, e.g. `1. Developer ID Installer: Example Inc (ABCDE12345)`.
    static func packageSignature(status: Int32, output: String) -> PackageSignature {
        guard status == 0, !output.contains("no signature") else { return PackageSignature(isSigned: false, teamID: nil) }
        var team: String?
        for line in output.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("1. ") else { continue }
            if let match = trimmed.range(of: #"\(([A-Z0-9]{10})\)$"#, options: .regularExpression) {
                team = String(trimmed[match].dropFirst().dropLast())
            }
            break
        }
        return PackageSignature(isSigned: true, teamID: team)
    }

    /// Runs a tool to its end. A tool still going after `timeout` seconds is stopped; so is a
    /// `cancellable` one when the task is cancelled. Cleaning up must not be `cancellable`.
    static func run(_ tool: String, _ arguments: [String], timeout: TimeInterval = 3600, cancellable: Bool = false) throws {
        let name = (tool as NSString).lastPathComponent
        // A file, not a pipe: a full pipe blocks the tool, and a helper it leaves running
        // (hdiutil's) would keep the pipe open. Unlinked at once, so it goes with its handle.
        let log = FileManager.default.temporaryDirectory.appendingPathComponent("uptick-log-\(UUID().uuidString)")
        try Data().write(to: log)
        let output = try FileHandle(forUpdating: log)
        try? FileManager.default.removeItem(at: log)
        defer { try? output.close() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = output
        let ended = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in ended.signal() }
        try process.run()
        let deadline = Date().addingTimeInterval(timeout)
        while ended.wait(timeout: .now() + 0.1) == .timedOut {
            let cancelled = cancellable && Task.isCancelled
            guard cancelled || Date() > deadline else { continue }
            process.terminate()
            if ended.wait(timeout: .now() + 5) == .timedOut { kill(process.processIdentifier, SIGKILL) }
            if cancelled { throw CancellationError() }
            throw InspectError.tool("\(name) failed: no answer after \(Int(timeout)) seconds")
        }
        guard process.terminationStatus == 0 else {
            try? output.seek(toOffset: 0)
            let text = String(decoding: (try? output.read(upToCount: 800)) ?? Data(), as: UTF8.self)
            throw InspectError.tool("\(name) failed: \(text.prefix(200))")
        }
    }
}

/// A download that reports progress. The async `URLSession.download` never calls
/// `didWriteData`, so this runs a delegate-based task instead.
final class ProgressDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destination: URL
    private let report: @Sendable (Int64, Int64?) -> Void
    private var continuation: CheckedContinuation<(URL, URLResponse), Error>?
    private var moved: Result<URL, Error>?
    private var lastReport = Date.distantPast
    private let lock = NSLock()
    private var cancelled = false

    private init(destination: URL, report: @escaping @Sendable (Int64, Int64?) -> Void) {
        self.destination = destination
        self.report = report
    }

    static func run(_ request: URLRequest, to destination: URL,
                    report: @escaping @Sendable (Int64, Int64?) -> Void) async throws -> (URL, URLResponse) {
        let delegate = ProgressDownload(destination: destination, report: report)
        // The delegate queue is serial, so the callbacks below never overlap.
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.start(request, in: session, continuation)
            }
        } onCancel: {
            delegate.cancel(session)
        }
    }

    /// Creating a task in an invalidated session raises an exception, and a task cancelled early
    /// runs `onCancel` first. The lock puts the two in order.
    private func start(_ request: URLRequest, in session: URLSession, _ continuation: CheckedContinuation<(URL, URLResponse), Error>) {
        let started = lock.withLock { () -> Bool in
            guard !cancelled else { return false }
            self.continuation = continuation
            session.downloadTask(with: request).resume()
            return true
        }
        if !started { continuation.resume(throwing: CancellationError()) }
    }

    private func cancel(_ session: URLSession) {
        lock.withLock { cancelled = true }
        session.invalidateAndCancel()
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let now = Date()
        guard now.timeIntervalSince(lastReport) >= 0.1 else { return }
        lastReport = now
        report(totalBytesWritten, totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : nil)
    }

    /// The file at `location` is deleted when this returns, so move it now.
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        moved = Result { try FileManager.default.moveItem(at: location, to: destination); return destination }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let continuation else { return }
        self.continuation = nil
        if let error { return continuation.resume(throwing: error) }
        switch moved {
        case .success(let file)?:
            continuation.resume(returning: (file, task.response ?? URLResponse()))
        case .failure(let error)?:
            continuation.resume(throwing: error)
        case nil:
            continuation.resume(throwing: URLError(.cannotCreateFile))
        }
    }
}
