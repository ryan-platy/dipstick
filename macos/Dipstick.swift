// Dipstick: macOS menu bar app + optional desktop widget.
// Shows the same plan-usage numbers as /usage in Claude Code.
// Reads the OAuth login Claude Code saved on this Mac (Keychain item
// "Claude Code-credentials", or ~/.claude/.credentials.json). Read-only.

import AppKit
import Combine
import ServiceManagement
import SwiftUI

let usageURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!
let profileURL = URL(string: "https://api.anthropic.com/api/oauth/profile")!
let pollSeconds: TimeInterval = 300
let baseWidth: CGFloat = 300

// MARK: - Colors

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xff) / 255, green: Double((hex >> 8) & 0xff) / 255,
                  blue: Double(hex & 0xff) / 255)
    }
}

enum Palette {
    static let bg = Color(hex: 0x16161a), fg = Color(hex: 0xe8e6e3), dim = Color(hex: 0x8a8a93)
    static let track = Color(hex: 0x2c2c34)
    static let normal = Color(hex: 0xd97757), warning = Color(hex: 0xe0a43a), critical = Color(hex: 0xe0524a)
}

// MARK: - Parsing helpers

func num(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }

func parseDate(_ v: Any?) -> Date? {
    guard let s = v as? String else { return nil }
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let d = f.date(from: s) { return d }
    f.formatOptions = [.withInternetDateTime]
    return f.date(from: s)
}

let dayTime: DateFormatter = {
    let f = DateFormatter()
    f.setLocalizedDateFormatFromTemplate("EEE jmm")  // follows the system 12/24-hour setting
    return f
}()

let dateTime: DateFormatter = {
    let f = DateFormatter()
    f.setLocalizedDateFormatFromTemplate("EEE MMM d jmm")
    return f
}()

let clock: DateFormatter = {
    let f = DateFormatter()
    f.setLocalizedDateFormatFromTemplate("jmm")
    return f
}()

func resetText(_ d: Date?) -> String {
    guard let d = d else { return "" }
    let secs = Int(d.timeIntervalSinceNow)
    if secs <= 0 { return "resetting" }
    let days = secs / 86400, h = (secs % 86400) / 3600, m = (secs % 3600) / 60
    let span = days > 0 ? "\(days)d \(h)h" : (h > 0 ? "\(h)h \(m)m" : "\(m)m")
    return "resets in \(span) · \(dayTime.string(from: d))"
}

// MARK: - Usage model

struct LimitRow: Identifiable {
    let id: String, label: String, pct: Double, severity: String?, resetsAt: Date?, active: Bool
}

struct Usage {
    let raw: [String: Any]

    var meter: [String: Any] { raw["meter"] as? [String: Any] ?? [:] }
    var hasSession: Bool { raw["five_hour"] is [String: Any] }

    var limits: [LimitRow] {
        var rows: [LimitRow] = []
        let fh = raw["five_hour"] as? [String: Any]
        if let fh = fh {
            rows.append(LimitRow(id: "session", label: "Current session",
                                 pct: num(fh["utilization_precise"]) ?? num(fh["utilization"]) ?? 0,
                                 severity: nil, resetsAt: parseDate(fh["resets_at"]), active: true))
        }
        for (i, l) in ((raw["limits"] as? [[String: Any]]) ?? []).enumerated() {
            let kind = l["kind"] as? String ?? ""
            let label: String
            if kind.hasPrefix("session") || kind.hasPrefix("five_hour") {
                if fh != nil { continue }
                label = "Current session"
            } else if kind == "weekly_all" {
                label = "Weekly · all models"
            } else {
                let sc = l["scope"] as? [String: Any]
                let name = ((sc?["model"] as? [String: Any])?["display_name"] as? String)
                    ?? ((sc?["surface"] as? [String: Any])?["display_name"] as? String)
                    ?? (l["scope_key"] as? String) ?? kind
                label = (l["group"] as? String) == "weekly" ? "Weekly · \(name) only" : name
            }
            rows.append(LimitRow(id: "l\(i)", label: label,
                                 pct: num(l["percent_precise"]) ?? num(l["percent"]) ?? 0,
                                 severity: l["severity"] as? String, resetsAt: parseDate(l["resets_at"]),
                                 active: (l["is_active"] as? Bool) ?? true))
        }
        if rows.isEmpty, let sd = raw["seven_day"] as? [String: Any] {
            rows.append(LimitRow(id: "wk", label: "Weekly · all models", pct: num(sd["utilization"]) ?? 0,
                                 severity: nil, resetsAt: parseDate(sd["resets_at"]), active: true))
        }
        return rows
    }

