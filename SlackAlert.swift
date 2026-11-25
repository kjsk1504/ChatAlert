// SlackAlert — Slack 알림을 여러 모니터에 눈에 띄게 다시 보여 주는 메뉴 막대 앱
//
// 동작:
//   1. macOS 알림 기록(usernoted DB)에서 Slack(com.tinyspeck.slackmacgap) 알림만 주기적으로 읽는다.
//   2. 알림을 분류한다.
//      - 나를 @태그 / 1:1 DM  → 오른쪽 모니터에서 Slack 창까지 화면 가운데를 가로지르는 빛줄기 + 도착 카드
//      - 그 밖의 활동           → 모든 모니터 오른쪽 위에 버블
//   3. 분류 근거는 ~/Library/Logs/SlackAlert.log 에 남겨 규칙을 다듬을 수 있게 한다.
//
// 설정: ~/.config/slack-alert/config.json (바뀌면 자동으로 다시 읽는다)
// 시험: SlackAlert --demo mention|dm|activity

import AppKit
import QuartzCore
import SQLite3

let home = NSHomeDirectory()
let configPath = home + "/.config/slack-alert/config.json"
let logPath = home + "/Library/Logs/SlackAlert.log"
let notifDBPath = home + "/Library/Group Containers/group.com.apple.usernoted/db2/db"
let slackBundleID = "com.tinyspeck.slackmacgap"

// MARK: - 로그

func log(_ msg: String) {
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    let line = "[\(f.string(from: Date()))] \(msg)\n"
    // 2MB 를 넘으면 .old 로 돌린다
    if let attr = try? FileManager.default.attributesOfItem(atPath: logPath),
       let size = attr[.size] as? Int, size > 2_000_000 {
        try? FileManager.default.removeItem(atPath: logPath + ".old")
        try? FileManager.default.moveItem(atPath: logPath, toPath: logPath + ".old")
    }
    if let h = FileHandle(forWritingAtPath: logPath) {
        h.seekToEndOfFile()
        h.write(line.data(using: .utf8)!)
        try? h.close()
    } else {
        try? line.write(toFile: logPath, atomically: true, encoding: .utf8)
    }
}

// MARK: - 설정

struct Config {
    var myNames: [String] = []            // 태그 감지용 내 이름들 (@ 뒤에 오는 표시 이름)
    var myUserIDs: [String] = []          // 내 Slack 사용자 ID (본문에 <@U…> 로 남는 경우 대비)
    var pollInterval = 0.7                // 알림 기록을 읽는 주기(초)
    var sweepSeconds = 1.3                // 빛줄기가 끝까지 가는 시간(초)
    var holdSeconds = 2.8                 // 도착 뒤 카드·테두리가 남아 있는 시간(초)
    var sweepColor = "#FF3B6B"
    var bubbleSeconds = 7.0               // 버블이 떠 있는 시간(초)
    var bubbleMax = 4                     // 모니터마다 동시에 보일 버블 수
    var bubbleOnMainScreen = true         // 주 모니터(macOS 배너가 뜨는 곳)에도 버블을 띄울지
    var mainScreenBubbleOffset = 96.0     // 주 모니터에서는 macOS 배너 아래로 내린다
    var dmTitleHeuristic = true           // 채널 ID 를 못 찾으면 제목 모양으로 1:1 DM 을 추정
    var quietWhenSlackFrontmost = false   // true 면 Slack 을 보고 있을 때 띄우지 않음
    var logBodyChars = 60                 // 로그에 남길 본문 글자 수(0 이면 안 남김)
    var cardSeconds = 15.0                // 태그·DM 카드([확인]·[닫기])가 남아 있는 시간(초)
    var teamID = ""                       // 비우면 Slack 로컬 설정(root-state.json)에서 찾는다

    static func load() -> Config {
        var c = Config()
        guard let d = FileManager.default.contents(atPath: configPath),
              let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return c }
        func num(_ k: String) -> Double? { (j[k] as? NSNumber)?.doubleValue }
        if let v = j["myNames"] as? [String] { c.myNames = v }
        if let v = j["myUserIDs"] as? [String] { c.myUserIDs = v }
        if let v = num("pollInterval") { c.pollInterval = max(0.3, v) }
        if let v = num("sweepSeconds") { c.sweepSeconds = max(0.3, v) }
        if let v = num("holdSeconds") { c.holdSeconds = max(0.5, v) }
        if let v = j["sweepColor"] as? String { c.sweepColor = v }
        if let v = num("bubbleSeconds") { c.bubbleSeconds = max(1, v) }
        if let v = num("bubbleMax") { c.bubbleMax = max(1, Int(v)) }
        if let v = j["bubbleOnMainScreen"] as? Bool { c.bubbleOnMainScreen = v }
        if let v = num("mainScreenBubbleOffset") { c.mainScreenBubbleOffset = v }
        if let v = j["dmTitleHeuristic"] as? Bool { c.dmTitleHeuristic = v }
        if let v = j["quietWhenSlackFrontmost"] as? Bool { c.quietWhenSlackFrontmost = v }
        if let v = num("logBodyChars") { c.logBodyChars = max(0, Int(v)) }
        if let v = num("cardSeconds") { c.cardSeconds = max(3, v) }
        if let v = j["teamID"] as? String { c.teamID = v }
        return c
    }
}

// MARK: - 알림 기록 읽기

struct SlackNote {
    var uuid: String
    var title = ""
    var subtitle = ""
    var body = ""
    var iden = ""
    var thread = ""
    var extra: [String: String] = [:]
}

final class Watcher {
    private var seen = Set<String>()
    private var seenOrder: [String] = []
    // 시작 이전 알림은 다시 띄우지 않는다 (macOS 기준시각: 2001-01-01 부터 초)
    private var since = Date().timeIntervalSinceReferenceDate - 3
    private(set) var lastError: String?

