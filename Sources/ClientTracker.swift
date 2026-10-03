import Foundation

/// Which phones are looking right now, by IP. A viewer re-polls at least every
/// 25 s (StreamHub.pollTimeout), so a device that hasn't been heard from for
/// `timeout` has closed the page or turned its screen off.
final class ClientTracker {
    struct Client {
        let address: String
        let since: Date
        var lastSeen: Date
    }

    static let timeout: TimeInterval = StreamHub.pollTimeout + 10
    private static let namesKey = "deviceNames"

    /// Called on the main queue when the set of connected devices changes.
    var onChange: (([Client]) -> Void)?

    private let lock = NSLock()
    private var clients: [String: Client] = [:]
    private var pruneTimer: Timer?

    init() {
        pruneTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            self?.prune()
        }
    }

    /// Any thread: an authorized request just came in from `address`.
    func touch(_ address: String) {
        let now = Date()
        lock.lock()
        let isNew = clients[address] == nil
        if isNew {
            clients[address] = Client(address: address, since: now, lastSeen: now)
        } else {
            clients[address]?.lastSeen = now
        }
        lock.unlock()
        if isNew { notify() }
    }

    /// Connected devices, oldest connection first.
    var connected: [Client] {
        lock.lock()
        defer { lock.unlock() }
        return clients.values.sorted { $0.since < $1.since }
    }

    private func prune() {
        let cutoff = Date().addingTimeInterval(-ClientTracker.timeout)
        lock.lock()
        let before = clients.count
        clients = clients.filter { $0.value.lastSeen >= cutoff }
        let changed = clients.count != before
        lock.unlock()
        if changed { notify() }
    }

    private func notify() {
        DispatchQueue.main.async {
            self.onChange?(self.connected)
        }
    }

    // MARK: Names (remembered per IP)

    static func name(for address: String) -> String? {
        (UserDefaults.standard.dictionary(forKey: namesKey) as? [String: String])?[address]
    }

    static func setName(_ name: String?, for address: String) {
        var names = UserDefaults.standard.dictionary(forKey: namesKey) as? [String: String] ?? [:]
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        names[address] = trimmed.isEmpty ? nil : trimmed
        UserDefaults.standard.set(names, forKey: namesKey)
    }

    /// "Kitchen phone (192.168.1.23)" or just the IP.
    static func label(for address: String) -> String {
        name(for: address).map { "\($0) (\(address))" } ?? address
    }
}