    var products: [(name: String, pct: Int)] {
        let rows = (raw["seven_day_breakdown"] as? [String: Any])?["rows"] as? [[String: Any]] ?? []
        return rows.map { (($0["display_name"] as? String) ?? ($0["key"] as? String ?? "?"),
                           Int(num($0["percent_of_limit"]) ?? 0)) }
    }

    var windowStart: Date? { parseDate((raw["seven_day_breakdown"] as? [String: Any])?["window_started_at"]) }

    var extra: (on: Bool, text: String, pct: Double?, severity: String?) {
        let sp = raw["spend"] as? [String: Any] ?? [:]
        let ex = raw["extra_usage"] as? [String: Any] ?? [:]
        let on = (sp["enabled"] as? Bool ?? false) || (ex["is_enabled"] as? Bool ?? false)
        guard on else { return (false, "Off", nil, nil) }
        func money(_ m: Any?) -> Double? {
            guard let m = m as? [String: Any], let minor = num(m["amount_minor"]) else { return nil }
            return minor / pow(10, num(m["exponent"]) ?? 2)
        }
        var text = String(format: "$%.2f spent", money(sp["used"]) ?? 0)
        if let lim = money(sp["limit"]) { text += String(format: " of $%.2f", lim) }
        return (true, text, num(sp["percent"]), sp["severity"] as? String)
    }

    func color(_ pct: Double, _ severity: String?) -> Color {
        if severity == "critical" || pct >= (num(meter["critical"]) ?? 90) { return Palette.critical }
        if severity == "warning" || pct >= (num(meter["warning"]) ?? 75) { return Palette.warning }
        return Palette.normal
    }

    /// Highest active limit, for the menu bar.
    var headline: LimitRow? { limits.filter { $0.active }.max { $0.pct < $1.pct } }
}

// MARK: - Credentials and network

enum UsageError: LocalizedError {
    case noLogin, expired, http(Int), bad
    static let unreachable = "Can't reach Claude. Trying again soon."
    var errorDescription: String? {
        switch self {
        case .noLogin: return "Sign in to Claude Code first."
        case .expired: return "Open Claude Code to sign in again."
        case .http(let c) where c == 401 || c == 403: return "Open Claude Code to sign in again."
        case .http, .bad: return UsageError.unreachable
        }
    }
    /// True when the saved login no longer works (expired, or rejected by the API).
    var isAuth: Bool {
        switch self {
        case .expired: return true
        case .http(let c): return c == 401 || c == 403
        default: return false
        }
    }
    var dropsLogin: Bool {
        if case .noLogin = self { return true }
        return isAuth
    }
}

/// A Claude Code login read once from the Keychain (or file) and kept in memory.
struct Login {
    let token: String
    let oauth: [String: Any]
    let expiresAt: Double?  // milliseconds since 1970
    var valid: Bool { expiresAt.map { $0 / 1000 > Date().timeIntervalSince1970 } ?? true }
}