    func poll() -> [SlackNote] {
        var db: OpaquePointer?
        let rc = sqlite3_open_v2(notifDBPath, &db, SQLITE_OPEN_READONLY, nil)
        defer { sqlite3_close(db) }
        guard rc == SQLITE_OK else {
            lastError = "알림 기록 열기 실패(\(rc)): " + String(cString: sqlite3_errmsg(db))
            return []
        }
        sqlite3_busy_timeout(db, 300)
        let sql = """
        SELECT hex(r.uuid), r.data, COALESCE(r.delivered_date, r.request_date, 0) AS t
        FROM record r JOIN app a ON a.app_id = r.app_id
        WHERE a.identifier = ? AND COALESCE(r.delivered_date, r.request_date, 0) >= ?
        ORDER BY t
        """
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else {
            lastError = "알림 기록 읽기 실패: " + String(cString: sqlite3_errmsg(db))
            return []
        }
        defer { sqlite3_finalize(st) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(st, 1, slackBundleID, -1, transient)
        sqlite3_bind_double(st, 2, since)

        var out: [SlackNote] = []
        var newest = since
        while true {
            let s = sqlite3_step(st)
            if s != SQLITE_ROW {
                if s != SQLITE_DONE {
                    lastError = "알림 기록 읽기 실패: " + String(cString: sqlite3_errmsg(db))
                    return out
                }
                break
            }
            let uuid = sqlite3_column_text(st, 0).map { String(cString: $0) } ?? UUID().uuidString
            newest = max(newest, sqlite3_column_double(st, 2))
            if seen.contains(uuid) { continue }
            remember(uuid)
            guard let blob = sqlite3_column_blob(st, 1) else { continue }
            let data = Data(bytes: blob, count: Int(sqlite3_column_bytes(st, 1)))
            if let n = Watcher.parse(uuid: uuid, data: data) { out.append(n) }
        }
        lastError = nil
        // 늦게 기록되는 알림을 놓치지 않도록 2분 여유를 둔다 (중복은 uuid 로 거른다)
        since = max(since, newest - 120)
        return out
    }

    private func remember(_ id: String) {
        seen.insert(id)
        seenOrder.append(id)
        if seenOrder.count > 3000 {
            for old in seenOrder.prefix(1000) { seen.remove(old) }
            seenOrder.removeFirst(1000)
        }
    }

    static func parse(uuid: String, data: Data) -> SlackNote? {
        guard let root = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else { return nil }
        let req = root["req"] as? [String: Any] ?? [:]
        var n = SlackNote(uuid: uuid)
        n.title = req["titl"] as? String ?? ""
        n.subtitle = req["subt"] as? String ?? ""
        n.body = req["body"] as? String ?? ""
        n.iden = req["iden"] as? String ?? ""
        n.thread = req["thre"] as? String ?? ""
        // 문자열이 아닌 값(userInfo 같은 사전)도 펼쳐서 채널 ID 를 찾을 수 있게 한다
        func flatten(_ prefix: String, _ v: Any) {
            switch v {
            case let s as String: n.extra[prefix] = s
            case let num as NSNumber: n.extra[prefix] = num.stringValue
            case let d as [String: Any]: for (k, x) in d { flatten(prefix + "." + k, x) }
            case let a as [Any]: for (i, x) in a.enumerated() { flatten(prefix + "[\(i)]", x) }
            case let data as Data:
                if let inner = try? PropertyListSerialization.propertyList(from: data, format: nil) { flatten(prefix, inner) }
                else if let s = String(data: data, encoding: .utf8) { n.extra[prefix] = s }
            default: break
            }
        }
        for (k, v) in req where !["titl", "subt", "body"].contains(k) { flatten(k, v) }
        return n
    }
}

// MARK: - 분류

enum Kind: String {
    case mention = "태그"
    case dm = "DM"
    case activity = "활동"
}

/// 식별자 문자열에서 Slack 채널 ID(C…/D…/G…)를 찾는다. D 로 시작하면 1:1 DM.
func slackChannelID(in s: String) -> String? {
    // UUID 조각이 채널 ID 처럼 보이지 않게 먼저 지운다
    let cleaned = s.replacingOccurrences(
        of: "[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}",
        with: " ", options: .regularExpression)
    guard let r = cleaned.range(of: "(?<![A-Za-z0-9])[CDG][A-Z0-9]{8,11}(?![A-Za-z0-9])",
                                options: .regularExpression) else { return nil }
    return String(cleaned[r])
}

func classify(_ n: SlackNote, _ cfg: Config) -> (Kind, String) {
    let text = [n.title, n.subtitle, n.body].joined(separator: "\n").lowercased()
    // 사용자 ID 는 제목·부제·본문에서만 찾는다 (식별자 쪽에는 받는 사람으로 늘 들어 있을 수 있다)
    for id in cfg.myUserIDs where !id.isEmpty {
        if text.contains(id.lowercased()) { return (.mention, "본문에 \(id)") }
    }
    for name in cfg.myNames where !name.isEmpty {
        if text.contains("@" + name.lowercased()) { return (.mention, "본문에 @\(name)") }
    }
    let ids = ([n.iden, n.thread] + Array(n.extra.values)).joined(separator: " ")
    if let ch = slackChannelID(in: ids) {
        return ch.hasPrefix("D") ? (.dm, "채널 ID \(ch)") : (.activity, "채널 ID \(ch)")
    }
    if cfg.dmTitleHeuristic {
        let head = n.title + " " + n.subtitle
        let isChannel = head.contains("#") || head.contains("🔒")
        let isGroup = n.title.contains(",") || n.title.contains("、")
        let isThread = head.lowercased().contains("thread") || head.contains("스레드")
        if !n.title.isEmpty && !isChannel && !isGroup && !isThread {
            return (.dm, "제목 추정(채널·여러 명·스레드 표시 없음)")
        }
    }
    return (.activity, "기본")
}

// MARK: - 채널로 이동

/// [확인]을 누르면 갈 곳
struct SlackTarget {
    var channelID: String?    // 알림 식별자에서 찾은 채널 ID
    var switchName: String    // 채널 ID 가 없을 때 빠른 전환(⌘K)에 입력할 이름
}

func target(for n: SlackNote, kind: Kind) -> SlackTarget {
    let ids = ([n.iden, n.thread] + Array(n.extra.values)).joined(separator: " ")
    let head = n.title + " " + n.subtitle
    var name = n.title
    if let r = head.range(of: "#[^\\s,·]+", options: .regularExpression) {
        name = String(head[r].dropFirst())          // "#연구-공유" → "연구-공유"
    } else if kind == .dm || n.title.contains(",") {
        name = n.title                               // DM·단체 DM 은 보낸 사람 이름
    }
    return SlackTarget(channelID: slackChannelID(in: ids), switchName: name)
}

func detectTeamID() -> String? {
    let p = home + "/Library/Application Support/Slack/storage/root-state.json"
    guard let d = FileManager.default.contents(atPath: p),
          let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
          let ws = j["workspaces"] as? [String: Any] else { return nil }
    return ws.keys.sorted().first
}

func pressKey(_ code: CGKeyCode, flags: CGEventFlags = []) {
    let src = CGEventSource(stateID: .hidSystemState)
    for down in [true, false] {
        let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down)
        e?.flags = flags
        e?.post(tap: .cghidEventTap)
    }
}

