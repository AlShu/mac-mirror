import Cocoa
import CryptoKit

// Self-updater with no third-party framework.
//
// The update source ("feed") is a small JSON file, latest-mac.json (format: docs/protocol.md):
//   { "version": "1.1.0",
//     "url": "ScreenPeek-1.1.0-mac.zip",        // absolute, or relative to the feed URL
//     "signature": "<base64 Ed25519 signature of the zip>",
//     "sha256": "…", "notes": "…", "minimumSystemVersion": "12.3" }
//
// Anyone may host it (the project site, GitHub releases, localhost, a fork). Trust
// does not come from the host but from the signature: the app only installs a zip
// signed by the private key whose public half was baked into this build
// (update-public-key.txt → Info.plist SPUpdatePublicKey). A build without a key can
// still check and open the download link, but never installs anything by itself.

struct UpdateManifest: Decodable {
    let version: String
    let url: String
    let signature: String?
    let sha256: String?
    let notes: String?
    let minimumSystemVersion: String?
}

struct AvailableUpdate {
    let manifest: UpdateManifest
    let downloadURL: URL
    var version: String { manifest.version }
}

enum UpdateError: LocalizedError {
    case badFeed(String)
    case noKey
    case notSigned
    case badSignature
    case badPackage(String)
    case notWritable(String)

    var errorDescription: String? {
        switch self {
        case .badFeed(let why):     return "The update source did not answer properly (\(why))."
        case .noKey:                return "This build has no update key, so it cannot verify updates. Download the new version manually."
        case .notSigned:            return "The update is not signed."
        case .badSignature:         return "The update's signature does not match. It was not installed."
        case .badPackage(let why):  return "The update package is not usable: \(why)."
        case .notWritable(let dir): return "Cannot replace the app: \(dir) is not writable."
        }
    }
}

final class Updater {
    struct Source {
        let title: String
        let url: String
    }

    static let shared = Updater()

    /// Asked before an automatic install restarts the app; false while a phone is viewing.
    var isIdle: () -> Bool = { true }

    private(set) var available: AvailableUpdate?
    private(set) var staged: (update: AvailableUpdate, app: URL)?
    private(set) var busy = false
    private(set) var lastError: String?
    private var timer: Timer?
    private let defaults = UserDefaults.standard

