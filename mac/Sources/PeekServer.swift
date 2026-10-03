import Cocoa
import Security
import ScreenCaptureKit

/// Routes for the phone: the viewer page, display/window lists, frames, Space switching.
final class PeekServer {
    private let hub: StreamHub
    private let clients: ClientTracker
    private lazy var http = HTTPServer { [weak self] request, respond in
        guard let self = self else { return }
        self.handle(request, respond)
    }

    init(hub: StreamHub, clients: ClientTracker) {
        self.hub = hub
        self.clients = clients
    }

    func start(port: UInt16, onState: @escaping (String?) -> Void) {
        http.start(port: port, onState: onState)
    }

    private func handle(_ request: HTTPRequest, _ respond: @escaping (HTTPResponse) -> Void) {
        guard request.method == "GET" else {
            respond(.text(405, "Method Not Allowed"))
            return
        }
        let token = AccessToken.current
        let queryToken = request.query["t"]
        guard queryToken == token || request.cookie("t") == token else {
            respond(.text(401, "This link is not valid (any more). Open the link or scan the QR code "
                             + "from the ScreenPeek menu on your Mac."))
            return
        }
        clients.touch(request.remoteAddress)

        switch request.path {
        case "/":
            var response = HTTPResponse(status: 200, headers: [
                "Content-Type": "text/html; charset=utf-8",
                "Cache-Control": "no-store",
            ], body: PeekServer.indexHTML)
            if queryToken == token {
                response.headers["Set-Cookie"] = "t=\(token); Path=/; Max-Age=31536000; HttpOnly; SameSite=Strict"
            }
            respond(response)

        case "/api/sources":
            DispatchQueue.main.async {
                let sources = Sources(displays: Displays.list(), spaceSwitching: SpaceSwitcher.enabled)
                respond(PeekServer.json(sources))
            }

        case "/api/windows":
            Windows.list { respond(PeekServer.json($0)) }

        case "/api/frame":
            frame(request, respond)

        case "/api/space":
            DispatchQueue.main.async {
                switch SpaceSwitcher.go(request.query["to"] ?? "") {
                case nil:
                    respond(.text(200, "ok"))
                case .disabled?:
                    respond(.text(403, "Space switching is off. Turn on “Allow Switching Spaces from Phone” in the ScreenPeek menu on the Mac."))
                case .untrusted?:
                    respond(.text(503, "ScreenPeek needs the Accessibility permission on the Mac to switch Spaces."))
                case .badTarget?:
                    respond(.text(400, "Bad Space"))
                }
            }

        default:
            respond(.text(404, "Not Found"))
        }
    }

    private func frame(_ request: HTTPRequest, _ respond: @escaping (HTTPResponse) -> Void) {
        guard CGPreflightScreenCaptureAccess() else {
            respond(.text(503, "ScreenPeek has no Screen Recording permission on the Mac yet."))
            return
        }
        let q = request.query
        let int = { (name: String) in q[name].flatMap { Int($0) } }
        let source: CaptureSource
        if let window = q["win"].flatMap({ UInt32($0) }) {
            source = .window(window)
        } else {
            source = .display(q["d"].flatMap { UInt32($0) } ?? CGMainDisplayID())
        }
        var crop: CGRect?
        if let x = int("x"), let y = int("y"), let w = int("w"), let h = int("h"), w > 0, h > 0 {
            crop = CGRect(x: x, y: y, width: w, height: h)
        }
        let frameRequest = FrameRequest(
            after: int("after") ?? -1,
            crop: crop,
            outputWidth: min(max(int("ow") ?? 1280, 16), q["fmt"] == "png" ? 8192 : 4096),
            quality: min(max(q["q"].flatMap { Double($0) } ?? 0.6, 0.2), 0.95),
            png: q["fmt"] == "png")

        hub.frame(source, frameRequest) { result in
            switch result {
            case .frame(let frame):
                let r = frame.rect
                let age = Int(Date().timeIntervalSince(frame.captured) * 1000)
                respond(HTTPResponse(status: 200, headers: [
                    "Content-Type": frameRequest.png ? "image/png" : "image/jpeg",
                    "Cache-Control": "no-store",
                    "X-Seq": String(frame.seq),
                    "X-Age-Ms": String(age),
                    "X-Rect": "\(Int(r.minX)),\(Int(r.minY)),\(Int(r.width)),\(Int(r.height))",
                    "X-Source-Size": "\(Int(frame.sourceSize.width)),\(Int(frame.sourceSize.height))",
                ], body: frame.image))
            case .timeout:
                respond(HTTPResponse(status: 204, headers: ["Cache-Control": "no-store"]))
            case .failed(let message):
                respond(.text(503, "Capture failed: \(message)"))
            }
        }
    }

    private static func json<T: Encodable>(_ value: T) -> HTTPResponse {
        HTTPResponse(status: 200, headers: [
            "Content-Type": "application/json",
            "Cache-Control": "no-store",
        ], body: (try? JSONEncoder().encode(value)) ?? Data("null".utf8))
    }

