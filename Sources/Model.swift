import AppKit
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

struct VPN: Hashable { let name: String; let address: String }

enum Net {
    /// Tunnel interfaces that are up and have an IPv4 address. macOS's own idle tunnels have none.
    static func vpns() -> [VPN] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return [] }
        defer { freeifaddrs(head) }
        return sequence(first: head, next: { $0?.pointee.ifa_next }).compactMap { p in
            guard let i = p?.pointee, let sa = i.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET), i.ifa_flags & UInt32(IFF_UP) != 0 else { return nil }
            let name = String(cString: i.ifa_name)
            guard ["utun", "ppp", "ipsec", "tun", "tap"].contains(where: name.hasPrefix) else { return nil }
            return VPN(name: name, address: text(sa))
        }
    }

    /// The local address this Mac would use to reach the internet. Sends nothing.
    static func outgoingAddress() -> String? {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var a = sockaddr_in()
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); a.sin_family = sa_family_t(AF_INET); a.sin_port = UInt16(443).bigEndian
        inet_pton(AF_INET, "1.1.1.1", &a.sin_addr)
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        return withUnsafeMutablePointer(to: &a) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                connect(fd, sa, size) == 0 && getsockname(fd, sa, &size) == 0 ? text(sa) : nil
            }
        }
    }

    private static func text(_ sa: UnsafeMutablePointer<sockaddr>) -> String {
        var buf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        getnameinfo(sa, socklen_t(sa.pointee.sa_len), &buf, socklen_t(buf.count), nil, 0, NI_NUMERICHOST)
        return String(cString: buf)
    }
}

/// Follows redirects only to https.
final class HTTPSOnly: NSObject, URLSessionTaskDelegate {
    func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest: URLRequest) async -> URLRequest? {
        newRequest.url?.scheme?.lowercased() == "https" ? newRequest : nil
    }
}

struct Oops: LocalizedError { let errorDescription: String? }

@MainActor final class Model: ObservableObject {
    enum Lock { case off, on, dropped }
    static let maxTorrent = 10_000_000

    @Published var items: [PBItem] = []
    @Published var reviews: [PBReview] = []
    @Published var removing: PBItem?
    @Published var link = "" { didSet { if link != oldValue { error = nil } } }
    @Published var error: String?
    @Published var busy = false
    @Published var settings = false
    @Published var vpns: [VPN] = []
    @Published private(set) var lock = Lock.off

    @AppStorage("look") var look = "Auto" { didSet { applyLook() } }
    @AppStorage("notify") var notify = true
    @AppStorage("down") var down = 0.0 { didSet { applyLimits() } }  // MB/s
    @AppStorage("up") var up = 200 { didSet { applyLimits() } }  // KB/s
    @AppStorage("vpn") var vpn = "" { didSet { network() } }
    @AppStorage("folder") var folder = ""

    private let engine: PBEngine
    private var timer: Timer?
    private var applied: (Bool, String)?
    private var activity: NSObjectProtocol?

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        Self.openFolders()
        engine = PBEngine(stateDirectory: support.appendingPathComponent("Pullbox").path)
        applyLimits()
        tick()
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    // MARK: Engine

    private func tick() {
        let p = engine.poll()
        items = p.items.sorted { ($0.state == .done ? 1 : 0, $0.name, $0.key) < ($1.state == .done ? 1 : 0, $1.name, $1.key) }
        reviews += p.reviews
        if let text = p.problems.first { error = text }
        if p.finished > 0 { announce() }
        // Keeps macOS from napping the app, which would delay the VPN check.
        network()
        if active, activity == nil { activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Downloading") }
        if !active, let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
    }

    private var active: Bool { items.contains { ![.done, .paused, .failed].contains($0.state) } }

    /// Online only while something is downloading and the chosen VPN is up.
    private func network() {
        let now = Net.vpns()
        if now != vpns { vpns = now }
        let state: Lock = vpn.isEmpty ? .off : now.contains { $0.name == vpn } ? .on : .dropped
        if state != lock { lock = state }
        let on = active && state != .dropped
        if applied == nil || applied! != (on, vpn) {
            applied = (on, vpn)
            engine.setAllowed(on, interface: vpn.isEmpty ? nil : vpn)
        }
    }

    private func applyLimits() {
        engine.setDownloadLimit(Int32(min(max(down, 0), 2000) * 1_000_000), uploadLimit: Int32(min(max(up, 1), 2_000_000) * 1000))
    }

    func shutdown() { timer?.invalidate(); engine.shutdown() }
    func pause(_ i: PBItem) { engine.pause(i.key); tick() }
    func resume(_ i: PBItem) { engine.resume(i.key); tick() }

    // MARK: Adding

    func fetch() {
        let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        error = nil
        if text.lowercased().hasPrefix("magnet:") {
            attempt { try engine.addMagnet(text); link = "" }
        } else if let url = URL(string: text), url.scheme?.lowercased() == "https", url.host != nil {
            busy = true
            Task {
                defer { busy = false }
                do { try review(await download(url)); link = "" } catch { self.error = error.localizedDescription }
            }
        } else if text.lowercased().hasPrefix("http:") {
            error = "That link is not encrypted. Use an https link or a magnet link."
        } else {
            error = "That is not a magnet or torrent link. Check it and paste it again."
        }
    }

    // shortcut: the VPN is checked before this small request, not during it; bind it with Network.framework if that gap matters.
    private func download(_ url: URL) async throws -> Data {
        if !vpn.isEmpty {
            guard let v = Net.vpns().first(where: { $0.name == vpn }), Net.outgoingAddress() == v.address else {
                throw Oops(errorDescription: "Web links would not go through your VPN right now. Reconnect it, or use a magnet link.")
            }
        }
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil; c.urlCache = nil; c.urlCredentialStorage = nil
        c.httpAdditionalHeaders = ["User-Agent": "Mozilla/5.0"]
        c.timeoutIntervalForRequest = 20; c.timeoutIntervalForResource = 60
        c.tlsMinimumSupportedProtocolVersion = .TLSv12
        let session = URLSession(configuration: c)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(from: url, delegate: HTTPSOnly())
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Oops(errorDescription: "That site did not return a torrent file.") }
        var data = Data()
        for try await b in bytes {
            data.append(b)
            if data.count > Self.maxTorrent { throw Oops(errorDescription: "That file is too big to be a torrent file.") }
        }
        return data
    }

