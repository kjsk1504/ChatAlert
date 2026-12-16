// ChatAlert — Slack·카카오톡·Discord·채팅+ 알림을 여러 모니터에 눈에 띄게 다시 보여 주는 메뉴 막대 앱
//
// 동작:
//   1. macOS 알림 기록(usernoted DB)에서 지켜보는 앱(NoteApp)의 알림만 주기적으로 읽는다.
//   2. 알림을 분류한다.
//      - 나를 @태그 / 1:1 DM  → 그 앱 창까지 모니터를 가로지르는 빛줄기 + 도착 카드 (Slack·채팅+ 는 왼쪽으로, 카카오톡·Discord 는 오른쪽으로)
//      - 그 밖의 활동           → 모든 모니터 오른쪽 위에 버블
//      색은 앱마다 다르다 (Slack 흰색, 카카오톡 노란색, Discord 보라색, 채팅+ 파란색 — 설정으로 바꿀 수 있다).
//   3. 분류 근거와 알림 원본 필드는 ~/Library/Logs/ChatAlert.log 에 남겨 규칙을 다듬을 수 있게 한다.
//
// 설정: ~/.config/chat-alert/config.json (바뀌면 자동으로 다시 읽는다)
// 시험: ChatAlert --demo [slack|kakao|discord|chatplus-]mention|dm|activity

import AppKit
import QuartzCore
import SQLite3

let home = NSHomeDirectory()
let configPath = home + "/.config/chat-alert/config.json"
let logPath = home + "/Library/Logs/ChatAlert.log"
let notifDBPath = home + "/Library/Group Containers/group.com.apple.usernoted/db2/db"

// MARK: - 지켜보는 앱

/// 알림을 다시 보여 줄 앱.
/// 알림 DB 의 `app.identifier` 는 앱이 등록한 그대로 적히는데 소문자인 경우가 있다
/// (실측: Discord 는 `com.hnc.discord`). 그래서 DB 비교는 늘 소문자로 하고,
/// 앱을 띄우거나 아이콘을 읽을 때는 아래 정규 표기 번들 ID 를 쓴다.
enum NoteApp: String, CaseIterable {
    case slack, kakao, discord
    case chatplus   // 채팅+(SKT 문자·RCS 앱 ChattingPlus, 2026-12-11 추가)

    var bundleID: String {
        switch self {
        case .slack: return "com.tinyspeck.slackmacgap"
        case .kakao: return "com.kakao.KakaoTalkMac"
        case .discord: return "com.hnc.Discord"
        case .chatplus: return "com.sktelecom.torchlight"
        }
    }

    /// 사람에게 보여 줄 이름
    var label: String {
        switch self {
        case .slack: return "Slack"
        case .kakao: return "카카오톡"
        case .discord: return "Discord"
        case .chatplus: return "채팅+"
        }
    }

    /// 빛줄기·카드·버블 강조색 기본값
    var defaultColor: String {
        switch self {
        case .slack: return "#FFFFFF"
        case .kakao: return "#FEE500"
        case .discord: return "#9B6BFF"
        case .chatplus: return "#3B7CF3"      // 채팅+ 앱 아이콘의 파란색
        }
    }

    /// 빛줄기가 흐르는 방향 기본값 — Slack 은 왼쪽으로, 카카오톡·Discord 는 오른쪽으로(2026-11-25 사용자 지시).
    /// 채팅+ 는 왼쪽으로 둬 양쪽에 두 앱씩 나눈다(같은 방향인 Slack 과는 색으로 가른다).
    /// 앱마다 방향이 달라 빛줄기만 보고도 어느 앱인지 알 수 있다.
    var defaultSweepLeft: Bool {
        switch self {
        case .slack, .chatplus: return true
        case .kakao, .discord: return false
        }
    }

    /// 1:1 대화를 가리키는 말 (카드 머리글)
    var dmLabel: String {
        switch self {
        case .slack: return "개인 메시지 (DM)"
        case .kakao: return "카카오톡 메시지"
        case .discord: return "다이렉트 메시지 (DM)"
        case .chatplus: return "문자 메시지"
        }
    }

    /// 카드 [확인] 버튼 문구
    var confirmLabel: String {
        switch self {
        case .slack: return "확인 — Slack 열기"
        case .kakao: return "확인 — 카카오톡 열기"
        case .discord: return "확인 — Discord 열기"
        case .chatplus: return "확인 — 채팅+ 열기"
        }
    }

    static func from(dbIdentifier id: String) -> NoteApp? {
        let low = id.lowercased()
        return allCases.first { $0.bundleID.lowercased() == low }
    }
}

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
    // 앱별 강조색. 예전 설정 키 sweepColor 는 더 읽지 않는다 — 앱별 색을 덮어 버리기 때문이다.
    var appColors: [NoteApp: String] = Dictionary(uniqueKeysWithValues: NoteApp.allCases.map { ($0, $0.defaultColor) })
    // 앱별 빛줄기 방향: true 면 왼쪽으로(오른쪽 끝 모니터에서 출발), false 면 오른쪽으로(왼쪽 끝에서 출발)
    var sweepLeft: [NoteApp: Bool] = Dictionary(uniqueKeysWithValues: NoteApp.allCases.map { ($0, $0.defaultSweepLeft) })
    var bubbleSeconds = 7.0               // 버블이 떠 있는 시간(초)
    var bubbleMax = 4                     // 모니터마다 동시에 보일 버블 수
    var bubbleOnMainScreen = true         // 주 모니터(macOS 배너가 뜨는 곳)에도 버블을 띄울지
    var mainScreenBubbleOffset = 96.0     // 주 모니터에서는 macOS 배너 아래로 내린다
    var dmTitleHeuristic = true           // Slack: 채널 ID 를 못 찾으면 제목 모양으로 1:1 DM 을 추정
    var discordChannelHeuristic = true    // Discord: 제목의 (#채널) 표시로 서버 채널을 가려냄
    var kakaoMutedBubble = true           // 카카오톡: 알림 없이 Dock 배지만 늘면(알림 꺼진 채팅방) 버블을 띄움
    var kakaoMutedWaitSeconds = 8.0       // 배지가 는 뒤 그만큼 기다려도 알림이 없으면 알림 꺼진 방으로 봄
                                          // (알림 기록이 배지보다 5초쯤 늦게 들어오는 때가 있어 넉넉히 둔다)
    // 버블·카드에 보낸 사람·방 이름·본문을 보이지 않고 '새 메시지가 왔습니다'만 띄울 앱(2026-11-25 사용자 지시)
    // 채팅+ 도 개인 문자(인증번호 포함)라 카카오톡과 같이 숨긴다(2026-12-11)
    var hideContentApps: Set<NoteApp> = [.kakao, .discord, .chatplus]
    var quietWhenAppFrontmost = false     // true 면 그 앱을 보고 있을 때 띄우지 않음
    var logBodyChars = 60                 // 로그에 남길 본문 글자 수(0 이면 안 남김)
    var cardSeconds = 15.0                // 태그·DM 카드([확인]·[닫기])가 남아 있는 시간(초)
    var teamID = ""                       // 비우면 Slack 로컬 설정(root-state.json)에서 찾는다

    /// 앱 강조색 (설정값이 색으로 안 읽히면 기본색)
    func color(for app: NoteApp) -> NSColor {
        NSColor(hex: appColors[app] ?? app.defaultColor) ?? NSColor(hex: app.defaultColor) ?? .white
    }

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
        if let v = j["appColors"] as? [String: Any] {
            for (k, x) in v {
                guard let app = NoteApp(rawValue: k.lowercased()), let s = x as? String else { continue }
                c.appColors[app] = s
            }
        }
        // "sweepDirections": {"slack": "left", "kakao": "right", ...}
        if let v = j["sweepDirections"] as? [String: Any] {
            for (k, x) in v {
                guard let app = NoteApp(rawValue: k.lowercased()), let d = (x as? String)?.lowercased(),
                      d == "left" || d == "right" else { continue }
                c.sweepLeft[app] = (d == "left")
            }
        }
        if let v = num("bubbleSeconds") { c.bubbleSeconds = max(1, v) }
        if let v = num("bubbleMax") { c.bubbleMax = max(1, Int(v)) }
        if let v = j["bubbleOnMainScreen"] as? Bool { c.bubbleOnMainScreen = v }
        if let v = num("mainScreenBubbleOffset") { c.mainScreenBubbleOffset = v }
        if let v = j["dmTitleHeuristic"] as? Bool { c.dmTitleHeuristic = v }
        if let v = j["discordChannelHeuristic"] as? Bool { c.discordChannelHeuristic = v }
        if let v = j["kakaoMutedBubble"] as? Bool { c.kakaoMutedBubble = v }
        if let v = j["kakaoMutedWaitSeconds"] as? Double { c.kakaoMutedWaitSeconds = v }
        if let v = j["hideContent"] as? [String] { c.hideContentApps = Set(v.compactMap { NoteApp(rawValue: $0.lowercased()) }) }
        // 예전 키(Slack 전용 이름)도 그대로 받아 준다
        if let v = j["quietWhenSlackFrontmost"] as? Bool { c.quietWhenAppFrontmost = v }
        if let v = j["quietWhenAppFrontmost"] as? Bool { c.quietWhenAppFrontmost = v }
        if let v = num("logBodyChars") { c.logBodyChars = max(0, Int(v)) }
        if let v = num("cardSeconds") { c.cardSeconds = max(3, v) }
        if let v = j["teamID"] as? String { c.teamID = v }
        return c
    }
}