func typeText(_ s: String) {
    let src = CGEventSource(stateID: .hidSystemState)
    let units = Array(s.utf16)
    for down in [true, false] {
        let e = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: down)
        units.withUnsafeBufferPointer { e?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: $0.baseAddress) }
        e?.post(tap: .cghidEventTap)
    }
}

/// 알림이 가리키는 채널(또는 DM)을 Slack 에서 연다
@MainActor
func openInSlack(_ t: SlackTarget, cfg: Config) {
    let team = cfg.teamID.isEmpty ? (detectTeamID() ?? "") : cfg.teamID
    if let ch = t.channelID, !team.isEmpty,
       let url = URL(string: "slack://channel?team=\(team)&id=\(ch)") {
        log("이동: \(url.absoluteString)")
        NSWorkspace.shared.open(url)
        return
    }
    activateSlack()
    guard !t.switchName.isEmpty else { return }
    // 채널 ID 를 모르면 빠른 전환(⌘K)으로 이름을 입력한다 — 손쉬운 사용 권한 필요
    let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
    guard AXIsProcessTrustedWithOptions(opts) else {
        log("이동: 손쉬운 사용 권한이 없어 Slack 만 앞으로 가져옴 (\(t.switchName))")
        return
    }
    log("이동: 빠른 전환으로 '\(t.switchName)'")
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
        pressKey(40, flags: .maskCommand)            // ⌘K
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            typeText(t.switchName)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { pressKey(36) }   // Return
        }
    }
}

// MARK: - 화면 도우미

extension NSColor {
    convenience init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(srgbRed: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255,
                  blue: CGFloat(v & 0xff) / 255, alpha: 1)
    }
}

func builtinScreen() -> NSScreen? {
    NSScreen.screens.first { s in
        guard let n = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
        return CGDisplayIsBuiltin(n.uint32Value) != 0
    }
}

/// 지금 화면에 보이는 Slack 창 중 가장 큰 것의 위치(AppKit 전역 좌표, 원점 왼쪽 아래).
/// 창 위치·크기만 읽으므로 화면 기록 권한은 필요 없다.
func slackWindowRect() -> NSRect? {
    let pids = Set(NSRunningApplication.runningApplications(withBundleIdentifier: slackBundleID).map { $0.processIdentifier })
    guard !pids.isEmpty,
          let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
    else { return nil }
    var best: CGRect?
    for w in list {
        guard let pid = w[kCGWindowOwnerPID as String] as? pid_t, pids.contains(pid),
              (w[kCGWindowLayer as String] as? Int) == 0,
              let b = w[kCGWindowBounds as String] as? NSDictionary,
              let r = CGRect(dictionaryRepresentation: b),
              r.width >= 300, r.height >= 200 else { continue }
        if best == nil || r.width * r.height > best!.width * best!.height { best = r }
    }
    guard let r = best, let primary = NSScreen.screens.first else { return nil }
    // CoreGraphics 좌표(원점 주 모니터 왼쪽 위) → AppKit 좌표(원점 주 모니터 왼쪽 아래)
    return NSRect(x: r.minX, y: primary.frame.height - r.maxY, width: r.width, height: r.height)
}

func activateSlack() {
    if let app = NSRunningApplication.runningApplications(withBundleIdentifier: slackBundleID).first {
        app.activate()
    } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: slackBundleID) {
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }
}

func slackIcon() -> NSImage {
    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: slackBundleID) {
        return NSWorkspace.shared.icon(forFile: url.path)
    }
    return NSImage(systemSymbolName: "bubble.left.fill", accessibilityDescription: nil) ?? NSImage()
}

func label(_ s: String, size: CGFloat, weight: NSFont.Weight, color: NSColor = .labelColor, lines: Int = 1) -> NSTextField {
    let t = lines == 1 ? NSTextField(labelWithString: s) : NSTextField(wrappingLabelWithString: s)
    t.font = .systemFont(ofSize: size, weight: weight)
    t.textColor = color
    t.lineBreakMode = .byTruncatingTail
    t.maximumNumberOfLines = lines
    t.cell?.truncatesLastVisibleLine = true
    t.isSelectable = false
    return t
}