enum Credentials {
    static func oauth() throws -> [String: Any] {
        func parse(_ d: Data) -> [String: Any]? {
            ((try? JSONSerialization.jsonObject(with: d)) as? [String: Any])?["claudeAiOauth"] as? [String: Any]
        }
        // Claude Code on macOS keeps its login in the Keychain. macOS asks once for permission
        // ("Always Allow"); /usr/bin/security is the requester, so the grant survives rebuilds.
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        p.arguments = ["find-generic-password", "-s", "Claude Code-credentials", "-w"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        if (try? p.run()) != nil {
            let d = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            if p.terminationStatus == 0, let o = parse(d) { return o }
        }
        // Fallback: the file Claude Code uses on Linux/Windows (or with CLAUDE_CONFIG_DIR).
        let env = ProcessInfo.processInfo.environment
        let dir = env["CLAUDE_CONFIG_DIR"].map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude")
        if let d = try? Data(contentsOf: dir.appendingPathComponent(".credentials.json")), let o = parse(d) {
            return o
        }
        throw UsageError.noLogin
    }

    static func login() throws -> Login {
        let o = try oauth()
        guard let t = o["accessToken"] as? String else { throw UsageError.noLogin }
        let l = Login(token: t, oauth: o, expiresAt: num(o["expiresAt"]))
        if !l.valid { throw UsageError.expired }
        return l
    }
}

func getJSON(_ url: URL, token: String) async throws -> [String: Any] {
    var r = URLRequest(url: url, timeoutInterval: 20)
    r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    r.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
    r.setValue("dipstick", forHTTPHeaderField: "User-Agent")
    let (d, resp) = try await URLSession.shared.data(for: r)
    if let h = resp as? HTTPURLResponse, h.statusCode != 200 { throw UsageError.http(h.statusCode) }
    guard let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { throw UsageError.bad }
    return o
}

func multiplier(_ tier: String) -> String? { ["20x", "5x"].first { tier.contains($0) } }

// MARK: - Store

final class Store: ObservableObject, @unchecked Sendable {
    @Published var usage: Usage?
    @Published var plan = ""
    @Published var error: String?
    @Published var updated: Date?
    private var backoff = pollSeconds
    private var planCheckedAt = Date.distantPast
    private var timer: Timer?
    private let cacheURL: URL
    /// Login kept in memory (main thread only) so the Keychain is read once, not every poll.
    /// Dropped when it expires or the API rejects it.
    private var login: Login?
    private var wakeObserver: NSObjectProtocol?

    init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Dipstick", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        cacheURL = dir.appendingPathComponent("cache.json")
        if let d = try? Data(contentsOf: cacheURL),
           let c = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
           let raw = c["data"] as? [String: Any], let t = num(c["t"]) {
            usage = Usage(raw: raw)
            updated = Date(timeIntervalSince1970: t)
            plan = c["plan"] as? String ?? ""
        }
    }

    func start() {
        let age = updated.map { Date().timeIntervalSince($0) } ?? pollSeconds
        schedule(max(1, pollSeconds - age))
        // After sleep the timer can be far behind; catch up unless backing off after a 429.
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self = self, self.backoff == pollSeconds else { return }
            let age = self.updated.map { Date().timeIntervalSince($0) } ?? .infinity
            if age > pollSeconds { self.refresh() }
        }
    }

    private func schedule(_ s: TimeInterval) {
        timer?.invalidate()
        let t = Timer(timeInterval: s, repeats: false) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(t, forMode: .common)  // keeps firing while a menu or popover is tracking
        timer = t
    }

    private var inFlight = false
    /// DIPSTICK_OFFLINE=1: show the cache only (no Keychain read, no network). For testing layout.
    let offline = ProcessInfo.processInfo.environment["DIPSTICK_OFFLINE"] == "1"

    func refresh() {
        guard !inFlight, !offline else { return }
        inFlight = true
        let planDue = Date().timeIntervalSince(planCheckedAt) > 3600
        let cached = login?.valid == true ? login : nil
        Task.detached { [weak self] in
            guard let self = self else { return }
            do {
                var login = try cached ?? Credentials.login()
                var raw: [String: Any]
                do {
                    raw = try await getJSON(usageURL, token: login.token)
                } catch let e as UsageError where e.isAuth && cached != nil {
                    // Claude Code may have signed in again since the login was cached: re-read once.
                    login = try Credentials.login()
                    raw = try await getJSON(usageURL, token: login.token)
                }
                let token = login.token, oauth = login.oauth
                var plan: String?
                if planDue {
                    if let p = try? await getJSON(profileURL, token: token) {
                        let org = p["organization"] as? [String: Any] ?? [:]
                        let label = (org["plan_display_label"] as? String ?? "")
                            .replacingOccurrences(of: " plan", with: "")
                        let m = multiplier(org["rate_limit_tier"] as? String ?? "")
                        if !label.isEmpty { plan = m.map { "\(label) (\($0))" } ?? label }
                    }
                    if plan == nil {
                        let sub = (oauth["subscriptionType"] as? String ?? "").capitalized
                        plan = [sub, multiplier(oauth["rateLimitTier"] as? String ?? "") ?? ""]
                            .filter { !$0.isEmpty }.joined(separator: " ")
                    }
                }
                DispatchQueue.main.async { self.succeed(raw, plan, login) }
            } catch {
                DispatchQueue.main.async { self.fail(error) }
            }
        }
    }

    private func succeed(_ raw: [String: Any], _ plan: String?, _ login: Login) {
        inFlight = false
        self.login = login
        usage = Usage(raw: raw)
        updated = Date()
        error = nil
        if let p = plan { self.plan = p; planCheckedAt = Date() }
        backoff = pollSeconds
        let c: [String: Any] = ["t": Date().timeIntervalSince1970, "data": raw, "plan": self.plan]
        if let d = try? JSONSerialization.data(withJSONObject: c) { try? d.write(to: cacheURL, options: .atomic) }
        schedule(backoff)
    }

    private func fail(_ e: Error) {
        inFlight = false
        let ue = e as? UsageError
        // A rejected or missing login forces a fresh read next time; network errors keep it.
        if ue?.dropsLogin == true { login = nil }
        if case UsageError.http(429) = e {
            backoff = min(backoff * 2, 3600)
            error = "Busy. Trying again in \(Int(backoff / 60)) min."
        } else {
            error = ue?.errorDescription ?? UsageError.unreachable
        }
        schedule(backoff)
    }
}