    /// Everything here is asynchronous: an unreachable or slow server can delay an
    /// update, never the app. Strict limits so a dead server fails fast instead of
    /// leaving a check "busy" for minutes, and no caching or cookies.
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15        // no bytes for 15 s → give up
        config.timeoutIntervalForResource = 300      // whole download: 5 min max
        config.waitsForConnectivity = false          // offline → fail now, retry in ~3 h
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        return URLSession(configuration: config)
    }()

    // MARK: Build-time facts

    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    static var publicKey: Curve25519.Signing.PublicKey? {
        guard let base64 = info("SPUpdatePublicKey"), let raw = Data(base64Encoded: base64) else { return nil }
        return try? Curve25519.Signing.PublicKey(rawRepresentation: raw)
    }

    /// Ready-made sources for the "Update Source…" picker; the first is the default.
    static var sources: [Source] {
        var list = [Source(title: "Project website",
                           url: info("SPUpdateFeedURL") ?? "https://mac-remote-screen.http200.shop/download/latest-mac.json")]
        if let github = info("SPGitHubFeedURL"), !github.contains("OWNER") {
            list.append(Source(title: "GitHub releases", url: github))
        }
        list.append(Source(title: "This Mac (localhost:8000)", url: "http://localhost:8000/latest-mac.json"))
        return list
    }

    private static func info(_ key: String) -> String? {
        guard let value = Bundle.main.infoDictionary?[key] as? String, !value.isEmpty else { return nil }
        return value
    }

    // MARK: Settings

    var feedURL: String {
        get { defaults.string(forKey: "updateFeedURL") ?? Updater.sources[0].url }
        set { defaults.set(newValue, forKey: "updateFeedURL"); available = nil; staged = nil }
    }

    var checkDaily: Bool {
        get { defaults.object(forKey: "updateCheckDaily") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "updateCheckDaily") }
    }

    var autoInstall: Bool {
        get { defaults.object(forKey: "updateAutoInstall") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "updateAutoInstall") }
    }

    private(set) var lastCheck: Date? {
        get { defaults.object(forKey: "updateLastCheck") as? Date }
        set { defaults.set(newValue, forKey: "updateLastCheck") }
    }

    // MARK: Schedule

    /// No fixed clock time (the Mac may be asleep then): once an hour we look whether
    /// the last check is a day old. A downloaded update is installed only when no
    /// phone is viewing, so the app never restarts under someone's eyes.
    func start() {
        let timer = Timer(timeInterval: 3600, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        // Not right at login: let the network come up first.
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) { [weak self] in self?.tick() }
    }

    private func tick() {
        installIfReady()
        guard checkDaily, !busy, staged == nil else { return }
        if let last = lastCheck, Date().timeIntervalSince(last) < 23 * 3600 { return }
        check { [weak self] result in
            guard let self = self, case .success(let update?) = result,
                  self.autoInstall, Updater.publicKey != nil else { return }
            self.download(update) { [weak self] _ in self?.installIfReady() }
        }
    }

    /// Installs a staged update if automatic installs are on and nobody is viewing.
    func installIfReady() {
        guard staged != nil, autoInstall, isIdle() else { return }
        try? installStaged()
    }

    // MARK: Check

    func check(_ completion: @escaping (Result<AvailableUpdate?, Error>) -> Void) {
        guard let feed = URL(string: feedURL), ["https", "http"].contains(feed.scheme?.lowercased() ?? "") else {
            completion(.failure(UpdateError.badFeed("not an http(s) URL: \(feedURL)")))
            return
        }
        busy = true
        var request = URLRequest(url: feed, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 15)
        request.setValue("ScreenPeek/\(Updater.currentVersion)", forHTTPHeaderField: "User-Agent")

        session.dataTask(with: request) { data, response, error in
            let result = Result { () throws -> AvailableUpdate? in
                if let error = error { throw error }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard status == 200, let data = data else { throw UpdateError.badFeed("HTTP \(status)") }
                let manifest: UpdateManifest
                do { manifest = try JSONDecoder().decode(UpdateManifest.self, from: data) }
                catch { throw UpdateError.badFeed("not a valid update feed") }

                guard Updater.isNewer(manifest.version, than: Updater.currentVersion) else { return nil }
                if let minimum = manifest.minimumSystemVersion,
                   !ProcessInfo.processInfo.isOperatingSystemAtLeast(Updater.osVersion(minimum)) {
                    return nil   // newer, but not for this macOS
                }
                guard let download = URL(string: manifest.url, relativeTo: feed)?.absoluteURL else {
                    throw UpdateError.badFeed("bad download URL")
                }
                return AvailableUpdate(manifest: manifest, downloadURL: download)
            }
            DispatchQueue.main.async {
                self.busy = false
                switch result {
                case .success(let update):
                    self.available = update
                    self.lastError = nil
                    self.lastCheck = Date()
                case .failure(let error):
                    self.lastError = error.localizedDescription
                    self.lastCheck = Date().addingTimeInterval(-20 * 3600)   // retry in ~3 h
                }
                completion(result)
            }
        }.resume()
    }

    // MARK: Download & verify

    func download(_ update: AvailableUpdate, completion: @escaping (Result<Void, Error>) -> Void) {
        guard Updater.publicKey != nil else { completion(.failure(UpdateError.noKey)); return }
        busy = true
        session.downloadTask(with: update.downloadURL) { file, response, error in
            // `file` is deleted when this handler returns, so verify and unpack right here.
            let result = Result { () throws -> URL in
                if let error = error { throw error }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard status == 200, let file = file else { throw UpdateError.badPackage("download failed (HTTP \(status))") }
                return try Updater.verifyAndUnpack(file, update)
            }
            DispatchQueue.main.async {
                self.busy = false
                switch result {
                case .success(let app):
                    self.staged = (update, app)
                    completion(.success(()))
                case .failure(let error):
                    self.lastError = error.localizedDescription
                    completion(.failure(error))
                }
            }
        }.resume()
    }

    private static func verifyAndUnpack(_ zip: URL, _ update: AvailableUpdate) throws -> URL {
        let data = try Data(contentsOf: zip)
        guard let key = publicKey else { throw UpdateError.noKey }
        guard let base64 = update.manifest.signature, let signature = Data(base64Encoded: base64) else {
            throw UpdateError.notSigned
        }
        guard key.isValidSignature(signature, for: data) else { throw UpdateError.badSignature }

        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.local.screenpeek/update", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try run("/usr/bin/ditto", ["-x", "-k", zip.path, dir.path])

        guard let app = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
                .first(where: { $0.pathExtension == "app" }) else {
            throw UpdateError.badPackage("no app inside the zip")
        }
        // Read the plist directly: Bundle(url:) caches by path and could return a stale one.
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        guard info?["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier else {
            throw UpdateError.badPackage("it is a different app")
        }
        guard let version = info?["CFBundleShortVersionString"] as? String,
              isNewer(version, than: currentVersion) else {
            throw UpdateError.badPackage("it is not newer than \(currentVersion)")
        }
        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])
        return app
    }

    // MARK: Install

    /// Swaps the app bundle in place and relaunches. A detached shell waits for this
    /// process to exit, moves the new bundle over the old one (rolling back if the
    /// move fails) and opens it.
    func installStaged() throws {
        guard let staged = staged else { return }
        let dest = Bundle.main.bundleURL
        let parent = dest.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parent.path),
              FileManager.default.isWritableFile(atPath: dest.path) else {
            throw UpdateError.notWritable(parent.path)
        }
        let script = """
            while kill -0 "$1" 2>/dev/null; do sleep 0.2; done
            rm -rf "$3.old"
            if mv "$3" "$3.old"; then
                if mv "$2" "$3"; then rm -rf "$3.old"; else mv "$3.old" "$3"; fi
            fi
            xattr -cr "$3" 2>/dev/null
            open "$3"
            """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, "screenpeek-update", String(getpid()), staged.app.path, dest.path]
        try process.run()
        NSApp.terminate(nil)
    }

    // MARK: Helpers

    static func isNewer(_ a: String, than b: String) -> Bool {
        let x = numbers(a), y = numbers(b)
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    private static func numbers(_ version: String) -> [Int] {
        version.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
    }

    private static func osVersion(_ string: String) -> OperatingSystemVersion {
        let n = numbers(string)
        return OperatingSystemVersion(majorVersion: n.first ?? 0,
                                      minorVersion: n.count > 1 ? n[1] : 0,
                                      patchVersion: n.count > 2 ? n[2] : 0)
    }

    private static func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw UpdateError.badPackage("\((tool as NSString).lastPathComponent) failed")
        }
    }
}

/// Accessory view for the "Update Source…" alert: presets + a free-form URL.
final class UpdateSourcePicker: NSObject {
    let view = NSView(frame: NSRect(x: 0, y: 0, width: 380, height: 58))
    private let popup = NSPopUpButton(frame: NSRect(x: 0, y: 32, width: 380, height: 26))
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 380, height: 24))
    private let sources = Updater.sources

    init(current: String) {
        super.init()
        popup.addItems(withTitles: sources.map { $0.title } + ["Custom URL"])
        popup.selectItem(at: sources.firstIndex { $0.url == current } ?? sources.count)
        popup.target = self
        popup.action = #selector(choose)
        field.stringValue = current
        field.placeholderString = "https://example.com/screenpeek/latest-mac.json"
        view.addSubview(popup)
        view.addSubview(field)
    }

    @objc private func choose() {
        let index = popup.indexOfSelectedItem
        if sources.indices.contains(index) {
            field.stringValue = sources[index].url
        } else {
            field.window?.makeFirstResponder(field)
        }
    }
}