// MARK: - 알림 기록 읽기

struct AlertNote {
    var uuid: String
    var app: NoteApp = .slack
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

    func poll() -> [AlertNote] {
        var db: OpaquePointer?
        let rc = sqlite3_open_v2(notifDBPath, &db, SQLITE_OPEN_READONLY, nil)
        defer { sqlite3_close(db) }
        guard rc == SQLITE_OK else {
            lastError = "알림 기록 열기 실패(\(rc)): " + String(cString: sqlite3_errmsg(db))
            return []
        }
        sqlite3_busy_timeout(db, 300)
        // 식별자는 앱이 등록한 대소문자가 그대로 남으므로 lower() 로 맞춘다
        let apps = NoteApp.allCases
        let holes = apps.map { _ in "?" }.joined(separator: ", ")
        let sql = """
        SELECT hex(r.uuid), r.data, COALESCE(r.delivered_date, r.request_date, 0) AS t, lower(a.identifier)
        FROM record r JOIN app a ON a.app_id = r.app_id
        WHERE lower(a.identifier) IN (\(holes)) AND COALESCE(r.delivered_date, r.request_date, 0) >= ?
        ORDER BY t
        """
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else {
            lastError = "알림 기록 읽기 실패: " + String(cString: sqlite3_errmsg(db))
            return []
        }
        defer { sqlite3_finalize(st) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, a) in apps.enumerated() {
            sqlite3_bind_text(st, Int32(i + 1), a.bundleID.lowercased(), -1, transient)
        }
        sqlite3_bind_double(st, Int32(apps.count + 1), since)

        var out: [AlertNote] = []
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
            let ident = sqlite3_column_text(st, 3).map { String(cString: $0) } ?? ""
            guard let app = NoteApp.from(dbIdentifier: ident) else { continue }
            guard let blob = sqlite3_column_blob(st, 1) else { continue }
            let data = Data(bytes: blob, count: Int(sqlite3_column_bytes(st, 1)))
            if let n = Watcher.parse(uuid: uuid, app: app, data: data) { out.append(n) }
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

    static func parse(uuid: String, app: NoteApp, data: Data) -> AlertNote? {
        guard let root = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else { return nil }
        let req = root["req"] as? [String: Any] ?? [:]
        var n = AlertNote(uuid: uuid, app: app)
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

func classify(_ n: AlertNote, _ cfg: Config) -> (Kind, String) {
    let text = [n.title, n.subtitle, n.body].joined(separator: "\n").lowercased()
    // 내 이름·내 ID 가 보이면 앱과 무관하게 태그로 본다.
    // 사용자 ID 는 제목·부제·본문에서만 찾는다 (식별자 쪽에는 받는 사람으로 늘 들어 있을 수 있다)
    for id in cfg.myUserIDs where !id.isEmpty {
        if text.contains(id.lowercased()) { return (.mention, "본문에 \(id)") }
    }
    for name in cfg.myNames where !name.isEmpty {
        let low = name.lowercased()
        if text.contains("@" + low) { return (.mention, "본문에 @\(name)") }
        // Discord·카카오톡·채팅+ 는 멘션을 꼭 @ 로 적지 않으므로 이름만 있어도 태그로 본다
        if n.app != .slack && text.contains(low) { return (.mention, "본문에 내 이름 '\(name)'") }
    }
    switch n.app {
    case .slack: return classifySlack(n, cfg)
    case .discord: return classifyDiscord(n, cfg)
    case .kakao: return classifyKakao(n, cfg)
    case .chatplus: return classifyChatPlus(n, cfg)
    }
}

func classifySlack(_ n: AlertNote, _ cfg: Config) -> (Kind, String) {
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

/// Discord: 서버 채널 메시지는 버블, DM·그룹 DM 은 빛줄기.
/// 근거(추측): Discord 데스크톱은 서버 채널 알림 제목을 "보낸사람 (#채널, 서버)" 꼴로 만들고
/// DM 은 보낸 사람 이름만 넣는다. 실제 알림 샘플을 아직 못 봤으므로 제목의 채널 표시(#)만 본다.
/// 로그에 제목·부제·본문·원본 필드가 다 남으니 형식이 다르면 그걸 보고 고치면 된다.
func classifyDiscord(_ n: AlertNote, _ cfg: Config) -> (Kind, String) {
    guard cfg.discordChannelHeuristic else { return (.dm, "Discord 추정 끔 → 모두 DM 취급") }
    let head = n.title + " " + n.subtitle
    if head.contains("(#") { return (.activity, "제목에 서버 채널 표시 '(#'") }
    if n.title.hasPrefix("#") { return (.activity, "제목이 '#' 로 시작(채널)") }
    // @everyone·@here 는 나를 부른 것이 아니라 공지라 버블로 둔다
    let low = n.body.lowercased()
    if low.contains("@everyone") || low.contains("@here") { return (.activity, "본문에 @everyone/@here") }
    return (.dm, "제목에 채널 표시 없음 → DM 추정")
}

/// 카카오톡: 개인·단톡을 가르지 않고 '알림 허용' 여부로 나눈다(2026-11-25 사용자 지시).
/// 카카오톡은 알림을 꺼 둔 채팅방에서는 macOS 알림을 아예 보내지 않는다(멘션·키워드 알림만 예외).
/// 그래서 알림 기록에 들어온 카카오톡 알림은 모두 '알림 허용 채팅방'(또는 멘션·키워드)이고 빛줄기로 띄운다.
/// 알림 꺼진 채팅방의 메시지는 알림이 없으니 여기로 오지 않는다 — Dock 배지 증가로 따로 잡는다
/// (`App.kakaoBadgeChanged`, 버블).
func classifyKakao(_ n: AlertNote, _ cfg: Config) -> (Kind, String) {
    return (.dm, "알림 허용 채팅방")
}

/// 채팅+(문자·RCS): 나에게 온 문자라 기본은 빛줄기.
/// 다만 광고 문자는 법(정보통신망법 제50조)상 본문이 "(광고)" 로 시작해야 하므로 그것만 버블로 내린다.
/// 실측 알림(2026-12-09): 제목=보낸 사람 이름(연락처에 없으면 번호), 부제 없음, 본문=문자 내용,
/// 식별자 iden="/main/tel:+82114,…"(대화 상대 번호). 단체 대화 형식은 아직 못 봤다 — 로그 원본 필드로 맞춘다.
func classifyChatPlus(_ n: AlertNote, _ cfg: Config) -> (Kind, String) {
    // "[Web발신]" 같은 머리말이 앞에 붙는 때가 있어 맨 앞 15자 안에서 찾는다
    let head = n.body.trimmingCharacters(in: .whitespacesAndNewlines).prefix(15)
    if head.contains("(광고)") || head.contains("[광고]") {
        return (.activity, "광고 문자(본문이 '(광고)'로 시작)")
    }
    return (.dm, "문자 메시지")
}

// MARK: - 채널로 이동

/// [확인]을 누르면 갈 곳
struct AlertTarget {
    var app: NoteApp
    var channelID: String?    // Slack: 알림 식별자에서 찾은 채널 ID
    var switchName: String    // Slack: 채널 ID 가 없을 때 빠른 전환(⌘K)에 입력할 이름
    var url: URL?             // 알림 안에 바로 열 수 있는 주소가 있을 때 (Discord 등)
}

/// 알림 원본 필드에서 바로 열 수 있는 주소를 찾는다 (Discord 가 채널 주소를 넣어 주는 경우)
func deepLink(in n: AlertNote) -> URL? {
    let prefixes: [String]
    switch n.app {
    case .discord: prefixes = ["discord://", "https://discord.com/channels/", "https://discordapp.com/channels/"]
    case .kakao: prefixes = ["kakaotalk://"]
    case .chatplus: prefixes = ["chattingplus://"]   // 앱이 등록한 스킴. 알림에 실린 것은 아직 못 봤다
    case .slack: prefixes = []          // Slack 은 채널 ID 로 주소를 직접 만든다
    }
    guard !prefixes.isEmpty else { return nil }
    for v in ([n.iden, n.thread] + Array(n.extra.values)) {
        let s = v.trimmingCharacters(in: .whitespacesAndNewlines)
        if prefixes.contains(where: { s.hasPrefix($0) }), let u = URL(string: s) { return u }
    }
    return nil
}

func target(for n: AlertNote, kind: Kind) -> AlertTarget {
    let ids = ([n.iden, n.thread] + Array(n.extra.values)).joined(separator: " ")
    let head = n.title + " " + n.subtitle
    var name = n.title
    if let r = head.range(of: "#[^\\s,·]+", options: .regularExpression) {
        name = String(head[r].dropFirst())          // "#연구-공유" → "연구-공유"
    } else if kind == .dm || n.title.contains(",") {
        name = n.title                               // DM·단체 DM 은 보낸 사람 이름
    }
    return AlertTarget(app: n.app,
                       channelID: n.app == .slack ? slackChannelID(in: ids) : nil,
                       switchName: name,
                       url: deepLink(in: n))
}

/// 알림이 가리키는 대화를 해당 앱에서 연다
@MainActor
func openTarget(_ t: AlertTarget, cfg: Config) {
    // Slack 은 채널을 찾아가지 않고 Slack 창만 앞으로 가져와 포커스를 준다(2026-11-25 사용자 지시 —
    // 예전의 slack:// 주소·빠른 전환(⌘K) 입력은 느리고 자주 엉뚱한 데로 갔다).
    if t.app == .slack {
        log("이동: Slack 을 앞으로 가져옴")
        activateApp(.slack)
        return
    }
    // 알림 안에 바로 열 수 있는 주소가 있으면 그것부터 쓴다
    if let url = t.url {
        log("이동: \(url.absoluteString)")
        NSWorkspace.shared.open(url)
        return
    }
    // 카카오톡·Discord·채팅+ 는 특정 대화를 가리키는 공개 주소가 없어 앱만 앞으로 가져온다
    log("이동: \(t.app.label) 을(를) 앞으로 가져옴 (\(t.switchName))")
    bringForward(t.app)
}

/// [확인]으로 앱을 앞으로 가져온다. 채팅+ 는 마지막에 보던 대화가 그대로 뜨므로 기본 화면(대화 목록)으로 되돌린다
/// (2026-12-16 사용자 지시).
@MainActor
func bringForward(_ app: NoteApp) {
    activateApp(app)
    if app == .chatplus { ChatPlusHome.reset() }
}

/// 채팅+ 를 기본 화면(대화 목록, 열린 대화 없음)으로 되돌린다 — 손쉬운 사용(AX)으로 앱 안 버튼을 누른다.
/// 채팅+ 는 Flutter 앱이라 앱에 AXManualAccessibility 를 켜야 화면 요소가 AX 트리에 나온다.
/// 실측(2026-12-16, 채팅+ 1.6.0):
///   - 대화 영역 그룹의 설명(AXDescription)이 기본 화면이면 "선택된 대화가 없어요.", 대화가 열려 있으면 "이름⏎번호".
///   - 좁은 창(폭 384): 대화가 목록을 대신 차지하고 왼쪽 위(창 기준 x=10, y=42, 40×40)의 '<' 로 목록에 돌아간다.
///   - 넓은 창(폭 768, 목록+대화 2단): 대화 쪽에 '<' 가 없다. 목록 오른쪽 끝(x=364, y=42, 약 20×40)의 접기 버튼을
///     누르면 좁아지면서 선택이 풀린다 → 같은 버튼으로 다시 넓힌다(넓힌 직후는 "선택된 대화가 없어요.").
///   - 기본 화면은 '넓은 2단 + 대화 없음'으로 맞춘다(2026-12-16 사용자 지시) — 좁은 창이면 마지막에 넓힌다.
///   - 앱이 앞에 있지 않으면 누름이 바로 처리되지 않는다 → 앱이 앞으로 온 뒤에 누른다.
///   - Esc 키로는 대화가 닫히지 않는다.
@MainActor
enum ChatPlusHome {
    static let emptyPage = "선택된 대화가 없어요."

    private static func attr(_ e: AXUIElement, _ k: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, k as CFString, &v) == .success ? v : nil
    }
    private static func kids(_ e: AXUIElement) -> [AXUIElement] { (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] }
    private static func role(_ e: AXUIElement) -> String { attr(e, kAXRoleAttribute) as? String ?? "" }
    private static func frame(_ e: AXUIElement) -> CGRect {
        var p = CGPoint.zero, s = CGSize.zero
        if let v = attr(e, kAXPositionAttribute) { AXValueGetValue(v as! AXValue, .cgPoint, &p) }
        if let v = attr(e, kAXSizeAttribute) { AXValueGetValue(v as! AXValue, .cgSize, &s) }
        return CGRect(origin: p, size: s)
    }
    /// 창 루트 그룹 아래에서 설명이 붙은 첫 그룹 = 대화 영역(또는 빈 안내)
    private static func pageGroup(_ e: AXUIElement, depth: Int = 0) -> AXUIElement? {
        if depth > 0, role(e) == "AXGroup", let d = attr(e, kAXDescriptionAttribute) as? String, !d.isEmpty { return e }
        if depth > 40 { return nil }
        for c in kids(e) { if let f = pageGroup(c, depth: depth + 1) { return f } }
        return nil
    }
    /// 창 기준 위치·크기 조건에 맞는 첫 버튼
    private static func button(in e: AXUIElement, window w: CGRect, _ ok: (CGRect) -> Bool, depth: Int = 0) -> AXUIElement? {
        if role(e) == "AXButton" {
            let f = frame(e)
            if ok(f.offsetBy(dx: -w.minX, dy: -w.minY)) { return e }
        }
        if depth > 40 { return nil }
        for c in kids(e) { if let b = button(in: c, window: w, ok, depth: depth + 1) { return b } }
        return nil
    }
    /// 접기·펴기 버튼: 목록 오른쪽 끝의 가는 버튼
    private static func toggle(in e: AXUIElement, window w: CGRect) -> AXUIElement? {
        button(in: e, window: w) { r in r.width <= 30 && r.height >= 30 && r.minY < 100 && r.minX > 300 && r.minX < 420 }
    }

    /// 앱을 앞으로 가져온 직후 부른다. 0.3초마다 상태를 보고 한 단계씩 누른다(최대 약 4초).
    static func reset() {
        guard AXIsProcessTrusted() else {
            log("채팅+ 기본 화면: 손쉬운 사용 권한이 없어 건너뜀")
            return
        }
        step(attempt: 0, presses: 0)
    }

    private static var lastSeen = ""   // 마지막으로 본 상태(시간이 다 됐을 때 로그에 남긴다)

    private static func step(attempt: Int, presses: Int) {
        if attempt == 0 { lastSeen = "아직 못 봄" }
        // 누른 뒤에는 화면이 바뀔 시간을 넉넉히 준다 — 바뀌기 전에 또 누르면 두 번 뒤로 간다
        func again(_ presses: Int, wait: Double = 0.3) {
            guard attempt < 14 else {
                log("채팅+ 기본 화면: 시간 안에 되돌리지 못함 (누름 \(presses)번, 마지막 상태: \(lastSeen))")
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
                step(attempt: attempt + 1, presses: presses)
            }
        }
        guard let ra = NSRunningApplication.runningApplications(withBundleIdentifier: NoteApp.chatplus.bundleID).first else {
            lastSeen = "채팅+ 가 실행 중이 아님"
            return again(presses)
        }
        let ax = AXUIElementCreateApplication(ra.processIdentifier)
        AXUIElementSetMessagingTimeout(ax, 1.0)
        AXUIElementSetAttributeValue(ax, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        // 앱이 앞에 와야 Flutter 가 누름을 처리한다
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == ra.processIdentifier else {
            lastSeen = "채팅+ 가 앞에 오지 않음(맨 앞: \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"))"
            return again(presses)
        }
        let wins = (attr(ax, kAXWindowsAttribute) as? [AXUIElement]) ?? []
        guard let win = wins.first(where: { (attr($0, kAXTitleAttribute) as? String) == "채팅+" }) ?? wins.first,
              let root = kids(win).first(where: { role($0) == "AXGroup" }),
              let page = pageGroup(root) else {
            lastSeen = "화면 요소를 못 읽음"
            return again(presses)    // 화면 요소가 아직 안 만들어졌다
        }
        let wf = frame(win)
        let wide = wf.width > 500
        let desc = attr(page, kAXDescriptionAttribute) as? String ?? ""
        lastSeen = "\(desc == emptyPage ? "목록" : "대화 '" + String(desc.prefix(8)).replacingOccurrences(of: "\n", with: " ") + "'"), 폭 \(Int(wf.width))"
        if desc == emptyPage {
            // 좁은 창이면 2단으로 넓힌다(넓힌 직후도 대화 없음)
            if !wide, presses < 4, let t = toggle(in: root, window: wf) {
                log("채팅+ 기본 화면: [\(lastSeen)] 2단으로 넓힘")
                AXUIElementPerformAction(t, kAXPressAction as CFString)
                return again(presses + 1, wait: 0.7)
            }
            log(presses == 0 ? "채팅+ 기본 화면: 이미 기본 화면" : "채팅+ 기본 화면으로 되돌림 (누름 \(presses)번)")
            return
        }
        guard presses < 4 else {
            log("채팅+ 기본 화면: 4번 눌러도 돌아오지 않아 멈춤 (지금 화면: \(desc.prefix(20)))")
            return
        }
        let btn: AXUIElement?
        if wide {
            btn = toggle(in: root, window: wf)
        } else {
            // 좁은 창의 대화 화면: 왼쪽 위 '<'
            btn = button(in: page, window: wf) { r in r.minX < 30 && r.minY >= 25 && r.minY <= 70 && r.width >= 30 && r.width <= 50 }
        }
        guard let b = btn else {
            lastSeen += ", 누를 버튼 못 찾음"
            return again(presses)
        }
        log("채팅+ 기본 화면: [\(lastSeen)] \(wide ? "접기" : "'<'") 누름")
        AXUIElementPerformAction(b, kAXPressAction as CFString)
        again(presses + 1, wait: 0.7)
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

    /// 밝은 색인지 (상대 휘도 기준). 흰색 강조색은 밝은 배경에서 묻힌다.
    var isLight: Bool {
        guard let c = usingColorSpace(.sRGB) else { return false }
        return 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent > 0.62
    }

    /// 밝은 강조색일 때 형태가 묻히지 않게 둘러 줄 어두운 테두리색. 어두운 색이면 필요 없다(nil).
    var outlineColor: NSColor? { isLight ? NSColor.black.withAlphaComponent(0.55) : nil }

    /// 이 색을 배경으로 깔았을 때 읽히는 글자색
    var readableText: NSColor { isLight ? .black : .white }
}

func builtinScreen() -> NSScreen? {
    NSScreen.screens.first { s in
        guard let n = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
        return CGDisplayIsBuiltin(n.uint32Value) != 0
    }
}

/// 지금 화면에 보이는 그 앱 창 중 가장 큰 것의 위치(AppKit 전역 좌표, 원점 왼쪽 아래).
/// 창 위치·크기만 읽으므로 화면 기록 권한은 필요 없다.
func appWindowRect(_ app: NoteApp) -> NSRect? {
    let pids = Set(NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID).map { $0.processIdentifier })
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

/// 그 앱을 앞으로 가져온다. 떠 있지 않으면(창을 닫아 두었으면) 다시 띄운다.
/// 앱을 맨 앞으로 가져와 포커스를 준다. 실행 중이어도 `NSRunningApplication.activate()` 대신
/// `openApplication` 을 쓴다 — 이 앱은 뒤에 머무는 메뉴 막대 앱이라 macOS 14 이후의 '협조적 활성화'에서
/// activate() 가 무시될 수 있고, openApplication 은 다시 열기 이벤트도 보내 최소화·닫힌 창을 되살린다.
func activateApp(_ which: NoteApp) {
    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: which.bundleID) {
        NSRunningApplication.runningApplications(withBundleIdentifier: which.bundleID).first?.unhide()
        let conf = NSWorkspace.OpenConfiguration()
        conf.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: conf)
    } else {
        log("이동 실패: \(which.label)(\(which.bundleID)) 을(를) 찾지 못함")
    }
}

/// Dock 의 앱 아이콘 배지 글자를 읽는다. 배지가 없거나 그 앱이 Dock 에 없으면 "", Dock 을 못 읽으면 nil.
/// Dock 프로세스의 AX 트리: 앱 → AXList → AXApplicationDockItem(AXURL = 앱 경로, AXStatusLabel = 배지).
enum DockBadge {
    static func label(forBundleID id: String) -> String? {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first,
              let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
        let target = appURL.standardizedFileURL.path
        let root = AXUIElementCreateApplication(dock.processIdentifier)
        func attr(_ e: AXUIElement, _ k: String) -> CFTypeRef? {
            var v: CFTypeRef?
            return AXUIElementCopyAttributeValue(e, k as CFString, &v) == .success ? v : nil
        }
        guard let lists = attr(root, kAXChildrenAttribute) as? [AXUIElement] else { return nil }
        for list in lists {
            for item in (attr(list, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
                guard (attr(item, kAXSubroleAttribute) as? String) == "AXApplicationDockItem",
                      let url = attr(item, kAXURLAttribute) as? URL,
                      url.standardizedFileURL.path == target else { continue }
                return (attr(item, "AXStatusLabel") as? String) ?? ""
            }
        }
        return ""
    }
}

func appIcon(_ which: NoteApp) -> NSImage {
    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: which.bundleID) {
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

    func run(app: NoteApp, kind: Kind, title: String, subtitle: String, body: String, cfg: Config,
             onConfirm: @escaping () -> Void) {
        tearDown()
        closeCard()
        generation += 1
        let gen = generation
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }

        // 도착점: 보이는 그 앱의 창. 없으면 노트북 화면 가운데.
        let appWin = appWindowRect(app)
        let sorted = screens.sorted { $0.frame.minX < $1.frame.minX }
        let target: NSScreen = appWin.flatMap { r in sorted.first { $0.frame.contains(NSPoint(x: r.midX, y: r.midY)) } }
            ?? builtinScreen() ?? sorted.first!
        let ti = sorted.firstIndex(of: target) ?? 0
        // 방향은 앱마다 정해져 있다(Slack 왼쪽, 카카오톡·Discord 오른쪽). 왼쪽으로 가면 오른쪽 끝 모니터에서,
        // 오른쪽으로 가면 왼쪽 끝 모니터에서 출발해 앱 창까지 온다 (지금 배치: 왼쪽 노트북 · Dell · 오른쪽 MSI)
        let movingLeft = cfg.sweepLeft[app] ?? app.defaultSweepLeft
        let path = movingLeft ? Array(sorted[ti...]) : Array(sorted[...ti])
        let startX = movingLeft ? path.map { $0.frame.maxX }.max()! : path.map { $0.frame.minX }.min()!
        // 앱 창 가운데까지 들어가 카드와 만난다 (창이 화면을 꽉 채워도 빛이 보이도록)
        let endX: CGFloat = appWin?.midX ?? target.frame.midX

        let color = cfg.color(for: app)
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
                let y: CGFloat = (s == target && appWin != nil) ? appWin!.midY - s.frame.minY : s.frame.height / 2
                self.addTrail(to: root, width: s.frame.width, y: y, fromX: fromX, toX: toX, movingLeft: movingLeft,
                              color: color, t0: t0, dur: dur, hold: hold)
                self.addComet(to: root, y: y, fromX: fromX, toX: toX, movingLeft: movingLeft, color: color, t0: t0, dur: dur)
                if s == target {
                    let local = appWin.map { NSRect(x: $0.minX - s.frame.minX, y: $0.minY - s.frame.minY,
                                                    width: $0.width, height: $0.height) }
                    if let r = local {
                        // 창이 화면을 꽉 채우면 테두리가 화면 밖으로 나가므로 화면 안쪽으로 맞춘다
                        let screenBox = NSRect(origin: .zero, size: s.frame.size).insetBy(dx: 8, dy: 8)
                        let ring = r.insetBy(dx: -5, dy: -5).intersection(screenBox)
                        if !ring.isEmpty { self.addRing(to: root, rect: ring, color: color, t0: t0 + dur - 0.1, hold: hold) }
                    }
                    let center = appWin.map { NSPoint(x: $0.midX, y: $0.midY) } ?? NSPoint(x: s.frame.midX, y: s.frame.midY)
                    self.showCard(center: center, app: app, kind: kind, title: title, subtitle: subtitle, body: body,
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
        // 처음엔 빠르게, 도착 창에 다가가며 감속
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

    /// 빛의 머리: 밝은 점 + 색 꼬리.
    /// 강조색이 흰색처럼 밝으면 밝은 배경에서 형태가 묻히므로 어두운 테두리를 둘러 준다.
    private func addComet(to root: CALayer, y: CGFloat, fromX: CGFloat, toX: CGFloat, movingLeft: Bool,
                          color: NSColor, t0: CFTimeInterval, dur: Double) {
        let tailW: CGFloat = 620, h: CGFloat = 12
        let outline = color.outlineColor
        let box = CALayer()
        box.bounds = CGRect(x: 0, y: 0, width: tailW, height: 40)
        box.anchorPoint = CGPoint(x: movingLeft ? 0 : 1, y: 0.5)
        box.position = CGPoint(x: fromX, y: y)

        let tail = CAGradientLayer()
        tail.frame = CGRect(x: 0, y: (40 - h) / 2, width: tailW, height: h)
        tail.cornerRadius = h / 2
        let c = color.cgColor, clear = color.withAlphaComponent(0).cgColor
        // 밝은 강조색이면 머리 쪽을 흰색으로 더 밝힐 수 없으니 색 그대로 쓴다
        let hot = color.isLight ? c : NSColor.white.cgColor
        tail.colors = movingLeft ? [hot, c, clear] : [clear, c, hot]
        tail.locations = movingLeft ? [0, 0.12, 1] : [0, 0.88, 1]
        tail.startPoint = CGPoint(x: 0, y: 0.5)
        tail.endPoint = CGPoint(x: 1, y: 0.5)
        tail.shadowColor = outline?.cgColor ?? c
        tail.shadowOpacity = 1
        tail.shadowRadius = 22
        tail.shadowOffset = .zero
        tail.shadowPath = CGPath(roundedRect: tail.bounds, cornerWidth: h / 2, cornerHeight: h / 2, transform: nil)
        if let o = outline {
            tail.borderWidth = 1
            tail.borderColor = o.cgColor
        }
        box.addSublayer(tail)

        let head = CALayer()
        let d: CGFloat = 30
        head.frame = CGRect(x: movingLeft ? -d / 2 : tailW - d / 2, y: 20 - d / 2, width: d, height: d)
        head.cornerRadius = d / 2
        head.backgroundColor = color.isLight ? c : NSColor.white.cgColor
        head.shadowColor = outline?.cgColor ?? c
        head.shadowOpacity = 1
        head.shadowRadius = 26
        head.shadowOffset = .zero
        head.shadowPath = CGPath(ellipseIn: head.bounds, transform: nil)
        if let o = outline {
            head.borderWidth = 2
            head.borderColor = o.cgColor
        }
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
        let outline = color.outlineColor
        let glowH: CGFloat = 110
        let glow = CAGradientLayer()
        glow.frame = CGRect(x: 0, y: y - glowH / 2, width: width, height: glowH)
        glow.colors = [color.withAlphaComponent(0).cgColor, color.withAlphaComponent(0.22).cgColor,
                       color.withAlphaComponent(0).cgColor]
        glow.startPoint = CGPoint(x: 0.5, y: 0)
        glow.endPoint = CGPoint(x: 0.5, y: 1)
        masked(glow, height: glowH)

        // 밝은 강조색이면 지나간 선 뒤에 어두운 띠를 깔아 밝은 배경에서도 선이 보이게 한다
        if let o = outline {
            let shade = CALayer()
            shade.frame = CGRect(x: 0, y: y - 5, width: width, height: 10)
            shade.backgroundColor = o.cgColor
            shade.cornerRadius = 5
            masked(shade, height: 10)
        }

        let line = CALayer()
        line.frame = CGRect(x: 0, y: y - 2, width: width, height: 4)
        line.backgroundColor = color.withAlphaComponent(0.75).cgColor
        line.shadowColor = outline?.cgColor ?? color.cgColor
        line.shadowOpacity = 1
        line.shadowRadius = 10
        line.shadowOffset = .zero
        line.shadowPath = CGPath(rect: line.bounds, transform: nil)
        masked(line, height: 4)
    }

    /// 도착 앱 창의 테두리 깜빡임
    private func addRing(to root: CALayer, rect: NSRect, color: NSColor, t0: CFTimeInterval, hold: Double) {
        // 밝은 강조색이면 밑에 더 굵은 어두운 테두리를 깔아 밝은 창에서도 보이게 한다
        if let o = color.outlineColor {
            let back = CAShapeLayer()
            back.frame = root.bounds
            back.path = CGPath(roundedRect: rect, cornerWidth: 14, cornerHeight: 14, transform: nil)
            back.fillColor = nil
            back.strokeColor = o.cgColor
            back.lineWidth = 11
            back.opacity = 0
            root.addSublayer(back)
            let ba = CAKeyframeAnimation(keyPath: "opacity")
            ba.values = [0, 1, 0.25, 1, 0.25, 1, 1, 0]
            ba.keyTimes = [0, 0.08, 0.2, 0.32, 0.44, 0.56, 0.8, 1]
            ba.beginTime = t0
            ba.duration = hold + 0.6
            ba.fillMode = .both
            ba.isRemovedOnCompletion = false
            back.add(ba, forKey: "pulse")
        }
        let ring = CAShapeLayer()
        ring.frame = root.bounds
        ring.path = CGPath(roundedRect: rect, cornerWidth: 14, cornerHeight: 14, transform: nil)
        ring.fillColor = nil
        ring.strokeColor = color.cgColor
        ring.lineWidth = 6
        ring.shadowColor = color.outlineColor?.cgColor ?? color.cgColor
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

    /// 도착 지점 카드: 어느 앱에서 누가, 무엇을 + [닫기] [확인 — 이동]. 클릭할 수 있게 별도 패널로 띄운다.
    private func showCard(center: NSPoint, app: NoteApp, kind: Kind, title: String, subtitle: String, body: String,
                          color: NSColor, delay: Double, seconds: Double, gen: Int, onConfirm: @escaping () -> Void) {
        let w: CGFloat = 480, h: CGFloat = 186
        var box = NSRect(x: center.x - w / 2, y: center.y - h / 2, width: w, height: h)
        // 앱 창이 화면 가장자리에 붙어 있으면 카드가 화면 밖으로 잘리므로 그 화면 안쪽으로 당긴다
        if let s = NSScreen.screens.first(where: { $0.frame.contains(center) })?.visibleFrame {
            box.origin.x = min(max(box.minX, s.minX + 12), s.maxX - w - 12)
            box.origin.y = min(max(box.minY, s.minY + 12), s.maxY - h - 12)
        }
        let panel = makePanel(box, level: .screenSaver)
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

        // 어느 앱의 알림인지 아이콘으로 바로 알 수 있게 한다
        let iconSize: CGFloat = 22
        let icon = NSImageView(frame: NSRect(x: 24, y: h - 37, width: iconSize, height: iconSize))
        icon.image = appIcon(app)
        card.addSubview(icon)

        let tag = (kind == .dm ? "✉️  " + app.dmLabel : "@  나를 태그함") + "  ·  " + app.label
        let head = label(tag, size: 14, weight: .bold, color: color)
        head.frame = NSRect(x: 24 + iconSize + 8, y: h - 36, width: w - 44 - iconSize - 8, height: 20)
        card.addSubview(head)
        let who = label(subtitle.isEmpty ? title : "\(title)  ·  \(subtitle)", size: 21, weight: .semibold)
        // 본문이 없으면(내용 숨김) 제목을 머리글과 버튼 사이 가운데로 내린다
        who.frame = NSRect(x: 26, y: body.isEmpty ? 90 : h - 70, width: w - 44, height: 28)
        card.addSubview(who)
        let msg = label(body, size: 15, weight: .regular, color: .secondaryLabelColor, lines: 2)
        msg.frame = NSRect(x: 26, y: 58, width: w - 44, height: 44)
        card.addSubview(msg)

        let confirm = PillButton(app.confirmLabel, color: color, filled: true,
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
        // 노란색·흰색처럼 밝은 강조색 위에서는 흰 글자가 안 보이므로 글자색을 뒤집는다
        let t = label(title, size: 13, weight: .semibold, color: filled ? color.readableText : .labelColor)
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

    /// 돌려주는 함수를 부르면 그 버블을 닫는다(이미 닫혔으면 아무 일도 없음)
    @discardableResult
    func show(app: NoteApp, title: String, subtitle: String, body: String, cfg: Config,
              onConfirm: @escaping () -> Void) -> () -> Void {
        let b = Bubble()
        let screens = NSScreen.screens.filter { cfg.bubbleOnMainScreen || $0 != NSScreen.screens.first }
        for s in screens {
            // 버블 아무 곳이나 [확인]을 누르면 그 대화로 이동하고, 모든 모니터의 같은 버블을 닫는다
            let p = makeBubble(app: app, color: cfg.color(for: app),
                               title: title, subtitle: subtitle, body: body) { [weak self, weak b] in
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
        return { [weak self, weak b] in if let self, let b { self.dismiss(b) } }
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

    private func makeBubble(app: NoteApp, color: NSColor, title: String, subtitle: String, body: String,
                            onClick: @escaping () -> Void) -> NSPanel {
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
        fx.layer?.borderWidth = 1.5
        fx.layer?.borderColor = color.withAlphaComponent(0.65).cgColor
        root.addSubview(fx)

        // 왼쪽 세로 줄무늬로 어느 앱인지 색으로 알린다
        let stripe = NSView(frame: NSRect(x: 0, y: 0, width: 5, height: size.height))
        stripe.wantsLayer = true
        stripe.layer?.backgroundColor = color.cgColor
        fx.addSubview(stripe)

        let icon = NSImageView(frame: NSRect(x: 14, y: (size.height - 38) / 2, width: 38, height: 38))
        icon.image = appIcon(app)
        fx.addSubview(icon)
        let x: CGFloat = 64, btnW: CGFloat = 52, w = size.width - x - 14 - btnW - 8
        let t = label(subtitle.isEmpty ? title : "\(title)  ·  \(subtitle)", size: 13, weight: .semibold)
        // 본문이 없으면(내용 숨김) 제목을 세로 가운데에 둔다
        t.frame = NSRect(x: x, y: body.isEmpty ? (size.height - 18) / 2 : size.height - 32, width: w, height: 18)
        fx.addSubview(t)
        let m = label(body, size: 12, weight: .regular, color: .secondaryLabelColor, lines: 2)
        m.frame = NSRect(x: x, y: 12, width: w, height: 36)
        fx.addSubview(m)
        let ok = PillButton("확인", color: color, filled: true,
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
    // 카카오톡 '알림 꺼진 채팅방' 감지: Dock 에서 읽은 카카오톡 배지 값과 마지막 카카오톡 알림 시각
    private var kakaoBadge: Int?
    private var badgeTimer: Timer?
    private var badgeReading = false
    private var lastKakaoNoteAt = Date.distantPast
    // 마지막 '알림 꺼진 채팅방' 버블을 닫는 함수와 띄운 시각 — 카카오톡 알림이 늦게 기록되면 거둔다
    private var mutedBubbleCloser: (close: () -> Void, at: Date)?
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
        log("시작 — 지켜보는 앱: \(watchedLabel), 내 이름: \(cfg.myNames), 모니터 \(NSScreen.screens.count)개")
        timer = Timer.scheduledTimer(withTimeInterval: cfg.pollInterval, repeats: true) { _ in
            MainActor.assumeIsolated { self.tick() }
        }
        tick()
        startKakaoBadgeWatch()
    }

    /// 카카오톡 Dock 아이콘의 배지(안 읽은 수)를 2초마다 직접 읽는다(손쉬운 사용 권한 필요).
    /// Dock 은 배지가 바뀌어도 AX 알림을 보내지 않아(실측) 주기적으로 읽는다. 첫 값은 기준점일 뿐 버블을 띄우지 않는다.
    private func startKakaoBadgeWatch() {
        guard cfg.kakaoMutedBubble else { return }
        if !AXIsProcessTrusted() {
            // 처음 한 번 macOS 권한 창을 띄운다. 권한을 주면 다음 읽기부터 저절로 동작한다.
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(opts)
            log("손쉬운 사용 권한이 없어 카카오톡 '알림 꺼진 방' 감지를 기다리는 중 — 시스템 설정에서 ChatAlert 를 켜 주세요")
        }
        badgeTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { _ in
            MainActor.assumeIsolated { self.pollKakaoBadge() }
        }
        pollKakaoBadge()
    }

    private func pollKakaoBadge() {
        guard !badgeReading, AXIsProcessTrusted() else { return }
        badgeReading = true
        DispatchQueue.global(qos: .utility).async {
            let label = DockBadge.label(forBundleID: NoteApp.kakao.bundleID)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.badgeReading = false
                    // nil 은 Dock 을 못 읽은 것 — 그때는 기준점을 바꾸지 않는다
                    if let label { self.kakaoBadgeChanged(Int(label) ?? 0) }
                }
            }
        }
    }

    /// 카카오톡 숫자가 늘었는데 그 무렵 카카오톡 알림이 없었다면 알림 꺼진 채팅방의 메시지로 보고
    /// 버블을 띄운다. 방 이름·내용은 알 수 없다.
    private func kakaoBadgeChanged(_ count: Int) {
        let previous = kakaoBadge
        kakaoBadge = count
        guard let previous, count > previous, cfg.kakaoMutedBubble else { return }
        let changedAt = Date()
        DispatchQueue.main.asyncAfter(deadline: .now() + cfg.kakaoMutedWaitSeconds) { [weak self] in
            guard let self else { return }
            // 배지가 늘기 조금 전(알림이 먼저 기록되는 경우)부터 지금까지 카카오톡 알림이 있었으면 그 알림 몫이다
            if self.lastKakaoNoteAt > changedAt.addingTimeInterval(-4) {
                log("[카카오톡/배지] \(previous)→\(count) — 같은 때 알림이 있어 넘어감")
                return
            }
            let added = count - previous
            log("[카카오톡/알림 꺼진 방] 배지 \(previous)→\(count), 알림 없음 → 버블")
            if self.paused { return }
            if self.cfg.quietWhenAppFrontmost,
               NSWorkspace.shared.frontmostApplication?.bundleIdentifier == NoteApp.kakao.bundleID { return }
            let close = self.bubbles.show(app: .kakao, title: "알림 꺼진 채팅방", subtitle: "",
                              body: "새 메시지 \(added)개 · 안 읽은 메시지 \(self.kakaoBadge ?? count)개",
                              cfg: self.cfg, onConfirm: { activateApp(.kakao) })
            self.mutedBubbleCloser = (close, Date())
        }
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
        setState(paused ? "일시정지 중" : "감시 중 — " + watchedLabel, symbol: paused ? "bell.slash" : "bell.badge")
        for n in notes { handle(n) }
    }

    private func handle(_ n: AlertNote) {
        if n.app == .kakao {
            lastKakaoNoteAt = Date()
            // 알림 기록이 배지보다 몇 초 늦게 들어오는 때가 있다(2026-11-25 실측 약 5초, 사진 첨부 알림).
            // 그새 '알림 꺼진 채팅방' 버블을 띄웠다면 잘못 본 것이니 거둔다.
            if let m = mutedBubbleCloser, Date().timeIntervalSince(m.at) < 20 {
                m.close()
                mutedBubbleCloser = nil
                log("[카카오톡/알림 꺼진 방] 알림이 늦게 들어와 버블을 거둠")
            }
        }
        let (kind, why) = classify(n, cfg)
        let bodyLog = cfg.logBodyChars > 0 ? String(n.body.prefix(cfg.logBodyChars)) : "(생략)"
        // 원본 필드를 그대로 남긴다 — 카카오톡·Discord 분류 규칙을 나중에 실제 알림으로 맞추기 위해
        let extra = n.extra.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: " ")
        log("[\(n.app.label)/\(kind.rawValue)] \(why) | 제목=\(n.title) | 부제=\(n.subtitle) | 본문=\(bodyLog) | \(extra)")
        if paused { return }
        if cfg.quietWhenAppFrontmost,
           NSWorkspace.shared.frontmostApplication?.bundleIdentifier?.lowercased() == n.app.bundleID.lowercased() {
            log("  → \(n.app.label) 을(를) 보고 있어 띄우지 않음")
            return
        }
        present(kind: kind, note: n, demo: false)
    }

    private func present(kind: Kind, note n: AlertNote, demo: Bool) {
        let t = target(for: n, kind: kind)
        let go: () -> Void = { [weak self] in
            guard let self else { return }
            if demo {
                // 시험 알림의 대화는 실제로 없으니 그 앱만 앞으로 가져온다
                log("시험 [확인] — 실제라면 이동: 앱=\(n.app.label), 채널ID=\(t.channelID ?? "없음"), 이름=\(t.switchName)")
                bringForward(n.app)
            } else {
                openTarget(t, cfg: self.cfg)
            }
        }
        // 내용을 숨기는 앱은 알림이 왔다는 것만 보인다(어느 앱인지는 아이콘·색·머리글로 안다)
        let hide = cfg.hideContentApps.contains(n.app)
        let title = hide ? "새 메시지가 왔습니다" : n.title
        let subtitle = hide ? "" : n.subtitle
        let body = hide ? "" : n.body
        switch kind {
        case .mention, .dm:
            sweep.run(app: n.app, kind: kind, title: title, subtitle: subtitle, body: body, cfg: cfg, onConfirm: go)
        case .activity:
            bubbles.show(app: n.app, title: title, subtitle: subtitle, body: body, cfg: cfg, onConfirm: go)
        }
    }

    /// 시험: "mention"·"dm"·"activity" 앞에 앱 이름을 붙일 수 있다 (예: "kakao-dm", "discord-activity")
    private func runDemo(_ what: String) {
        var app = NoteApp.slack
        var what = what
        for a in NoteApp.allCases where what.hasPrefix(a.rawValue + "-") {
            app = a
            what = String(what.dropFirst(a.rawValue.count + 1))
        }
        func note(_ title: String, _ subtitle: String, _ body: String) -> AlertNote {
            AlertNote(uuid: UUID().uuidString, app: app, title: title, subtitle: subtitle, body: body)
        }
        let me = cfg.myNames.first ?? "나"
        switch (what, app) {
        case ("dm", .kakao):
            present(kind: .dm, note: note("홍길동", "", "잠깐 시간 되세요? 오늘 회의 자료 관련해서 여쭤볼 게 있어요."), demo: true)
        case ("dm", .discord):
            present(kind: .dm, note: note("gildong", "", "서버 들어와 있어? 같이 볼 게 있는데"), demo: true)
        case ("dm", _):
            present(kind: .dm, note: note("홍길동", "", "잠깐 시간 되세요? 오늘 회의 자료 관련해서 여쭤볼 게 있어요."), demo: true)
        case ("activity", .kakao):
            // 카카오톡의 버블은 '알림 꺼진 채팅방'(배지만 는 경우)뿐이다
            present(kind: .activity, note: note("알림 꺼진 채팅방", "", "새 메시지 2개 · 안 읽은 메시지 5개"), demo: true)
        case ("dm", .chatplus):
            present(kind: .dm, note: note("홍길동", "", "오늘 저녁 7시에 정문에서 봬요."), demo: true)
        case ("activity", .chatplus):
            // 채팅+ 의 버블은 광고 문자뿐이다
            present(kind: .activity, note: note("1588-0000", "", "(광고) 이번 달 요금제 혜택 안내"), demo: true)
        case ("activity", .discord):
            present(kind: .activity, note: note("chulsoo (#공지, 연구 서버)", "", "다음 주 점검 일정 올렸습니다."), demo: true)
        case ("activity", _):
            present(kind: .activity, note: note("#general", "스레드 답글", "김철수: 내일 배포 일정은 오전 10시로 확정했습니다."), demo: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                self.present(kind: .activity, note: note("홍길동, 김철수", "", "단체 DM 시험 메시지입니다."), demo: true)
            }
        case (_, .kakao):
            present(kind: .mention, note: note("연구실 단톡방 (7)", "", "김철수 : \(me) 님 이 결과 한 번 봐 주실 수 있을까요?"), demo: true)
        case (_, .chatplus):
            present(kind: .mention, note: note("김철수", "", "\(me) 님, 내일 발표 자료 확인 부탁드려요."), demo: true)
        case (_, .discord):
            present(kind: .mention, note: note("chulsoo (#연구-공유, 연구 서버)", "", "@\(me) 이 실험 결과 한 번 봐 주세요"), demo: true)
        default:
            present(kind: .mention, note: note("#연구-공유", "", "김철수: @\(me) 이 실험 결과 한 번 봐 주실 수 있을까요?"), demo: true)
        }
    }

    // 메뉴 막대

    private func setupMenu() {
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        stateItem = NSMenuItem(title: "감시 중 — " + watchedLabel, action: nil, keyEquivalent: "")
        stateItem.isEnabled = false
        menu.addItem(stateItem)
        menu.addItem(.separator())
        // 앱마다 시험 항목을 서브메뉴로 둔다 (색·분류가 앱별로 다르므로)
        for a in NoteApp.allCases {
            let parent = NSMenuItem(title: "시험: \(a.label)", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            sub.addItem(demoItem("태그 효과", app: a, what: "mention"))
            sub.addItem(demoItem(a == .slack ? "DM 효과" : "\(a.dmLabel) 효과", app: a, what: "dm"))
            sub.addItem(demoItem(a == .kakao ? "알림 꺼진 채팅방 버블" : a == .chatplus ? "광고 문자 버블" : "활동 버블",
                                 app: a, what: "activity"))
            parent.submenu = sub
            menu.addItem(parent)
        }
        menu.addItem(.separator())
        pauseItem = item("일시정지", #selector(togglePause))
        menu.addItem(pauseItem)
        menu.addItem(item("설정 파일 열기", #selector(openConfig)))
        menu.addItem(item("로그 열기", #selector(openLog)))
        menu.addItem(item("전체 디스크 접근 권한 설정 열기", #selector(openPrivacy)))
        menu.addItem(item("손쉬운 사용 권한 설정 열기", #selector(openAccessibility)))
        menu.addItem(.separator())
        menu.addItem(item("종료", #selector(quit)))
        status.menu = menu
        setState("감시 중 — " + watchedLabel, symbol: "bell.badge")
    }

    private func item(_ title: String, _ sel: Selector) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: sel, keyEquivalent: "")
        i.target = self
        return i
    }

    /// 시험 메뉴 항목 — 어느 앱의 무슨 효과인지 representedObject 에 담아 둔다
    private func demoItem(_ title: String, app: NoteApp, what: String) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: #selector(runDemoItem(_:)), keyEquivalent: "")
        i.target = self
        i.representedObject = "\(app.rawValue)-\(what)"
        return i
    }

    /// 지켜보는 앱 이름 (메뉴·로그 문구)
    private let watchedLabel = NoteApp.allCases.map { $0.label }.joined(separator: "·")

    private var lastState = ""
    private func setState(_ text: String, symbol: String) {
        guard text != lastState, status != nil else { return }
        lastState = text
        stateItem.title = text
        status.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "ChatAlert")
    }

    @objc private func runDemoItem(_ sender: NSMenuItem) {
        runDemo(sender.representedObject as? String ?? "mention")
    }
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
    @objc private func openAccessibility() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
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

// 분류 규칙 점검 (카카오톡·Discord 알림 형식을 로그로 확인한 뒤 규칙을 맞출 때 쓴다):
//   ChatAlert --classify <slack|kakao|discord|chatplus> "제목" "부제" "본문"
if let i = args.firstIndex(of: "--classify") {
    let rest = Array(args.dropFirst(i + 1))
    let which = NoteApp(rawValue: rest.first?.lowercased() ?? "") ?? .slack
    var n = AlertNote(uuid: "test", app: which)
    n.title = rest.count > 1 ? rest[1] : ""
    n.subtitle = rest.count > 2 ? rest[2] : ""
    n.body = rest.count > 3 ? rest[3] : ""
    let (kind, why) = classify(n, Config.load())
    let how = (kind == .activity) ? "버블" : "빛줄기"
    print("\(which.label) → \(kind.rawValue) (\(how)) — \(why)")
    exit(0)
}

// 채팅+ 기본 화면 복귀 점검: [확인]과 똑같이 채팅+ 를 앞으로 가져와 대화 목록으로 되돌린다(결과는 로그에)
//   ChatAlert --chatplus-home
if args.contains("--chatplus-home") {
    MainActor.assumeIsolated { bringForward(.chatplus) }
    RunLoop.main.run(until: Date().addingTimeInterval(6))
    exit(0)
}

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