/// 모니터 하나를 덮는 투명·클릭 통과 창
@MainActor
func makeOverlay(_ screen: NSScreen) -> NSWindow {
    let w = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
    w.setFrame(screen.frame, display: false)
    w.isOpaque = false
    w.backgroundColor = .clear
    w.hasShadow = false
    w.level = .screenSaver
    w.ignoresMouseEvents = true
    w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    w.isReleasedWhenClosed = false
    let v = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
    v.wantsLayer = true
    w.contentView = v
    return w
}

// MARK: - 태그·DM: 화면을 가로지르는 빛줄기

@MainActor
final class Sweep {
    private var windows: [NSWindow] = []
    private var generation = 0

    private var card: NSPanel?

    func run(kind: Kind, title: String, subtitle: String, body: String, cfg: Config, onConfirm: @escaping () -> Void) {
        tearDown()
        closeCard()
        generation += 1
        let gen = generation
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }

        // 도착점: 보이는 Slack 창. 없으면 노트북 화면 가운데.
        let slack = slackWindowRect()
        let sorted = screens.sorted { $0.frame.minX < $1.frame.minX }
        let target: NSScreen = slack.flatMap { r in sorted.first { $0.frame.contains(NSPoint(x: r.midX, y: r.midY)) } }
            ?? builtinScreen() ?? sorted.first!
        let ti = sorted.firstIndex(of: target) ?? 0
        // 도착 모니터에서 더 먼 쪽 끝에서 출발한다 (지금 배치: 오른쪽 MSI → Dell → 왼쪽 노트북)
        let movingLeft = (sorted.count - 1 - ti) >= ti
        let path = movingLeft ? Array(sorted[ti...]) : Array(sorted[...ti])
        let startX = movingLeft ? path.map { $0.frame.maxX }.max()! : path.map { $0.frame.minX }.min()!
        // Slack 창 가운데까지 들어가 카드와 만난다 (창이 화면을 꽉 채워도 빛이 보이도록)
        let endX: CGFloat = slack?.midX ?? target.frame.midX

        let color = NSColor(hex: cfg.sweepColor) ?? .systemPink
        let dur = cfg.sweepSeconds
        let hold = cfg.holdSeconds

        // 1) 빈 투명 창을 먼저 띄운다. 큰 창을 만드는 데 시간이 걸려,
        //    애니메이션을 같이 붙이면 실제 시작이 예정보다 늦어진다(실측 약 0.8초).
        let pairs = path.map { s -> (NSScreen, NSWindow) in
            let w = makeOverlay(s)
            w.orderFrontRegardless()
            return (s, w)
        }
        windows = pairs.map { $0.1 }