// MARK: - Settings

final class Settings: ObservableObject {
    private let ud = UserDefaults.standard
    @Published var showDesk: Bool { didSet { ud.set(showDesk, forKey: "showDesk") } }
    @Published var floatOnTop: Bool { didSet { ud.set(floatOnTop, forKey: "floatOnTop") } }
    @Published var deskExpanded: Bool { didSet { ud.set(deskExpanded, forKey: "deskExpanded") } }
    @Published var deskZoom: Double  // saved by saveDeskZoom() when a resize drag ends
    @Published var popZoom: Double { didSet { ud.set(popZoom, forKey: "popZoom") } }
    @Published var openAtLogin: Bool {
        didSet {
            guard openAtLogin != Settings.loginItemOn else { return }
            let app = SMAppService.mainApp
            if openAtLogin { try? app.register() } else { try? app.unregister() }
            // macOS can hold a new login item until the user allows it in System Settings.
            if openAtLogin && app.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            if openAtLogin != Settings.loginItemOn { openAtLogin = Settings.loginItemOn }
        }
    }

    /// Registered counts as on, including while it waits for approval in System Settings.
    static var loginItemOn: Bool {
        let s = SMAppService.mainApp.status
        return s == .enabled || s == .requiresApproval
    }

    func saveDeskZoom() { ud.set(deskZoom, forKey: "deskZoom") }

    init() {
        ud.register(defaults: ["showDesk": false, "floatOnTop": false, "deskExpanded": false,
                               "deskZoom": 1.35, "popZoom": 1.0])
        showDesk = ud.bool(forKey: "showDesk")
        floatOnTop = ud.bool(forKey: "floatOnTop")
        deskExpanded = ud.bool(forKey: "deskExpanded")
        deskZoom = ud.double(forKey: "deskZoom")
        popZoom = ud.double(forKey: "popZoom")
        openAtLogin = Settings.loginItemOn
    }
}

// MARK: - Views

struct UsagePanel: View {
    @ObservedObject var store: Store
    let expanded: Bool
    let zoom: CGFloat
    var hint: String? = nil

    func z(_ n: CGFloat) -> CGFloat { n * zoom }
    var inner: CGFloat { z(baseWidth) - 2 * z(16) }

    func text(_ s: String, _ size: CGFloat, _ color: Color = Palette.fg, weight: Font.Weight = .regular,
              mono: Bool = false) -> some View {
        Text(s).font(.system(size: z(size), weight: weight, design: mono ? .monospaced : .default))
            .foregroundColor(color).lineLimit(1)
    }

    func bar(_ pct: Double, _ color: Color) -> some View {
        ZStack(alignment: .leading) {
            Rectangle().fill(Palette.track)
            Rectangle().fill(color).frame(width: inner * CGFloat(max(0, min(100, pct))) / 100)
        }
        .frame(width: inner, height: z(6))
    }