    private static let indexHTML: Data = {
        guard let url = Bundle.main.url(forResource: "index", withExtension: "html"),
              let data = try? Data(contentsOf: url) else {
            return Data("<h1>index.html missing from the app bundle</h1>".utf8)
        }
        return data
    }()
}

/// The secret in the phone's link. Regenerating it locks out every phone.
enum AccessToken {
    private static let key = "accessToken"

    static var current: String {
        if let token = UserDefaults.standard.string(forKey: key), !token.isEmpty { return token }
        return regenerate()
    }

    @discardableResult
    static func regenerate() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let token = bytes.map { String(format: "%02x", $0) }.joined()
        UserDefaults.standard.set(token, forKey: key)
        return token
    }
}

struct Sources: Encodable {
    let displays: [DisplayInfo]
    let spaceSwitching: Bool
}

struct DisplayInfo: Encodable {
    let id: UInt32
    let name: String
    let width: Int    // pixels
    let height: Int
    let main: Bool
    // Position in the macOS display arrangement (points, global coordinates), so the
    // phone can show several displays side by side the way they are set up.
    let x: Int
    let y: Int
    let pointWidth: Int
    let pointHeight: Int
}

enum Displays {
    /// Main thread only (NSScreen).
    static func list() -> [DisplayInfo] {
        NSScreen.screens.compactMap { screen in
            let key = NSDeviceDescriptionKey("NSScreenNumber")
            guard let number = screen.deviceDescription[key] as? NSNumber else { return nil }
            let id = CGDirectDisplayID(number.uint32Value)
            let mode = CGDisplayCopyDisplayMode(id)
            let bounds = CGDisplayBounds(id)
            return DisplayInfo(
                id: id,
                name: screen.localizedName,
                width: mode?.pixelWidth ?? Int(screen.frame.width * screen.backingScaleFactor),
                height: mode?.pixelHeight ?? Int(screen.frame.height * screen.backingScaleFactor),
                main: CGDisplayIsMain(id) != 0,
                x: Int(bounds.minX), y: Int(bounds.minY),
                pointWidth: Int(bounds.width), pointHeight: Int(bounds.height))
        }
    }
}

struct WindowInfo: Encodable {
    let id: UInt32
    let app: String
    let title: String
    let width: Int    // pixels (estimated; the frame header has the real size)
    let height: Int
    let onScreen: Bool   // false: minimized, hidden, or on another Space
}

enum Windows {
    /// System chrome that has normal-looking windows but nothing to watch.
    private static let ignoredApps: Set<String> = [
        "com.apple.dock", "com.apple.controlcenter", "com.apple.WindowManager",
        "com.apple.notificationcenterui", "com.apple.Spotlight", "com.apple.systemuiserver",
    ]

    static func list(_ completion: @escaping ([WindowInfo]) -> Void) {
        SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: false) { content, _ in
            let own = Bundle.main.bundleIdentifier
            let scale = CGDisplayCopyDisplayMode(CGMainDisplayID())
                .map { CGFloat($0.pixelWidth) / CGFloat(max(1, $0.width)) } ?? 1
            let windows: [WindowInfo] = (content?.windows ?? []).compactMap { window in
                guard window.windowLayer == 0,
                      window.frame.width >= 120, window.frame.height >= 80,
                      let app = window.owningApplication,
                      app.bundleIdentifier != own,
                      !ignoredApps.contains(app.bundleIdentifier) else { return nil }
                let title = window.title ?? ""
                // Untitled off-screen windows are mostly invisible helpers.
                if title.isEmpty && !window.isOnScreen { return nil }
                return WindowInfo(id: window.windowID, app: app.applicationName, title: title,
                                  width: Int(window.frame.width * scale),
                                  height: Int(window.frame.height * scale),
                                  onScreen: window.isOnScreen)
            }
            completion(windows.sorted {
                ($0.app.lowercased(), $0.title.lowercased()) < ($1.app.lowercased(), $1.title.lowercased())
            })
        }
    }
}

enum LocalAddresses {
    /// IPv4 addresses of active, non-loopback interfaces, Wi-Fi/Ethernet first.
    static func ipv4() -> [String] {
        var result: [(name: String, address: String)] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }

        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(ptr.pointee.ifa_flags)
            guard let addr = ptr.pointee.ifa_addr,
                  addr.pointee.sa_family == UInt8(AF_INET),
                  flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let address = String(cString: host)
            if address.hasPrefix("169.254.") { continue }   // link-local, unreachable
            result.append((String(cString: ptr.pointee.ifa_name), address))
        }
        return result
            .sorted { ($0.name.hasPrefix("en") ? 0 : 1, $0.name) < ($1.name.hasPrefix("en") ? 0 : 1, $1.name) }
            .map { $0.address }
    }
}