        // 2) 창이 화면에 올라온 뒤 시작 시각을 잡고 레이어·애니메이션을 붙인다.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self, self.generation == gen else { return }
            let t0 = CACurrentMediaTime() + 0.05
            for (s, w) in pairs {
                let root = w.contentView!.layer!
                // 모든 창이 같은 전역 출발·도착점과 같은 타이밍을 쓰므로 모니터 사이에서 빛이 이어져 보인다
                let fromX = startX - s.frame.minX
                let toX = endX - s.frame.minX
                let y: CGFloat = (s == target && slack != nil) ? slack!.midY - s.frame.minY : s.frame.height / 2
                self.addTrail(to: root, width: s.frame.width, y: y, fromX: fromX, toX: toX, movingLeft: movingLeft,
                              color: color, t0: t0, dur: dur, hold: hold)
                self.addComet(to: root, y: y, fromX: fromX, toX: toX, movingLeft: movingLeft, color: color, t0: t0, dur: dur)
                if s == target {
                    let local = slack.map { NSRect(x: $0.minX - s.frame.minX, y: $0.minY - s.frame.minY,
                                                   width: $0.width, height: $0.height) }
                    if let r = local {
                        // 창이 화면을 꽉 채우면 테두리가 화면 밖으로 나가므로 화면 안쪽으로 맞춘다
                        let screenBox = NSRect(origin: .zero, size: s.frame.size).insetBy(dx: 8, dy: 8)
                        let ring = r.insetBy(dx: -5, dy: -5).intersection(screenBox)
                        if !ring.isEmpty { self.addRing(to: root, rect: ring, color: color, t0: t0 + dur - 0.1, hold: hold) }
                    }
                    let center = slack.map { NSPoint(x: $0.midX, y: $0.midY) } ?? NSPoint(x: s.frame.midX, y: s.frame.midY)
                    self.showCard(center: center, kind: kind, title: title, subtitle: subtitle, body: body,
                                  color: color, delay: 0.05 + dur - 0.15, seconds: cfg.cardSeconds, gen: gen,
                                  onConfirm: onConfirm)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05 + dur + hold + 0.9) { [weak self] in
                guard let self, self.generation == gen else { return }
                self.tearDown()
            }
        }
    }

    private func tearDown() {
        for w in windows { w.orderOut(nil); w.close() }
        windows.removeAll()
    }

    private func timing() -> CAMediaTimingFunction {
        // 처음엔 빠르게, Slack 에 다가가며 감속
        CAMediaTimingFunction(controlPoints: 0.35, 0.0, 0.15, 1.0)
    }

    private func move(_ fromX: CGFloat, _ toX: CGFloat, y: CGFloat, t0: CFTimeInterval, dur: Double) -> CABasicAnimation {
        let a = CABasicAnimation(keyPath: "position")
        a.fromValue = NSValue(point: NSPoint(x: fromX, y: y))
        a.toValue = NSValue(point: NSPoint(x: toX, y: y))
        a.beginTime = t0
        a.duration = dur
        a.timingFunction = timing()
        a.fillMode = .both
        a.isRemovedOnCompletion = false
        return a
    }

    private func fade(from: Float, to: Float, at: CFTimeInterval, dur: Double) -> CABasicAnimation {
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = from
        a.toValue = to
        a.beginTime = at
        a.duration = dur
        a.fillMode = .both
        a.isRemovedOnCompletion = false
        return a
    }

    /// 빛의 머리: 흰 점 + 색 꼬리
    private func addComet(to root: CALayer, y: CGFloat, fromX: CGFloat, toX: CGFloat, movingLeft: Bool,
                          color: NSColor, t0: CFTimeInterval, dur: Double) {
        let tailW: CGFloat = 620, h: CGFloat = 12
        let box = CALayer()
        box.bounds = CGRect(x: 0, y: 0, width: tailW, height: 40)
        box.anchorPoint = CGPoint(x: movingLeft ? 0 : 1, y: 0.5)
        box.position = CGPoint(x: fromX, y: y)

        let tail = CAGradientLayer()
        tail.frame = CGRect(x: 0, y: (40 - h) / 2, width: tailW, height: h)
        tail.cornerRadius = h / 2
        let c = color.cgColor, clear = color.withAlphaComponent(0).cgColor
        tail.colors = movingLeft ? [NSColor.white.cgColor, c, clear] : [clear, c, NSColor.white.cgColor]
        tail.locations = movingLeft ? [0, 0.12, 1] : [0, 0.88, 1]
        tail.startPoint = CGPoint(x: 0, y: 0.5)
        tail.endPoint = CGPoint(x: 1, y: 0.5)
        tail.shadowColor = c
        tail.shadowOpacity = 1
        tail.shadowRadius = 22
        tail.shadowOffset = .zero
        tail.shadowPath = CGPath(roundedRect: tail.bounds, cornerWidth: h / 2, cornerHeight: h / 2, transform: nil)
        box.addSublayer(tail)

        let head = CALayer()
        let d: CGFloat = 30
        head.frame = CGRect(x: movingLeft ? -d / 2 : tailW - d / 2, y: 20 - d / 2, width: d, height: d)
        head.cornerRadius = d / 2
        head.backgroundColor = NSColor.white.cgColor
        head.shadowColor = c
        head.shadowOpacity = 1
        head.shadowRadius = 26
        head.shadowOffset = .zero
        head.shadowPath = CGPath(ellipseIn: head.bounds, transform: nil)
        box.addSublayer(head)

        box.opacity = 0
        root.addSublayer(box)
        box.add(move(fromX, toX, y: y, t0: t0, dur: dur), forKey: "move")
        let op = CAKeyframeAnimation(keyPath: "opacity")
        op.values = [1, 1, 0]
        op.keyTimes = [0, NSNumber(value: dur / (dur + 0.5)), 1]
        op.beginTime = t0
        op.duration = dur + 0.5
        op.fillMode = .both
        op.isRemovedOnCompletion = false
        box.add(op, forKey: "fade")
    }

    /// 머리가 지나간 자리에 남는 가는 선과 넓은 은은한 띠
    private func addTrail(to root: CALayer, width: CGFloat, y: CGFloat, fromX: CGFloat, toX: CGFloat,
                          movingLeft: Bool, color: NSColor, t0: CFTimeInterval, dur: Double, hold: Double) {
        func masked(_ layer: CALayer, height: CGFloat) {
            // 머리 위치를 따라가는 마스크: 지나간 쪽만 보이게 한다
            let m = CALayer()
            m.backgroundColor = NSColor.black.cgColor
            m.bounds = CGRect(x: 0, y: 0, width: 40000, height: height)
            m.anchorPoint = CGPoint(x: movingLeft ? 0 : 1, y: 0.5)
            m.position = CGPoint(x: fromX, y: height / 2)
            m.add(move(fromX, toX, y: height / 2, t0: t0, dur: dur), forKey: "move")
            layer.mask = m
            layer.add(fade(from: 1, to: 0, at: t0 + dur + hold * 0.45, dur: 0.9), forKey: "fade")
            root.addSublayer(layer)
        }
        let glowH: CGFloat = 110
        let glow = CAGradientLayer()
        glow.frame = CGRect(x: 0, y: y - glowH / 2, width: width, height: glowH)
        glow.colors = [color.withAlphaComponent(0).cgColor, color.withAlphaComponent(0.22).cgColor,
                       color.withAlphaComponent(0).cgColor]
        glow.startPoint = CGPoint(x: 0.5, y: 0)
        glow.endPoint = CGPoint(x: 0.5, y: 1)
        masked(glow, height: glowH)

        let line = CALayer()
        line.frame = CGRect(x: 0, y: y - 2, width: width, height: 4)
        line.backgroundColor = color.withAlphaComponent(0.75).cgColor
        line.shadowColor = color.cgColor
        line.shadowOpacity = 1
        line.shadowRadius = 10
        line.shadowOffset = .zero
        line.shadowPath = CGPath(rect: line.bounds, transform: nil)
        masked(line, height: 4)
    }

    /// Slack 창 테두리 깜빡임
    private func addRing(to root: CALayer, rect: NSRect, color: NSColor, t0: CFTimeInterval, hold: Double) {
        let ring = CAShapeLayer()
        ring.frame = root.bounds
        ring.path = CGPath(roundedRect: rect, cornerWidth: 14, cornerHeight: 14, transform: nil)
        ring.fillColor = nil
        ring.strokeColor = color.cgColor
        ring.lineWidth = 6
        ring.shadowColor = color.cgColor
        ring.shadowOpacity = 1
        ring.shadowRadius = 16
        ring.shadowOffset = .zero
        ring.opacity = 0
        root.addSublayer(ring)
        let a = CAKeyframeAnimation(keyPath: "opacity")
        a.values = [0, 1, 0.25, 1, 0.25, 1, 1, 0]
        a.keyTimes = [0, 0.08, 0.2, 0.32, 0.44, 0.56, 0.8, 1]
        a.beginTime = t0
        a.duration = hold + 0.6
        a.fillMode = .both
        a.isRemovedOnCompletion = false
        ring.add(a, forKey: "pulse")
    }

    private func closeCard() {
        guard let p = card else { return }
        card = nil
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; p.animator().alphaValue = 0 },
                                             completionHandler: { p.orderOut(nil); p.close() })
    }

    /// 도착 지점 카드: 누가, 무엇을 + [닫기] [확인 — 이동]. 클릭할 수 있게 별도 패널로 띄운다.
    private func showCard(center: NSPoint, kind: Kind, title: String, subtitle: String, body: String,
                          color: NSColor, delay: Double, seconds: Double, gen: Int, onConfirm: @escaping () -> Void) {
        let w: CGFloat = 480, h: CGFloat = 186
        let panel = makePanel(NSRect(x: center.x - w / 2, y: center.y - h / 2, width: w, height: h), level: .screenSaver)
        let root = ClickView(frame: NSRect(x: 0, y: 0, width: w, height: h))   // 빈 곳 클릭은 무시
        let card = NSVisualEffectView(frame: root.bounds)
        root.addSubview(card)
        panel.contentView = root
        card.material = .hudWindow
        card.blendingMode = .behindWindow
        card.state = .active
        card.wantsLayer = true
        card.layer?.cornerRadius = 18
        card.layer?.masksToBounds = true
        card.layer?.borderWidth = 2
        card.layer?.borderColor = color.cgColor

        card.frame = root.bounds
        let stripe = NSView(frame: NSRect(x: 0, y: 0, width: 8, height: h))
        stripe.wantsLayer = true
        stripe.layer?.backgroundColor = color.cgColor
        card.addSubview(stripe)

        let tag = kind == .dm ? "✉️  개인 메시지 (DM)" : "@  나를 태그함"
        let head = label(tag, size: 14, weight: .bold, color: color)
        head.frame = NSRect(x: 26, y: h - 36, width: w - 44, height: 20)
        card.addSubview(head)
        let who = label(subtitle.isEmpty ? title : "\(title)  ·  \(subtitle)", size: 21, weight: .semibold)
        who.frame = NSRect(x: 26, y: h - 70, width: w - 44, height: 28)
        card.addSubview(who)
        let msg = label(body, size: 15, weight: .regular, color: .secondaryLabelColor, lines: 2)
        msg.frame = NSRect(x: 26, y: 58, width: w - 44, height: 44)
        card.addSubview(msg)

        let confirm = PillButton("확인 — 채널로 이동", color: color, filled: true,
                                 frame: NSRect(x: w - 18 - 170, y: 14, width: 170, height: 32)) { [weak self] in
            self?.closeCard()
            onConfirm()
        }
        card.addSubview(confirm)
        let close = PillButton("닫기", color: color, filled: false,
                               frame: NSRect(x: w - 18 - 170 - 10 - 72, y: 14, width: 72, height: 32)) { [weak self] in
            self?.closeCard()
        }
        card.addSubview(close)

        self.card = panel
        panel.alphaValue = 0
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, delay)) { [weak self] in
            guard let self, self.card === panel else { return }
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { $0.duration = 0.25; panel.animator().alphaValue = 1 }
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
                guard let self, self.card === panel else { return }
                self.closeCard()
            }
        }
    }
}