    func section(_ title: String) -> some View {
        VStack(alignment: .leading, spacing: z(6)) {
            Rectangle().fill(Palette.track).frame(height: 1)
            text(title.uppercased(), 10, Palette.dim, weight: .semibold)
        }
        .padding(.top, z(12))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                text("Dipstick", 14, weight: .semibold)
                Spacer()
                text(store.plan, 11, Palette.dim)
            }
            if let u = store.usage {
                let all = u.limits
                let active = all.filter { $0.active }
                let rows = expanded ? all : (active.isEmpty ? Array(all.prefix(1)) : active)
                ForEach(rows) { r in
                    VStack(alignment: .leading, spacing: z(3)) {
                        HStack {
                            text(r.label, 12, r.active ? Palette.fg : Palette.dim)
                            Spacer()
                            text(String(format: "%.0f%%", r.pct), 13, r.active ? Palette.fg : Palette.dim, weight: .bold, mono: true)
                        }
                        bar(r.pct, r.active ? u.color(r.pct, r.severity) : Palette.dim)
                        if expanded || r.id == "session" { text(resetText(r.resetsAt), 11, Palette.dim) }
                    }
                    .padding(.top, z(10))
                }
                if !u.hasSession { text("No active 5-hour session", 11, Palette.dim).padding(.top, z(6)) }
                if expanded { details(u) }
            } else {
                Text(store.error ?? "Loading…").font(.system(size: z(12))).foregroundColor(Palette.dim)
                    .padding(.top, z(8)).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                let t = store.updated.map { clock.string(from: $0) } ?? "--:--"
                text("updated \(t)" + (store.usage != nil && store.error != nil ? " · \(store.error!)" : ""),
                     10, Palette.dim)
                Spacer()
                if let h = hint { text(h, 10, Palette.dim) }
            }
            .padding(.top, z(10))
        }
        .padding(z(16))
        .frame(width: z(baseWidth), alignment: .leading)
        .background(Palette.bg)
    }

    @ViewBuilder func details(_ u: Usage) -> some View {
        if !u.products.isEmpty {
            section("This week by product")
            ForEach(u.products, id: \.name) { p in
                HStack {
                    text(p.name, 12)
                    Spacer()
                    text("\(p.pct)% of limit", 12, Palette.dim, mono: true)
                }
                .padding(.top, z(3))
            }
            if let ws = u.windowStart {
                text("window began \(dateTime.string(from: ws))", 11, Palette.dim).padding(.top, z(3))
            }
        }
        section("Extra usage")
        let ex = u.extra
        text(ex.text, 12, ex.on ? Palette.fg : Palette.dim).padding(.top, z(2))
        if let p = ex.pct { bar(p, u.color(p, ex.severity)).padding(.top, z(3)) }
    }
}

struct PopoverView: View {
    @ObservedObject var store: Store
    @ObservedObject var settings: Settings

    var body: some View {
        VStack(spacing: 0) {
            UsagePanel(store: store, expanded: true, zoom: CGFloat(settings.popZoom))
            HStack(spacing: 12) {
                Button("Refresh now") { store.refresh() }
                Spacer()
                Menu("Options") {
                    Toggle("Show desktop widget", isOn: $settings.showDesk)
                    Toggle("Float on top", isOn: $settings.floatOnTop)
                    Toggle("Open at login", isOn: $settings.openAtLogin)
                    Picker("Popover size", selection: $settings.popZoom) {
                        Text("Small").tag(0.85)
                        Text("Default").tag(1.0)
                        Text("Large").tag(1.25)
                        Text("Larger").tag(1.5)
                    }
                    Divider()
                    Button("Quit") { NSApp.terminate(nil) }
                }
                .fixedSize()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Palette.bg)
        }
        .environment(\.colorScheme, .dark)
    }
}

struct DeskSizeKey: PreferenceKey {
    static let defaultValue = CGSize.zero
    // Siblings without the preference report .zero; keep the measured size.
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let n = nextValue()
        if n != .zero { value = n }
    }
}

/// Desktop widget content. Clicks and drags are handled in AppKit by DeskHostingView.
struct DeskView: View {
    @ObservedObject var store: Store
    @ObservedObject var settings: Settings
    let onSize: (CGSize) -> Void

    var body: some View {
        UsagePanel(store: store, expanded: settings.deskExpanded, zoom: CGFloat(settings.deskZoom),
                   hint: settings.deskExpanded ? "click to collapse" : "click for details")
            .overlay(alignment: .bottomTrailing) { grip }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Palette.track, lineWidth: 1))
            .fixedSize()
            .background(GeometryReader { g in Color.clear.preference(key: DeskSizeKey.self, value: g.size) })
            .onPreferenceChange(DeskSizeKey.self) { onSize($0) }
    }

    // Visual only: dragging this corner resizes (see DeskController.mouseDown).
    var grip: some View {
        Image(systemName: "arrow.down.right")
            .font(.system(size: 9 * settings.deskZoom, weight: .semibold))
            .foregroundColor(Palette.dim)
            .padding(5)
    }
}