    func openPanel() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [UTType(filenameExtension: "torrent") ?? .data]
        p.allowsMultipleSelection = true
        if p.runModal() == .OK { p.urls.forEach(open) }
    }

    /// Files, and links sent by other apps. A link is only filled in, so a web page cannot start network traffic.
    func open(_ url: URL) {
        settings = false
        guard url.isFileURL else { link = url.absoluteString; return }
        attempt {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= Self.maxTorrent else { throw Oops(errorDescription: "That file is too big to be a torrent file.") }
            try review(Data(contentsOf: url))
        }
    }

    private func review(_ data: Data) throws { reviews.append(try engine.reviewTorrent(data)) }

    func start(_ r: PBReview, _ wanted: IndexSet) {
        if folder.isEmpty || !FileManager.default.isWritableFile(atPath: folder) { guard chooseFolder() else { return } }
        attempt {
            try engine.start(r, files: wanted, folder: folder)
            reviews.removeAll { $0.key == r.key }
            if notify { UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in } }
        }
        tick()
    }

    func discard(_ r: PBReview) { engine.discard(r); reviews.removeAll { $0.key == r.key }; error = nil }

    private func attempt(_ work: () throws -> Void) {
        do { error = nil; try work() } catch { self.error = error.localizedDescription }
    }

    // MARK: Files

    @discardableResult func chooseFolder() -> Bool {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.prompt = "Save here"
        p.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first?.resolvingSymlinksInPath()
        p.message = "Choose where downloads go. Pullbox can only reach the folder you pick."
        guard p.runModal() == .OK, let url = p.url else { return false }
        do {
            var saved = UserDefaults.standard.dictionary(forKey: "bookmarks") ?? [:]
            saved[url.path] = try url.bookmarkData(options: .withSecurityScope)
            UserDefaults.standard.set(saved, forKey: "bookmarks")
            folder = url.path
            return true
        } catch { self.error = "Pullbox could not keep access to that folder. Choose another."; return false }
    }

    private static func openFolders() {
        for case let data as Data in (UserDefaults.standard.dictionary(forKey: "bookmarks") ?? [:]).values {
            var stale = false
            _ = try? URL(resolvingBookmarkData: data, options: .withSecurityScope, bookmarkDataIsStale: &stale).startAccessingSecurityScopedResource()
        }
    }

    var freeSpace: Int64? {
        try? URL(fileURLWithPath: folder).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
    }

    func reveal(_ i: PBItem) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: i.path)]) }

    func remove(_ i: PBItem, trash: Bool) {
        engine.remove(i.key)
        removing = nil
        if trash, FileManager.default.fileExists(atPath: i.path) {
            attempt { try FileManager.default.trashItem(at: URL(fileURLWithPath: i.path), resultingItemURL: nil) }
        }
        tick()
    }

    // MARK: Looks

    func applyLook() { NSApp?.appearance = look == "Auto" ? nil : NSAppearance(named: look == "Night" ? .darkAqua : .aqua) }

    private func announce() {
        guard notify else { return }
        let c = UNMutableNotificationContent()
        c.title = "Download finished"
        c.body = "Open Pullbox to see it."  // no file name: notifications show on the lock screen
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }
}