// MARK: - 그 밖의 활동: 모든 모니터 오른쪽 위 버블

final class BubblePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

class ClickView: NSView {
    var onClick: (() -> Void)?
    override func mouseDown(with event: NSEvent) { onClick?() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    // 안쪽 글자 칸이 클릭을 가로채지 않게, 가장 가까운 ClickView 가 받도록 한다
    override func hitTest(_ point: NSPoint) -> NSView? {
        var v = super.hitTest(point)
        while let cur = v, !(cur is ClickView) { v = cur.superview }
        return v
    }
}

/// 둥근 버튼 (비활성 패널에서도 첫 클릭에 반응하도록 ClickView 로 만든다)
final class PillButton: ClickView {
    init(_ title: String, color: NSColor, filled: Bool, frame: NSRect, action: @escaping () -> Void) {
        super.init(frame: frame)
        onClick = action
        wantsLayer = true
        layer?.cornerRadius = frame.height / 2
        layer?.backgroundColor = filled ? color.cgColor : NSColor.white.withAlphaComponent(0.14).cgColor
        let t = label(title, size: 13, weight: .semibold, color: filled ? .white : .labelColor)
        t.alignment = .center
        t.frame = NSRect(x: 4, y: (frame.height - 18) / 2, width: frame.width - 8, height: 18)
        addSubview(t)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

@MainActor
func makePanel(_ rect: NSRect, level: NSWindow.Level) -> NSPanel {
    let p = BubblePanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    p.isOpaque = false
    p.backgroundColor = .clear
    p.hasShadow = true
    p.level = level
    p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    p.hidesOnDeactivate = false
    p.isReleasedWhenClosed = false
    return p
}

@MainActor
final class BubbleCenter {
    private final class Bubble {
        var panels: [(screen: NSScreen, panel: NSPanel)] = []
        var alive = true
    }
    private var bubbles: [Bubble] = []   // 0 번이 가장 최근 (맨 위)
    private let size = NSSize(width: 370, height: 86)
    private let gap: CGFloat = 10
    private let margin: CGFloat = 14

    func show(title: String, subtitle: String, body: String, cfg: Config, onConfirm: @escaping () -> Void) {
        let b = Bubble()
        let screens = NSScreen.screens.filter { cfg.bubbleOnMainScreen || $0 != NSScreen.screens.first }
        for s in screens {
            // 버블 아무 곳이나 [확인]을 누르면 그 채널로 이동하고, 모든 모니터의 같은 버블을 닫는다
            let p = makeBubble(title: title, subtitle: subtitle, body: body) { [weak self, weak b] in
                onConfirm()
                if let self, let b { self.dismiss(b) }
            }
            b.panels.append((s, p))
        }
        bubbles.insert(b, at: 0)
        while bubbles.count > cfg.bubbleMax, let last = bubbles.last { dismiss(last, animated: false) }
        layout(cfg: cfg, newest: b)
        DispatchQueue.main.asyncAfter(deadline: .now() + cfg.bubbleSeconds) { [weak self, weak b] in
            if let self, let b { self.dismiss(b) }
        }
    }

    private var lastCfg = Config()

    private func frame(for s: NSScreen, index: Int, cfg: Config) -> NSRect {
        let vf = s.visibleFrame
        let extra: CGFloat = (s == NSScreen.screens.first) ? CGFloat(cfg.mainScreenBubbleOffset) : 0
        let top = vf.maxY - margin - extra
        return NSRect(x: vf.maxX - size.width - margin,
                      y: top - size.height - CGFloat(index) * (size.height + gap),
                      width: size.width, height: size.height)
    }

    private func layout(cfg: Config, newest: Bubble?) {
        lastCfg = cfg
        for (i, b) in bubbles.enumerated() {
            for (s, p) in b.panels {
                let f = frame(for: s, index: i, cfg: cfg)
                if b === newest {
                    p.setFrame(f.offsetBy(dx: 30, dy: 0), display: false)
                    p.alphaValue = 0
                    p.orderFrontRegardless()
                    NSAnimationContext.runAnimationGroup { ctx in
                        ctx.duration = 0.25
                        p.animator().setFrame(f, display: true)
                        p.animator().alphaValue = 1
                    }
                } else {
                    NSAnimationContext.runAnimationGroup { ctx in
                        ctx.duration = 0.2
                        p.animator().setFrame(f, display: true)
                    }
                }
            }
        }
    }

    private func dismiss(_ b: Bubble, animated: Bool = true) {
        guard b.alive else { return }
        b.alive = false
        bubbles.removeAll { $0 === b }
        for (_, p) in b.panels {
            if animated {
                NSAnimationContext.runAnimationGroup({ $0.duration = 0.3; p.animator().alphaValue = 0 },
                                                     completionHandler: { p.orderOut(nil); p.close() })
            } else {
                p.orderOut(nil)
                p.close()
            }
        }
        layout(cfg: lastCfg, newest: nil)
    }

    private func makeBubble(title: String, subtitle: String, body: String, onClick: @escaping () -> Void) -> NSPanel {
        let p = makePanel(NSRect(origin: .zero, size: size), level: .statusBar)
        let root = ClickView(frame: NSRect(origin: .zero, size: size))
        root.onClick = onClick
        let fx = NSVisualEffectView(frame: root.bounds)
        fx.material = .hudWindow
        fx.blendingMode = .behindWindow
        fx.state = .active
        fx.wantsLayer = true
        fx.layer?.cornerRadius = 16
        fx.layer?.masksToBounds = true
        root.addSubview(fx)

        let icon = NSImageView(frame: NSRect(x: 14, y: (size.height - 38) / 2, width: 38, height: 38))
        icon.image = slackIcon()
        fx.addSubview(icon)
        let x: CGFloat = 64, btnW: CGFloat = 52, w = size.width - x - 14 - btnW - 8
        let t = label(subtitle.isEmpty ? title : "\(title)  ·  \(subtitle)", size: 13, weight: .semibold)
        t.frame = NSRect(x: x, y: size.height - 32, width: w, height: 18)
        fx.addSubview(t)
        let m = label(body, size: 12, weight: .regular, color: .secondaryLabelColor, lines: 2)
        m.frame = NSRect(x: x, y: 12, width: w, height: 36)
        fx.addSubview(m)
        let ok = PillButton("확인", color: .controlAccentColor, filled: true,
                            frame: NSRect(x: size.width - 14 - btnW, y: (size.height - 28) / 2, width: btnW, height: 28),
                            action: onClick)
        fx.addSubview(ok)
        p.contentView = root
        return p
    }
}

// MARK: - 앱

@MainActor
final class App: NSObject, NSApplicationDelegate {
    private var status: NSStatusItem!
    private var stateItem: NSMenuItem!
    private var pauseItem: NSMenuItem!
    private let watcher = Watcher()
    private let sweep = Sweep()
    private let bubbles = BubbleCenter()
    private var cfg = Config.load()
    private var cfgStamp: Date?
    private var timer: Timer?
    private var paused = false
    private var lastLoggedError: String?
    let demo: String?

    init(demo: String?) {
        self.demo = demo
        super.init()
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        if let demo {
            // 시험 모드: 감시하지 않고 효과만 한 번 보여 주고 끝낸다
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.runDemo(demo) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3 + max(cfg.sweepSeconds + cfg.cardSeconds, cfg.bubbleSeconds) + 1.5) {
                NSApp.terminate(nil)
            }
            return
        }
        setupMenu()
        cfgStamp = configStamp()
        log("시작 — 내 이름: \(cfg.myNames), 모니터 \(NSScreen.screens.count)개")
        timer = Timer.scheduledTimer(withTimeInterval: cfg.pollInterval, repeats: true) { _ in
            MainActor.assumeIsolated { self.tick() }
        }
        tick()
    }

    private func configStamp() -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: configPath))?[.modificationDate] as? Date
    }

    private func tick() {
        let stamp = configStamp()
        if stamp != cfgStamp {
            cfgStamp = stamp
            let old = cfg.pollInterval
            cfg = Config.load()
            log("설정 다시 읽음 — 내 이름: \(cfg.myNames)")
            if cfg.pollInterval != old {
                timer?.invalidate()
                timer = Timer.scheduledTimer(withTimeInterval: cfg.pollInterval, repeats: true) { _ in
                    MainActor.assumeIsolated { self.tick() }
                }
            }
        }
        let notes = watcher.poll()
        if let e = watcher.lastError {
            if e != lastLoggedError { log("오류: \(e)"); lastLoggedError = e }
            setState("⚠️ 알림 기록을 못 읽음 — 전체 디스크 접근 권한 필요", symbol: "exclamationmark.triangle")
            return
        }
        lastLoggedError = nil
        setState(paused ? "일시정지 중" : "감시 중", symbol: paused ? "bell.slash" : "bell.badge")
        for n in notes { handle(n) }
    }

    private func handle(_ n: SlackNote) {
        let (kind, why) = classify(n, cfg)
        let bodyLog = cfg.logBodyChars > 0 ? String(n.body.prefix(cfg.logBodyChars)) : "(생략)"
        let extra = n.extra.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: " ")
        log("[\(kind.rawValue)] \(why) | 제목=\(n.title) | 부제=\(n.subtitle) | 본문=\(bodyLog) | \(extra)")
        if paused { return }
        if cfg.quietWhenSlackFrontmost,
           NSWorkspace.shared.frontmostApplication?.bundleIdentifier == slackBundleID {
            log("  → Slack 을 보고 있어 띄우지 않음")
            return
        }
        present(kind: kind, note: n, demo: false)
    }

    private func present(kind: Kind, note n: SlackNote, demo: Bool) {
        let t = target(for: n, kind: kind)
        let go: () -> Void = { [weak self] in
            guard let self else { return }
            if demo {
                // 시험 알림의 채널은 실제로 없으니 Slack 만 앞으로 가져온다
                log("시험 [확인] — 실제라면 이동: 채널ID=\(t.channelID ?? "없음"), 이름=\(t.switchName)")
                activateSlack()
            } else {
                openInSlack(t, cfg: self.cfg)
            }
        }
        switch kind {
        case .mention, .dm:
            sweep.run(kind: kind, title: n.title, subtitle: n.subtitle, body: n.body, cfg: cfg, onConfirm: go)
        case .activity:
            bubbles.show(title: n.title, subtitle: n.subtitle, body: n.body, cfg: cfg, onConfirm: go)
        }
    }

    private func runDemo(_ what: String) {
        func note(_ title: String, _ subtitle: String, _ body: String) -> SlackNote {
            SlackNote(uuid: UUID().uuidString, title: title, subtitle: subtitle, body: body)
        }
        switch what {
        case "dm":
            present(kind: .dm, note: note("홍길동", "", "잠깐 시간 되세요? 오늘 회의 자료 관련해서 여쭤볼 게 있어요."), demo: true)
        case "activity":
            present(kind: .activity, note: note("#general", "스레드 답글", "김철수: 내일 배포 일정은 오전 10시로 확정했습니다."), demo: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                self.present(kind: .activity, note: note("홍길동, 김철수", "", "단체 DM 시험 메시지입니다."), demo: true)
            }
        default:
            let me = cfg.myNames.first ?? "나"
            present(kind: .mention, note: note("#연구-공유", "", "김철수: @\(me) 이 실험 결과 한 번 봐 주실 수 있을까요?"), demo: true)
        }
    }

    // 메뉴 막대

    private func setupMenu() {
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        stateItem = NSMenuItem(title: "감시 중", action: nil, keyEquivalent: "")
        stateItem.isEnabled = false
        menu.addItem(stateItem)
        menu.addItem(.separator())
        menu.addItem(item("시험: 태그 효과", #selector(demoMention)))
        menu.addItem(item("시험: DM 효과", #selector(demoDM)))
        menu.addItem(item("시험: 활동 버블", #selector(demoActivity)))
        menu.addItem(.separator())
        pauseItem = item("일시정지", #selector(togglePause))
        menu.addItem(pauseItem)
        menu.addItem(item("설정 파일 열기", #selector(openConfig)))
        menu.addItem(item("로그 열기", #selector(openLog)))
        menu.addItem(item("전체 디스크 접근 권한 설정 열기", #selector(openPrivacy)))
        menu.addItem(.separator())
        menu.addItem(item("종료", #selector(quit)))
        status.menu = menu
        setState("감시 중", symbol: "bell.badge")
    }

    private func item(_ title: String, _ sel: Selector) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: sel, keyEquivalent: "")
        i.target = self
        return i
    }

    private var lastState = ""
    private func setState(_ text: String, symbol: String) {
        guard text != lastState, status != nil else { return }
        lastState = text
        stateItem.title = text
        status.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "SlackAlert")
    }

    @objc private func demoMention() { runDemo("mention") }
    @objc private func demoDM() { runDemo("dm") }
    @objc private func demoActivity() { runDemo("activity") }
    @objc private func togglePause() {
        paused.toggle()
        pauseItem.state = paused ? .on : .off
        log(paused ? "일시정지" : "다시 시작")
        tick()
    }
    @objc private func openConfig() { NSWorkspace.shared.open(URL(fileURLWithPath: configPath)) }
    @objc private func openLog() { NSWorkspace.shared.open(URL(fileURLWithPath: logPath)) }
    @objc private func openPrivacy() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
    }
    @objc private func quit() {
        log("종료")
        exit(0)   // 정상 종료(0)면 LaunchAgent 가 다시 띄우지 않는다
    }
}

// MARK: - 시작

let args = CommandLine.arguments
var demoArg: String?
if let i = args.firstIndex(of: "--demo") { demoArg = i + 1 < args.count ? args[i + 1] : "mention" }

if demoArg == nil {
    // 이미 떠 있으면 하나만 둔다
    let me = Bundle.main.bundleIdentifier ?? ""
    let others = NSRunningApplication.runningApplications(withBundleIdentifier: me)
        .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
    if !me.isEmpty && !others.isEmpty { exit(0) }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = MainActor.assumeIsolated { App(demo: demoArg) }
app.delegate = delegate
app.run()