// MARK: - Desktop widget window

final class DeskPanel: NSPanel {
    override var canBecomeKey: Bool { false }
}

/// Hosts the widget and sends every mouse event to DeskController (SwiftUI gets none).
final class FirstMouseHostingView<V: View>: NSHostingView<V> {
    weak var desk: DeskController?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func mouseDown(with event: NSEvent) { desk?.mouseDown(event) }
    override func mouseDragged(with event: NSEvent) { desk?.mouseDragged() }
    override func mouseUp(with event: NSEvent) { desk?.mouseUp() }
}

final class DeskController {
    let panel: DeskPanel
    private let settings: Settings
    private var hosting: FirstMouseHostingView<DeskView>!
    private var bag = Set<AnyCancellable>()

    private enum DragMode { case pending, move, resize }
    /// Mouse (screen coords), panel top-left and zoom at mouse down.
    private var drag: (mode: DragMode, moved: Bool, mouse: NSPoint, topLeft: NSPoint, zoom: Double)?

    init(store: Store, settings: Settings) {
        self.settings = settings
        panel = DeskPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                          backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        hosting = FirstMouseHostingView(rootView: DeskView(store: store, settings: settings) { [weak self] size in
            // After the current layout pass, so the frame change does not re-enter it.
            DispatchQueue.main.async { self?.fit(size) }
        })
        hosting.sizingOptions = []
        hosting.desk = self
        panel.contentView = hosting

        // Placeholder size at the restored corner; the first size report replaces it.
        let tl = restoredTopLeft()
        let w = baseWidth * CGFloat(settings.deskZoom)
        panel.setFrame(NSRect(x: tl.x, y: tl.y - w / 2, width: w, height: w / 2), display: false)

        settings.$floatOnTop.sink { [weak self] on in self?.panel.level = on ? .floating : .normal }.store(in: &bag)
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.revalidate() }
            .store(in: &bag)
    }

    private var topLeft: NSPoint { NSPoint(x: panel.frame.minX, y: panel.frame.maxY) }

    /// Resize the panel to the widget's natural size, keeping the top-left corner fixed.
    private func fit(_ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        let f = panel.frame
        guard f.size != size else { return }
        panel.setFrame(NSRect(x: f.minX, y: f.maxY - size.height, width: size.width, height: size.height),
                       display: true)
        panel.invalidateShadow()
    }

    private func setTopLeft(_ p: NSPoint) { panel.setFrameOrigin(NSPoint(x: p.x, y: p.y - panel.frame.height)) }

    /// True if a point just inside this top-left corner is on some screen.
    private func onScreen(_ p: NSPoint) -> Bool {
        let probe = NSPoint(x: p.x + 8, y: p.y - 8)
        return NSScreen.screens.contains { $0.visibleFrame.contains(probe) }
    }

    private func defaultTopLeft() -> NSPoint {
        let vf = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return NSPoint(x: vf.maxX - baseWidth * CGFloat(settings.deskZoom) - 24, y: vf.maxY - 24)
    }

    private func restoredTopLeft() -> NSPoint {
        let ud = UserDefaults.standard
        guard ud.object(forKey: "deskX") != nil else { return defaultTopLeft() }
        let p = NSPoint(x: ud.double(forKey: "deskX"), y: ud.double(forKey: "deskY"))
        return onScreen(p) ? p : defaultTopLeft()
    }

    /// Displays changed: bring the widget back if its corner is now off every screen.
    private func revalidate() {
        if !onScreen(topLeft) { setTopLeft(defaultTopLeft()) }
    }

    // MARK: Mouse: drag to move, drag the bottom-right corner to resize, click to expand.

    func mouseDown(_ e: NSEvent) {
        let grip = 22 * CGFloat(settings.deskZoom)
        let p = e.locationInWindow  // window coords, origin bottom-left
        let inGrip = p.x >= panel.frame.width - grip && p.y <= grip
        drag = (inGrip ? .resize : .pending, false, NSEvent.mouseLocation, topLeft, settings.deskZoom)
    }

    func mouseDragged() {
        guard var d = drag else { return }
        let m = NSEvent.mouseLocation
        let dx = m.x - d.mouse.x, dy = m.y - d.mouse.y
        switch d.mode {
        case .resize:
            d.moved = d.moved || dx != 0 || dy != 0
            settings.deskZoom = max(0.75, min(3.0, d.zoom + Double(dx / baseWidth)))
        case .pending, .move:
            if d.mode == .pending {
                guard hypot(dx, dy) >= 3 else { return }
                d.mode = .move
                d.moved = true
            }
            setTopLeft(NSPoint(x: d.topLeft.x + dx, y: d.topLeft.y + dy))
        }
        drag = d
    }

    func mouseUp() {
        guard let d = drag else { return }
        drag = nil
        if !d.moved {
            settings.deskExpanded.toggle()
            return
        }
        UserDefaults.standard.set(panel.frame.minX, forKey: "deskX")
        UserDefaults.standard.set(panel.frame.maxY, forKey: "deskY")
        settings.saveDeskZoom()
    }
}


// MARK: - Snapshots (DIPSTICK_SNAPSHOT=<dir>): render each view to PNG and quit.
// Used to check layout and make README screenshots without Screen Recording permission.

@MainActor func snapshot(_ view: NSView, _ url: URL, appearance: NSAppearance.Name = .darkAqua) {
    let size = view.fittingSize
    let win = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: size.width, height: size.height),
                       styleMask: [.borderless], backing: .buffered, defer: false)
    win.appearance = NSAppearance(named: appearance)
    win.backgroundColor = .clear
    win.isOpaque = false
    win.contentView = view
    view.frame = NSRect(origin: .zero, size: size)
    win.orderFrontRegardless()
    view.layoutSubtreeIfNeeded()
    view.display()
    let scale: CGFloat = 2
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale),
                                     pixelsHigh: Int(size.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                                     hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                     bytesPerRow: 0, bitsPerPixel: 0) else { return }
    rep.size = size
    view.cacheDisplay(in: view.bounds, to: rep)
    try? rep.representation(using: .png, properties: [:])?.write(to: url)
    win.orderOut(nil)
}

/// A menu bar strip with just this app's item, in light or dark.
final class MenuBarMock: NSView {
    let image: NSImage, title: NSAttributedString, dark: Bool
    init(image: NSImage, title: NSAttributedString, dark: Bool) {
        self.image = image; self.title = title; self.dark = dark
        super.init(frame: NSRect(x: 0, y: 0, width: 24 + image.size.width + title.size().width, height: 24))
    }
    required init?(coder: NSCoder) { fatalError() }
    override var fittingSize: NSSize { frame.size }
    override func draw(_ r: NSRect) {
        (dark ? NSColor(white: 0.13, alpha: 1) : NSColor(white: 0.93, alpha: 1)).setFill()
        bounds.fill()
        let y = (bounds.height - image.size.height) / 2
        image.draw(in: NSRect(x: 12, y: y, width: image.size.width, height: image.size.height))
        title.draw(at: NSPoint(x: 12 + image.size.width, y: (bounds.height - title.size().height) / 2))
    }
}

// MARK: - Menu bar

func tinted(_ img: NSImage, _ c: NSColor) -> NSImage {
    NSImage(size: img.size, flipped: false) { r in
        img.draw(in: r)
        c.set()
        r.fill(using: .sourceAtop)
        return true
    }
}

func gaugeImage(pct: Double?, color: NSColor?) -> NSImage {
    let img = NSImage(size: NSSize(width: 9, height: 16), flipped: false) { r in
        let box = r.insetBy(dx: 0.75, dy: 0.75)
        let outline = NSBezierPath(roundedRect: box, xRadius: 2, yRadius: 2)
        outline.lineWidth = 1.5
        (color == nil ? NSColor.black : NSColor.labelColor).setStroke()
        outline.stroke()
        if let p = pct {
            let h = max(1.5, (box.height - 3) * CGFloat(min(100, p)) / 100)
            (color ?? NSColor.black).setFill()
            NSBezierPath(roundedRect: NSRect(x: box.minX + 1.5, y: box.minY + 1.5, width: box.width - 3, height: h),
                         xRadius: 1, yRadius: 1).fill()
        }
        return true
    }
    img.isTemplate = color == nil
    return img
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    let store = Store()
    let settings = Settings()
    var item: NSStatusItem!
    let popover = NSPopover()
    var desk: DeskController?
    var bag = Set<AnyCancellable>()
    private var popoverClosedAt = Date.distantPast

    func applicationDidFinishLaunching(_ n: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.target = self
        item.button?.action = #selector(togglePopover)
        item.button?.imagePosition = .imageLeading

        popover.behavior = .transient
        popover.animates = false
        popover.appearance = NSAppearance(named: .darkAqua)
        popover.delegate = self
        let host = NSHostingController(rootView: PopoverView(store: store, settings: settings))
        host.sizingOptions = [.preferredContentSize]  // popover follows Popover size
        popover.contentViewController = host

        store.objectWillChange.receive(on: RunLoop.main).sink { [weak self] in self?.updateStatus() }.store(in: &bag)
        settings.$showDesk.receive(on: RunLoop.main).sink { [weak self] on in self?.showDesk(on) }.store(in: &bag)
        updateStatus()
        if let d = ProcessInfo.processInfo.environment["DIPSTICK_SNAPSHOT"] {
            writeSnapshots(to: URL(fileURLWithPath: (d as NSString).expandingTildeInPath))
            NSApp.terminate(nil)
            return
        }
        store.start()
        if store.usage == nil { store.refresh() }
    }

    @objc func togglePopover() {
        guard let b = item.button else { return }
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        // A transient popover closes on mouse down, before this action runs: that click only closed it.
        if Date().timeIntervalSince(popoverClosedAt) < 0.3 { return }
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: b.bounds, of: b, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    func popoverDidClose(_ notification: Notification) { popoverClosedAt = Date() }

    /// Gauge image and "NN%" title for the menu bar: template normally, amber/red past the meter thresholds.
    func statusParts(textColor: NSColor? = nil) -> (NSImage, NSAttributedString) {
        let top = store.usage?.headline
        var color: NSColor?
        if let u = store.usage, let t = top {
            let c = u.color(t.pct, t.severity)
            if c != Palette.normal { color = NSColor(c) }
        }
        let title = top.map { String(format: " %.0f%%", $0.pct) } ?? " -"
        var attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)]
        if let c = color ?? textColor { attrs[.foregroundColor] = c }
        return (gaugeImage(pct: top?.pct, color: color), NSAttributedString(string: title, attributes: attrs))
    }

    func updateStatus() {
        DispatchQueue.main.async { [self] in
            guard let b = item.button else { return }
            (b.image, b.attributedTitle) = statusParts()
            b.toolTip = store.usage.map { u in
                "Dipstick · " + u.limits.filter { $0.active }
                    .map { "\($0.label) \(Int($0.pct.rounded()))%" }.joined(separator: " · ")
            } ?? "Dipstick"
        }
    }

    @MainActor func writeSnapshots(to dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for dark in [false, true] {
            var (img, title) = statusParts(textColor: dark ? .white : .black)
            if img.isTemplate { img = tinted(img, dark ? .white : .black) }
            snapshot(MenuBarMock(image: img, title: title, dark: dark),
                     dir.appendingPathComponent(dark ? "menubar-dark.png" : "menubar-light.png"))
        }
        snapshot(NSHostingView(rootView: PopoverView(store: store, settings: settings)),
                 dir.appendingPathComponent("popover.png"))
        for exp in [false, true] {
            let v = UsagePanel(store: store, expanded: exp, zoom: 1.0,
                               hint: exp ? "click to collapse" : "click for details")
                .clipShape(RoundedRectangle(cornerRadius: 10))
            snapshot(NSHostingView(rootView: v), dir.appendingPathComponent(exp ? "widget-expanded.png" : "widget.png"))
        }
    }

    func showDesk(_ on: Bool) {
        if on {
            if desk == nil { desk = DeskController(store: store, settings: settings) }
            desk?.panel.orderFrontRegardless()
        } else {
            desk?.panel.orderOut(nil)
        }
    }
}

/// One-time move of settings and cache from the app's earlier name.
func migrateFromOldName() {
    let fm = FileManager.default
    let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    let old = support.appendingPathComponent("ClaudeUsage"), new = support.appendingPathComponent("Dipstick")
    if fm.fileExists(atPath: old.path) && !fm.fileExists(atPath: new.path) { try? fm.moveItem(at: old, to: new) }
    let ud = UserDefaults.standard, oldDomain = "io.github.claude-usage-widget"
    if let id = Bundle.main.bundleIdentifier, ud.persistentDomain(forName: id) == nil,
       let prefs = ud.persistentDomain(forName: oldDomain) {
        ud.setPersistentDomain(prefs, forName: id)
        ud.removePersistentDomain(forName: oldDomain)
    }
}

migrateFromOldName()
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
