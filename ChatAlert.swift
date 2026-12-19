// ChatAlert — Slack·카카오톡·Discord·채팅+ 알림과 새 메일을 여러 모니터에 눈에 띄게 다시 보여 주는 메뉴 막대 앱
//
// 동작:
//   1. macOS 알림 기록(usernoted DB)에서 지켜보는 앱(NoteApp)의 알림만 주기적으로 읽는다.
//      메일은 알림 기록 대신 Apple Mail 의 메일 색인(Envelope Index)에서 새 메일을 읽는다.
//   2. 알림을 분류한다.
//      - 나를 @태그 / 1:1 DM  → 그 앱 창까지 모니터를 가로지르는 빛줄기 + 도착 카드 (Slack·채팅+ 는 왼쪽으로, 카카오톡·Discord 는 오른쪽으로)
//      - 새 메일(주요)          → 양쪽 끝 모니터에서 빛이 와 가운데 모니터에서 만나고 그 자리에 카드
//      - 그 밖의 활동           → 모든 모니터 오른쪽 위에 버블 (메일은 거래·업데이트·프로모션 분류)
//      색은 앱마다 다르다 (Slack 흰색, 카카오톡 노란색, Discord 보라색, 채팅+ 파란색, Mail 주황색 — 설정으로 바꿀 수 있다).
//   3. 분류 근거와 알림 원본 필드는 ~/Library/Logs/ChatAlert.log 에 남겨 규칙을 다듬을 수 있게 한다.
//
// 설정: ~/.config/chat-alert/config.json (바뀌면 자동으로 다시 읽는다)
// 시험: ChatAlert --demo [slack|kakao|discord|chatplus|mail-]mention|dm|activity

import AppKit
import QuartzCore
import SQLite3
import ServiceManagement
import SwiftUI
import Security
import CryptoKit

let home = NSHomeDirectory()
let configPath = home + "/.config/chat-alert/config.json"
let logPath = home + "/Library/Logs/ChatAlert.log"
let notifDBPath = home + "/Library/Group Containers/group.com.apple.usernoted/db2/db"
let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "개발판"

/// 설정 파일이 없으면 앱 묶음 안의 예시(Contents/Resources/config.example.json)로 만든다.
/// 배포판을 처음 켠 맥에서도 설정 창·JSON 편집이 열 파일이 있게 한다. 새로 만들었으면 true.
func ensureConfig() -> Bool {
    let fm = FileManager.default
    guard !fm.fileExists(atPath: configPath) else { return false }
    try? fm.createDirectory(atPath: (configPath as NSString).deletingLastPathComponent,
                            withIntermediateDirectories: true)
    if let src = Bundle.main.path(forResource: "config.example", ofType: "json"),
       (try? fm.copyItem(atPath: src, toPath: configPath)) != nil {
        return true
    }
    // 묶음에 예시가 없으면(실행 파일만 따로 돌린 경우) 빈 설정으로 만든다 — 빠진 값은 기본값을 쓴다
    return fm.createFile(atPath: configPath,
                         contents: Data("{\n  \"myNames\": [],\n  \"myUserIDs\": []\n}\n".utf8))
}

/// 로그인 시 자동 실행.
/// build.sh 로 설치한 개발판은 LaunchAgent(~/Library/LaunchAgents/local.chatalert.plist)가 맡고,
/// 배포판(.app 을 받아 응용 프로그램 폴더에 둔 것)은 SMAppService 로 로그인 항목에 올린다.
enum LoginItem {
    static let launchAgentPath = home + "/Library/LaunchAgents/local.chatalert.plist"
    static var byLaunchAgent: Bool { FileManager.default.fileExists(atPath: launchAgentPath) }
    static var enabled: Bool { SMAppService.mainApp.status == .enabled }

    static func set(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            log("로그인 시 자동 실행 \(on ? "켬" : "끔") — 상태 \(SMAppService.mainApp.status.rawValue)")
        } catch {
            log("로그인 항목 \(on ? "등록" : "해제") 실패: \(error.localizedDescription)")
        }
        // 사용자가 시스템 설정에서 승인해야 하는 경우 그 화면을 열어 준다
        if on && SMAppService.mainApp.status == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
        }
    }
}

/// 받은 .app 을 다운로드 폴더 등에서 바로 열면 macOS 가 임시 위치(AppTranslocation)에서 돌린다.
/// 그 상태에선 권한·로그인 항목이 엉뚱한 경로에 붙으므로 응용 프로그램 폴더로 옮기게 한다.
var isTranslocated: Bool { Bundle.main.bundlePath.contains("/AppTranslocation/") }

// MARK: - 지켜보는 앱

/// 알림을 다시 보여 줄 앱.
/// 알림 DB 의 `app.identifier` 는 앱이 등록한 그대로 적히는데 소문자인 경우가 있다
/// (실측: Discord 는 `com.hnc.discord`). 그래서 DB 비교는 늘 소문자로 하고,
/// 앱을 띄우거나 아이콘을 읽을 때는 아래 정규 표기 번들 ID 를 쓴다.
enum NoteApp: String, CaseIterable {
    case slack, kakao, discord
    case chatplus   // 채팅+(SKT 문자·RCS 앱 ChattingPlus, 2026-12-11 추가)
    case mail       // Apple Mail(2026-12-16 추가) — 알림 기록이 아니라 메일 색인(Envelope Index)을 직접 읽는다

    var bundleID: String {
        switch self {
        case .slack: return "com.tinyspeck.slackmacgap"
        case .kakao: return "com.kakao.KakaoTalkMac"
        case .discord: return "com.hnc.Discord"
        case .chatplus: return "com.sktelecom.torchlight"
        case .mail: return "com.apple.mail"
        }
    }

    /// macOS 알림 기록에서 읽는 앱인지. 메일은 알림 설정과 상관없이 잡으려고 메일 색인을 따로 읽으므로 빠진다
    /// (알림 기록까지 읽으면 메일 알림을 켜 둔 경우 두 번 뜬다).
    var viaNotifications: Bool { self != .mail }

    /// 사람에게 보여 줄 이름
    var label: String {
        switch self {
        case .slack: return "Slack"
        case .kakao: return "카카오톡"
        case .discord: return "Discord"
        case .chatplus: return "채팅+"
        case .mail: return "Mail"
        }
    }

    /// 빛줄기·카드·버블 강조색 기본값
    var defaultColor: String {
        switch self {
        case .slack: return "#FFFFFF"
        case .kakao: return "#FEE500"
        case .discord: return "#9B6BFF"
        case .chatplus: return "#3B7CF3"      // 채팅+ 앱 아이콘의 파란색
        case .mail: return "#FF7A45"          // 다른 네 앱(흰·노랑·보라·파랑)과 겹치지 않는 주황
        }
    }

    /// 빛줄기가 흐르는 방향 기본값 — 메신저는 자동: 앱 창이 있는 자리의 반대편 끝 모니터에서 출발한다(2026-12-17 사용자 지시,
    /// 그전엔 Slack·채팅+ 왼쪽으로, 카카오톡·Discord 오른쪽으로 고정). 앱은 색으로 가른다.
    /// 메일은 양쪽 끝에서 빛이 와 가운데 모니터에서 만난다(2026-12-16 사용자 지시).
    var defaultSweep: SweepDir {
        switch self {
        case .slack, .chatplus, .kakao, .discord: return .auto
        case .mail: return .both
        }
    }

    /// 1:1 대화를 가리키는 말 (카드 머리글)
    var dmLabel: String {
        switch self {
        case .slack: return "개인 메시지 (DM)"
        case .kakao: return "카카오톡 메시지"
        case .discord: return "다이렉트 메시지 (DM)"
        case .chatplus: return "문자 메시지"
        case .mail: return "새 메일"
        }
    }

    /// 카드 [확인] 버튼 문구
    var confirmLabel: String {
        switch self {
        case .slack: return "확인 — Slack 열기"
        case .kakao: return "확인 — 카카오톡 열기"
        case .discord: return "확인 — Discord 열기"
        case .chatplus: return "확인 — 채팅+ 열기"
        case .mail: return "확인 — 메일 열기"
        }
    }

    static func from(dbIdentifier id: String) -> NoteApp? {
        let low = id.lowercased()
        return allCases.first { $0.viaNotifications && $0.bundleID.lowercased() == low }
    }
}

/// 빛줄기 방향: 왼쪽으로(오른쪽 끝 모니터에서 출발) · 오른쪽으로(왼쪽 끝에서 출발) · 양쪽(두 끝에서 가운데 모니터로)
/// · 자동(앱 창이 전체 화면 가운데보다 왼쪽이면 오른쪽 끝에서, 아니면 왼쪽 끝에서 — 늘 반대편 모니터를 가로질러 온다)
/// · 위로·아래로(모니터를 위아래로 쌓아 둔 배치용) · 위아래(두 끝에서 가운데로) · 네 꼭짓점(고른 모니터의 네 모서리에서 한 점으로)
/// 자동은 모니터가 위아래로 쌓여 있으면 세로로 간다.
enum SweepDir: String {
    case left, right, both, auto, up, down, updown, corners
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
    // 앱별 빛줄기 방향(left·right·both)
    var sweepDir: [NoteApp: SweepDir] = Dictionary(uniqueKeysWithValues: NoteApp.allCases.map { ($0, $0.defaultSweep) })
    // 네 꼭짓점 방식에서 쓸 모니터: "auto"(앱 창이 있는 모니터)·"primary"(메뉴 막대가 있는 모니터)·모니터 이름
    var cornerScreens: [NoteApp: String] = Dictionary(uniqueKeysWithValues: NoteApp.allCases.map { ($0, "auto") })
    // 메일 감시(2026-12-16)
    var mailEnabled = true
    var mailPollInterval = 2.0            // 메일 색인을 읽는 주기(초)
    var mailMaxAgeMinutes = 30.0          // 받은 지 이보다 오래된 메일은 띄우지 않음(동기화로 옛 메일이 새로 들어올 때 대비)
    // Apple Mail 분류 중 버블로 내릴 것 (나머지 '주요'·분류 없음은 양쪽 빛줄기)
    var mailBubbleCategories: Set<Int> = [1, 2, 3]   // 1 거래 · 2 업데이트 · 3 프로모션
    var myEmails: [String] = []           // 내 주소(이 주소에서 온 메일은 띄우지 않음, 보낸편지함은 따로 거른다)
    // 메일 [확인]으로 열 곳: "mail"(Apple Mail, 기본 — 2026-12-16 사용자 지시로 Gmail 에서 되돌림) 또는 "gmail"(Chrome 의 Gmail 웹)
    var mailOpenWith = "mail"
    var gmailAccount = ""                 // 비우면 Mail 보낸편지함의 보낸 사람 주소로 찾는다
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
    var autoUpdate = true                 // GitHub Release 에서 새 판을 저절로 확인(시작 15초 뒤, 그 뒤 6시간마다)
    var autoInstallUpdates = true         // 새 판이 있으면 묻지 않고 설치 (false 면 물어본다)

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
        // "sweepDirections": {"slack": "left", "kakao": "right", "mail": "both", ...}
        if let v = j["sweepDirections"] as? [String: Any] {
            for (k, x) in v {
                guard let app = NoteApp(rawValue: k.lowercased()),
                      let d = SweepDir(rawValue: (x as? String)?.lowercased() ?? "") else { continue }
                c.sweepDir[app] = d
            }
        }
        // "cornerScreens": {"slack": "auto" | "primary" | "DELL U2720Q"} — 네 꼭짓점 방식의 모니터
        if let v = j["cornerScreens"] as? [String: Any] {
            for (k, x) in v {
                guard let app = NoteApp(rawValue: k.lowercased()), let name = x as? String, !name.isEmpty else { continue }
                c.cornerScreens[app] = name
            }
        }
        if let v = j["mailEnabled"] as? Bool { c.mailEnabled = v }
        if let v = num("mailPollInterval") { c.mailPollInterval = max(0.5, v) }
        if let v = num("mailMaxAgeMinutes") { c.mailMaxAgeMinutes = max(1, v) }
        // "mailBubbleCategories": ["transactions", "updates", "promotions"]
        if let v = j["mailBubbleCategories"] as? [String] {
            let names = ["primary": 0, "transactions": 1, "updates": 2, "promotions": 3]
            c.mailBubbleCategories = Set(v.compactMap { names[$0.lowercased()] })
        }
        if let v = j["myEmails"] as? [String] { c.myEmails = v }
        if let v = (j["mailOpenWith"] as? String)?.lowercased(), v == "gmail" || v == "mail" { c.mailOpenWith = v }
        if let v = j["gmailAccount"] as? String { c.gmailAccount = v }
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
        if let v = j["autoUpdate"] as? Bool { c.autoUpdate = v }
        if let v = j["autoInstallUpdates"] as? Bool { c.autoInstallUpdates = v }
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
        let apps = NoteApp.allCases.filter { $0.viaNotifications }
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

// MARK: - 메일 색인 읽기

/// Apple Mail 의 메일 색인(~/Library/Mail/V*/MailData/Envelope Index, SQLite)에서 새로 들어온 메일을 찾는다.
/// macOS 알림 설정과 상관없이 잡을 수 있고, 보낸 사람·제목·요약·Message-ID 가 다 들어 있다.
/// 실측(2026-12-16, Gmail 계정): 메일은 모두 '[Gmail]/전체보관함' 행으로 한 번 들어가고
/// 받은편지함·보낸편지함·중요 같은 메일함은 `labels` 표로 붙는다. 다른 IMAP 계정은 메일함에 직접 들어간다.
/// 그래서 '보낸편지함·임시보관함·스팸·휴지통·보낼 편지함'에 속한 메일은 행의 메일함과 라벨 둘 다 보고 거른다.
final class MailWatcher {
    private var baseline: Int64?                // 이 ROWID 까지는 처리했다
    private var firstSeen: [Int64: Date] = [:]  // 라벨·분류가 붙을 시간을 주려고 처음 본 시각을 둔다
    private var alertedIDs = Set<String>()      // 같은 메일이 다른 메일함으로 옮겨져 새 행이 생겨도 두 번 띄우지 않는다
    private(set) var lastError: String?
    /// 행을 처음 본 뒤 이만큼 기다렸다 처리한다 — 라벨·분류가 행보다 조금 늦게 기록된다
    let settleSeconds: Double
    /// 점검용: 기준점을 '맨 끝에서 back 통 앞'으로 잡는다(--mail-recent)
    private let startBack: Int64?
    /// 점검용: 이미 읽은 메일도 판별한다
    private let includeRead: Bool

    init(settleSeconds: Double = 2.0, startBack: Int64? = nil, includeRead: Bool = false) {
        self.settleSeconds = settleSeconds
        self.startBack = startBack
        self.includeRead = includeRead
    }

    static func indexPath() -> String? {
        let root = home + "/Library/Mail"
        let vs = ((try? FileManager.default.contentsOfDirectory(atPath: root)) ?? [])
            .filter { $0.hasPrefix("V") && Int($0.dropFirst()) != nil }
            .sorted { Int($0.dropFirst())! > Int($1.dropFirst())! }
        for v in vs {
            let p = "\(root)/\(v)/MailData/Envelope Index"
            if FileManager.default.fileExists(atPath: p) { return p }
        }
        return nil
    }

    /// 거를 메일함 이름(주소 마지막 조각, 한글은 NFC 로 맞춰 비교)
    private static let skipBoxes: Set<String> = [
        "보낸편지함", "sent", "sent messages", "sent mail", "sent items",
        "임시보관함", "drafts", "draft",
        "스팸함", "spam", "junk", "junk e-mail", "정크",
        "휴지통", "trash", "deleted messages", "deleted items", "bin",
        "outbox", "sendlater",
    ]

    /// message://%3C메시지ID%3E — Mail 이 그 메일을 바로 연다(실측 2026-12-16: 메일 창이 따로 뜬다)
    static func messageURL(_ messageID: String) -> URL? {
        let bare = messageID.trimmingCharacters(in: CharacterSet(charactersIn: "<> "))
        guard !bare.isEmpty else { return nil }
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~@!$&'()*+,;=")
        return bare.addingPercentEncoding(withAllowedCharacters: allowed).flatMap { URL(string: "message://%3C" + $0 + "%3E") }
    }

    /// Mail 에 연결된 내 주소 — 보낸편지함 메일에서 가장 많이 보낸 사람(실측: Gmail 계정 하나)
    static func accountEmail() -> String? {
        guard let path = indexPath() else { return nil }
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { sqlite3_close(db); return nil }
        defer { sqlite3_close(db) }
        var sent = [Int64]()
        var st: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT ROWID, url FROM mailboxes", -1, &st, nil) == SQLITE_OK {
            while sqlite3_step(st) == SQLITE_ROW {
                let url = sqlite3_column_text(st, 1).map { String(cString: $0) } ?? ""
                let last = url.split(separator: "/").last.map(String.init) ?? ""
                let name = (last.removingPercentEncoding ?? last).precomposedStringWithCanonicalMapping.lowercased()
                if ["보낸편지함", "sent", "sent messages", "sent mail", "sent items"].contains(name) {
                    sent.append(sqlite3_column_int64(st, 0))
                }
            }
        }
        sqlite3_finalize(st)
        guard !sent.isEmpty else { return nil }
        let ids = sent.map(String.init).joined(separator: ",")
        let sql = """
        SELECT a.address FROM messages m JOIN addresses a ON a.ROWID = m.sender
        WHERE m.mailbox IN (\(ids)) OR m.ROWID IN (SELECT message_id FROM labels WHERE mailbox_id IN (\(ids)))
        GROUP BY lower(a.address) ORDER BY count(*) DESC LIMIT 1
        """
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(st) }
        return sqlite3_step(st) == SQLITE_ROW ? sqlite3_column_text(st, 0).map { String(cString: $0) } : nil
    }

    /// 시험용: 가장 최근에 받은 메일(보낸·임시·스팸·휴지통 제외)의 Message-ID
    static func latestIncomingID() -> String? {
        guard let path = indexPath() else { return nil }
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { sqlite3_close(db); return nil }
        defer { sqlite3_close(db) }
        var skip = Set<Int64>()
        var st: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT ROWID, url FROM mailboxes", -1, &st, nil) == SQLITE_OK {
            while sqlite3_step(st) == SQLITE_ROW {
                let url = sqlite3_column_text(st, 1).map { String(cString: $0) } ?? ""
                let last = url.split(separator: "/").last.map(String.init) ?? ""
                let name = (last.removingPercentEncoding ?? last).precomposedStringWithCanonicalMapping.lowercased()
                if skipBoxes.contains(name) { skip.insert(sqlite3_column_int64(st, 0)) }
            }
        }
        sqlite3_finalize(st)
        let sql = """
        SELECT m.mailbox, COALESCE(g.message_id_header, ''),
               (SELECT group_concat(l.mailbox_id) FROM labels l WHERE l.message_id = m.ROWID)
        FROM messages m LEFT JOIN message_global_data g ON g.ROWID = m.global_message_id
        WHERE m.deleted = 0 ORDER BY m.date_received DESC LIMIT 50
        """
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(st) }
        while sqlite3_step(st) == SQLITE_ROW {
            let box = sqlite3_column_int64(st, 0)
            let labels = (sqlite3_column_text(st, 2).map { String(cString: $0) } ?? "").split(separator: ",").compactMap { Int64($0) }
            if skip.contains(box) || labels.contains(where: { skip.contains($0) }) { continue }
            let id = sqlite3_column_text(st, 1).map { String(cString: $0) } ?? ""
            if !id.isEmpty { return id }
        }
        return nil
    }

    func poll(cfg: Config) -> [AlertNote] {
        guard let path = MailWatcher.indexPath() else {
            lastError = "메일 색인을 찾지 못함(~/Library/Mail/V*/MailData/Envelope Index)"
            return []
        }
        var db: OpaquePointer?
        let rc = sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil)
        defer { sqlite3_close(db) }
        guard rc == SQLITE_OK else {
            lastError = "메일 색인 열기 실패(\(rc)): " + String(cString: sqlite3_errmsg(db))
            return []
        }
        sqlite3_busy_timeout(db, 300)
        func rows(_ sql: String, bind: ((OpaquePointer?) -> Void)? = nil, each: (OpaquePointer?) -> Bool) -> Bool {
            var st: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else {
                lastError = "메일 색인 읽기 실패: " + String(cString: sqlite3_errmsg(db))
                return false
            }
            defer { sqlite3_finalize(st) }
            bind?(st)
            while sqlite3_step(st) == SQLITE_ROW { if !each(st) { break } }
            return true
        }
        func text(_ st: OpaquePointer?, _ i: Int32) -> String {
            sqlite3_column_text(st, i).map { String(cString: $0) } ?? ""
        }

        // 처음 읽을 때는 지금까지의 메일을 기준점으로만 삼는다(시작 전 메일은 띄우지 않는다)
        if baseline == nil {
            var top: Int64 = 0
            guard rows("SELECT COALESCE(MAX(ROWID), 0) FROM messages", each: { top = sqlite3_column_int64($0, 0); return false })
            else { return [] }
            baseline = top - (startBack ?? 0)
            lastError = nil
            log("메일 감시 시작 — 색인 \(path), 기준 ROWID \(baseline!)")
            if startBack == nil { return [] }
        }

        // 거를 메일함 번호
        var skip = Set<Int64>()
        _ = rows("SELECT ROWID, url FROM mailboxes") { st in
            let url = text(st, 1)
            let last = (url.split(separator: "/").last.map(String.init) ?? "")
            let name = (last.removingPercentEncoding ?? last).precomposedStringWithCanonicalMapping.lowercased()
            if MailWatcher.skipBoxes.contains(name) { skip.insert(sqlite3_column_int64(st, 0)) }
            return true
        }

        struct Row {
            var id: Int64, box: Int64, flags: Int64, deleted: Int64, received: Double
            var address: String, name: String, subject: String, summary: String
            var category: Int?, messageID: String, labels: [Int64]
        }
        var found: [Row] = []
        let sql = """
        SELECT m.ROWID, m.mailbox, m.flags, m.deleted, COALESCE(m.date_received, 0),
               COALESCE(a.address, ''), COALESCE(a.comment, ''),
               COALESCE(m.subject_prefix, '') || COALESCE(s.subject, ''), COALESCE(su.summary, ''),
               g.model_category, COALESCE(g.message_id_header, ''),
               (SELECT group_concat(l.mailbox_id) FROM labels l WHERE l.message_id = m.ROWID)
        FROM messages m
        LEFT JOIN addresses a ON a.ROWID = m.sender
        LEFT JOIN subjects s ON s.ROWID = m.subject
        LEFT JOIN summaries su ON su.ROWID = m.summary
        LEFT JOIN message_global_data g ON g.ROWID = m.global_message_id
        WHERE m.ROWID > ? ORDER BY m.ROWID LIMIT 300
        """
        let base = baseline!
        let ok = rows(sql, bind: { sqlite3_bind_int64($0, 1, base) }) { st in
            found.append(Row(
                id: sqlite3_column_int64(st, 0), box: sqlite3_column_int64(st, 1),
                flags: sqlite3_column_int64(st, 2), deleted: sqlite3_column_int64(st, 3),
                received: sqlite3_column_double(st, 4),
                address: text(st, 5), name: text(st, 6), subject: text(st, 7), summary: text(st, 8),
                category: sqlite3_column_type(st, 9) == SQLITE_NULL ? nil : Int(sqlite3_column_int(st, 9)),
                messageID: text(st, 10),
                labels: text(st, 11).split(separator: ",").compactMap { Int64($0) }))
            return true
        }
        guard ok else { return [] }
        lastError = nil

        var out: [AlertNote] = []
        let now = Date()
        let mine = Set(cfg.myEmails.map { $0.lowercased() })
        for r in found where firstSeen[r.id] == nil { firstSeen[r.id] = now }
        for r in found {
            // 갓 생긴 행은 라벨·분류가 붙을 때까지 조금 기다린다(뒤의 행도 순서대로 기다린다)
            if now.timeIntervalSince(firstSeen[r.id] ?? now) < settleSeconds { break }
            firstSeen[r.id] = nil
            baseline = r.id

            let why: String?
            let age = now.timeIntervalSince1970 - r.received
            if r.deleted != 0 || r.flags & 2 != 0 { why = "지운 메일" }
            else if r.flags & 1 != 0 && !includeRead { why = "이미 읽음" }
            else if skip.contains(r.box) || r.labels.contains(where: { skip.contains($0) }) { why = "보낸·임시·스팸·휴지통" }
            else if mine.contains(r.address.lowercased()) { why = "내 주소에서 보냄" }
            else if age > cfg.mailMaxAgeMinutes * 60 { why = "받은 지 \(Int(age / 60))분 지난 메일" }
            else if !r.messageID.isEmpty && alertedIDs.contains(r.messageID) { why = "이미 알린 메일" }
            else { why = nil }
            if let why {
                log("[Mail/건너뜀] ROWID \(r.id) — \(why)")
                continue
            }
            if !r.messageID.isEmpty { alertedIDs.insert(r.messageID) }

            var n = AlertNote(uuid: "mail-\(r.id)", app: .mail)
            n.title = r.name.isEmpty ? r.address : r.name
            let summary = r.summary.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            n.body = summary.isEmpty ? r.subject : r.subject + "\n" + summary
            if let u = MailWatcher.messageURL(r.messageID) { n.iden = u.absoluteString }
            if !r.messageID.isEmpty { n.extra["msgid"] = r.messageID }
            n.extra["category"] = r.category.map(String.init) ?? "없음"
            n.extra["from"] = r.address
            n.extra["labels"] = r.labels.map(String.init).joined(separator: ",")
            out.append(n)
        }
        // 한꺼번에 너무 많이 들어오면(동기화·재색인) 낱낱이 띄우지 않고 한 장으로 묶는다
        if out.count > 5 && startBack == nil {
            log("[Mail] 새 메일 \(out.count)통이 한꺼번에 들어옴 → 버블 하나로 묶음")
            var n = AlertNote(uuid: "mail-batch-\(UUID().uuidString)", app: .mail)
            n.title = "새 메일 \(out.count)통"
            n.body = out.prefix(3).map { $0.title }.joined(separator: ", ") + " 외"
            n.extra["batch"] = "1"
            return [n]
        }
        return out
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
    // 메일은 본문에 내 이름이 흔히 들어 있어('홍길동 님께') 이름 감지를 건너뛰고 따로 나눈다
    if n.app == .mail { return classifyMail(n, cfg) }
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
    case .mail: return classifyMail(n, cfg)
    }
}

/// 메일: Apple Mail 이 매긴 분류(0 주요 · 1 거래 · 2 업데이트 · 3 프로모션, 실측 2026-12-16)로 나눈다.
/// '주요'와 분류 없음은 양쪽 빛줄기(.dm), 설정의 mailBubbleCategories(기본 거래·업데이트·프로모션)는 버블.
func classifyMail(_ n: AlertNote, _ cfg: Config) -> (Kind, String) {
    if n.extra["batch"] != nil { return (.activity, "한꺼번에 들어온 메일 묶음") }
    let names = [0: "주요", 1: "거래", 2: "업데이트", 3: "프로모션"]
    guard let c = Int(n.extra["category"] ?? "") else { return (.dm, "분류 없음 → 새 메일") }
    let name = names[c] ?? "분류 \(c)"
    return cfg.mailBubbleCategories.contains(c) ? (.activity, "Mail 분류 '\(name)'") : (.dm, "Mail 분류 '\(name)'")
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
    var mailID: String? = nil // 메일: Message-ID 헤더
    var subtitle = ""         // 카카오톡: 채팅방 창을 찾을 때 제목과 함께 맞춰 본다
}

/// 알림 원본 필드에서 바로 열 수 있는 주소를 찾는다 (Discord 가 채널 주소를 넣어 주는 경우)
func deepLink(in n: AlertNote) -> URL? {
    let prefixes: [String]
    switch n.app {
    case .discord: prefixes = ["discord://", "https://discord.com/channels/", "https://discordapp.com/channels/"]
    case .kakao: prefixes = ["kakaotalk://"]
    case .chatplus: prefixes = ["chattingplus://"]   // 앱이 등록한 스킴. 알림에 실린 것은 아직 못 봤다
    case .mail: prefixes = ["message://"]            // MailWatcher 가 Message-ID 로 만들어 둔다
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
                       url: deepLink(in: n),
                       mailID: n.extra["msgid"],
                       subtitle: n.subtitle)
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
    if t.app == .mail {
        openMail(t.mailID, cfg: cfg)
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
    bringForward(t.app, names: [t.switchName, t.subtitle])
}

/// 메일 [확인]: 기본은 Apple Mail 로 그 메일을 연다(message:// — 메일 창이 따로 뜬다).
/// 설정 mailOpenWith 가 "gmail" 이면 Chrome 의 Gmail 웹에서 그 메일을 찾아 연다(rfc822msgid: 검색 — 그 메일 하나가 결과로 뜬다).
@MainActor
func openMail(_ messageID: String?, cfg: Config) {
    let bare = (messageID ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "<> "))
    if cfg.mailOpenWith == "mail" {
        if let u = MailWatcher.messageURL(bare) {
            log("이동: Mail 에서 메일 열기")
            NSWorkspace.shared.open(u)
        } else {
            activateApp(.mail)
        }
        return
    }
    let account = cfg.gmailAccount.isEmpty ? (MailWatcher.accountEmail() ?? "") : cfg.gmailAccount
    var allowed = CharacterSet.alphanumerics
    allowed.insert(charactersIn: "-._~@")
    // 계정은 authuser 로 고른다 — 경로에 주소를 넣는 /mail/u/<주소>/ 는 404 가 났다(실측 2026-12-16)
    let who = account.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    var s = "https://mail.google.com/mail/" + (who.isEmpty ? "u/0/" : "?authuser=\(who)")
    if !bare.isEmpty, let q = ("rfc822msgid:" + bare).addingPercentEncoding(withAllowedCharacters: allowed) {
        s += "#search/" + q
    } else {
        s += "#inbox"
    }
    guard let url = URL(string: s) else { return }
    log("이동: Gmail 웹(\(account.isEmpty ? "계정 모름" : account))에서 메일 찾기")
    openInChrome(url, account: account)
}

/// 그 Google 계정으로 로그인된 Chrome 프로필에서 연다(~/.claude/tools/open_in_chrome.py 와 같은 방식).
/// 맞는 프로필이 없거나 Chrome 이 없으면 기본 브라우저로 연다.
@MainActor
func openInChrome(_ url: URL, account: String) {
    let chrome = URL(fileURLWithPath: "/Applications/Google Chrome.app")
    let statePath = home + "/Library/Application Support/Google/Chrome/Local State"
    guard FileManager.default.fileExists(atPath: chrome.path),
          let d = FileManager.default.contents(atPath: statePath),
          let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
          let prof = j["profile"] as? [String: Any],
          let cache = prof["info_cache"] as? [String: Any],
          let dir = cache.first(where: { (($0.value as? [String: Any])?["user_name"] as? String)?.lowercased() == account.lowercased() })?.key
    else {
        log("  → \(account) Chrome 프로필을 못 찾아 기본 브라우저로 엶")
        NSWorkspace.shared.open(url)
        return
    }
    let running = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome").isEmpty
    if running && (prof["last_used"] as? String) == dir {
        // 이미 그 프로필을 쓰는 중이면 켜진 Chrome 에 주소만 넘긴다(새 프로세스 없음)
        NSWorkspace.shared.open([url], withApplicationAt: chrome, configuration: NSWorkspace.OpenConfiguration())
        return
    }
    // 다른 프로필이 마지막이면 프로필을 지정해 연다. 켜져 있으면 -n 으로 띄운 짧은 프로세스가 켜진 Chrome 에 넘기고 끝난다.
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    p.arguments = (running ? ["-n"] : []) + ["-a", chrome.path, "--args", "--profile-directory=\(dir)", url.absoluteString]
    do { try p.run() } catch {
        log("  → Chrome 실행 실패(\(error.localizedDescription)) — 기본 브라우저로 엶")
        NSWorkspace.shared.open(url)
    }
}

/// [확인]으로 앱을 앞으로 가져온다. 채팅+ 는 마지막에 보던 대화가 그대로 뜨므로 기본 화면(대화 목록)으로 되돌린다
/// (2026-12-16 사용자 지시).
/// 카카오톡은 채팅방마다 창이 따로라 마지막에 쓰던 방이 앞에 오므로, 알림 온 방(names)의 창을 올린다
/// (없으면 목록 창, 2026-12-16 사용자 지시).
@MainActor
func bringForward(_ app: NoteApp, names: [String] = []) {
    activateApp(app)
    if app == .chatplus { ChatPlusHome.reset() }
    if app == .kakao { KakaoRoom.focus(names: names) }
}

/// 카카오톡: 알림 온 채팅방 창을 맨 앞으로. 실측(2026-12-16): 채팅방은 각각 AXStandardWindow 이고 창 제목이 방 이름
/// (1:1 은 상대 이름 = 알림 제목, 단톡방은 '친구들 3명'처럼 뒤에 인원), 목록 창은 제목 '카카오톡'·식별자 'Main Window'.
/// 단톡방 알림의 제목·부제 형식은 아직 못 봤다 — 제목·부제 둘 다 창 제목(인원 표시를 뗀 것)과 맞춰 본다.
@MainActor
enum KakaoRoom {
    private static func attr(_ e: AXUIElement, _ k: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, k as CFString, &v) == .success ? v : nil
    }
    /// '친구들 3명' → '친구들', '연구실 (7)' → '연구실'
    private static func bare(_ s: String) -> String {
        s.replacingOccurrences(of: "\\s*(\\d+명|\\(\\d+\\))$", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    static func focus(names: [String]) {
        guard AXIsProcessTrusted() else { return }
        let want = names.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        step(want: want, attempt: 0)
    }

    private static func step(want: [String], attempt: Int) {
        guard let ra = NSRunningApplication.runningApplications(withBundleIdentifier: NoteApp.kakao.bundleID).first else { return }
        // 앱이 앞으로 온 뒤에 올려야 macOS 의 활성화가 덮어쓰지 않는다
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == ra.processIdentifier else {
            if attempt < 12 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { step(want: want, attempt: attempt + 1) }
            } else {
                log("카카오톡 창: 앱이 앞으로 오지 않아 건너뜀")
            }
            return
        }
        let ax = AXUIElementCreateApplication(ra.processIdentifier)
        AXUIElementSetMessagingTimeout(ax, 1.0)
        let wins = (attr(ax, kAXWindowsAttribute) as? [AXUIElement]) ?? []
        let titled = wins.map { ($0, attr($0, kAXTitleAttribute) as? String ?? "") }
        let room = titled.first { _, t in want.contains { $0 == t || bare($0) == bare(t) } }
        let list = titled.first { w, t in (attr(w, kAXIdentifierAttribute) as? String) == "Main Window" || t == "카카오톡" }
        guard let (win, title) = room ?? list else {
            log("카카오톡 창: 올릴 창을 못 찾음")
            return
        }
        AXUIElementSetAttributeValue(win, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        AXUIElementPerformAction(win, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(win, kAXMainAttribute as CFString, kCFBooleanTrue)
        log(room != nil ? "카카오톡 창: 알림 온 채팅방 '\(title)' 을 앞으로" : "카카오톡 창: 그 방 창이 없어 목록 창을 앞으로")
    }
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
        let dir = cfg.sweepDir[app] ?? app.defaultSweep
        if dir == .corners {
            runCorners(app: app, kind: kind, title: title, subtitle: subtitle, body: body, cfg: cfg,
                       gen: gen, onConfirm: onConfirm, screenKey: cfg.cornerScreens[app] ?? "auto")
            return
        }
        if dir == .both || dir == .updown {
            runConverge(app: app, kind: kind, title: title, subtitle: subtitle, body: body, cfg: cfg,
                        gen: gen, onConfirm: onConfirm, vertical: dir == .updown)
            return
        }
        // 세로로 갈지: 위로·아래로를 골랐거나, 자동인데 모니터가 위아래로 쌓여 있을 때
        let vertical = dir == .up || dir == .down || (dir == .auto && Sweep.stacked(screens))
        let ax = Axis(vertical: vertical)

        // 도착점: 보이는 그 앱의 창. 없으면 노트북 화면 가운데.
        let appWin = appWindowRect(app)
        let sorted = screens.sorted { $0.frame.minX < $1.frame.minX }
        let target: NSScreen = appWin.flatMap { r in sorted.first { $0.frame.contains(NSPoint(x: r.midX, y: r.midY)) } }
            ?? builtinScreen() ?? sorted.first!
        // 앱 창 가운데까지 들어가 카드와 만난다 (창이 화면을 꽉 채워도 빛이 보이도록)
        let end: CGFloat = appWin.map { ax.mid($0) } ?? ax.mid(target.frame)
        // 높은 쪽 끝(오른쪽·위쪽)에서 출발할지. 왼쪽으로·아래로면 높은 쪽 끝 모니터에서, 오른쪽으로·위로면 낮은 쪽 끝에서 출발해 앱 창까지 온다.
        // 자동이면 도착점이 전체 화면 가운데보다 낮은 쪽일 때 높은 쪽 끝에서 와서, 빛줄기가 늘 반대편 모니터를 가로질러 온다.
        let deskMid = (screens.map { ax.lo($0.frame) }.min()! + screens.map { ax.hi($0.frame) }.max()!) / 2
        let fromHigh = dir == .auto ? end < deskMid : (dir == .left || dir == .down)
        let tMid = ax.mid(target.frame)
        let path = sorted.filter { $0 == target || (fromHigh ? ax.mid($0.frame) > tMid : ax.mid($0.frame) < tMid) }
        let start = fromHigh ? path.map { ax.hi($0.frame) }.max()! : path.map { ax.lo($0.frame) }.min()!
        // 앱 창이 있으면 모든 모니터에서 그 창과 같은 비율의 자리로 그려 빛줄기가 경계에서 어긋나지 않고 한 줄로 이어진다
        let ratio: CGFloat = appWin.map { (ax.crossMid($0) - ax.crossLo(target.frame)) / ax.crossSize(target.frame) } ?? 0.5
        let way = vertical ? (fromHigh ? "위 끝 → 아래" : "아래 끝 → 위") : (fromHigh ? "오른쪽 끝 → 왼쪽" : "왼쪽 끝 → 오른쪽")
        log("  빛줄기: \(way)으로 \(target.localizedName) 까지\(dir == .auto ? " (자동)" : "")")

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
                let cross = ax.crossLo(s.frame) + ratio * ax.crossSize(s.frame)
                self.beam(root, s, vertical: vertical, cross: cross, from: start, to: end,
                          color: color, t0: t0, dur: dur, hold: hold)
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

    /// 빛줄기가 가는 축. 가로면 주축이 x, 세로면 y(맥은 위쪽이 +)이고, 교차축은 그 반대다.
    struct Axis {
        let vertical: Bool
        func lo(_ r: NSRect) -> CGFloat { vertical ? r.minY : r.minX }
        func hi(_ r: NSRect) -> CGFloat { vertical ? r.maxY : r.maxX }
        func mid(_ r: NSRect) -> CGFloat { vertical ? r.midY : r.midX }
        func crossLo(_ r: NSRect) -> CGFloat { vertical ? r.minX : r.minY }
        func crossSize(_ r: NSRect) -> CGFloat { vertical ? r.width : r.height }
        func crossMid(_ r: NSRect) -> CGFloat { vertical ? r.midX : r.midY }
    }

    /// 모니터가 위아래로 쌓인 배치인지: 모니터 크기에 견준 전체 화면의 세로 길이가 가로 길이보다 길면 쌓인 것으로 본다
    /// (옆으로 세 대 → 가로 3·세로 1, 노트북 위에 큰 모니터 → 가로 1.x·세로 2)
    static func stacked(_ screens: [NSScreen]) -> Bool {
        let f = screens.map(\.frame)
        let spanX = (f.map(\.maxX).max()! - f.map(\.minX).min()!) / f.map(\.width).max()!
        let spanY = (f.map(\.maxY).max()! - f.map(\.minY).min()!) / f.map(\.height).max()!
        return spanY > spanX + 0.05
    }

    /// 가운데 모니터: 모니터가 홀수 개면 한가운데, 짝수 개면 주 모니터(메뉴 막대가 있는 곳)
    /// (지금 배치: 왼쪽 노트북 · 가운데 Dell · 오른쪽 MSI → Dell)
    static func centerScreen(_ sorted: [NSScreen]) -> NSScreen {
        if sorted.count % 2 == 1 { return sorted[sorted.count / 2] }
        return NSScreen.screens.first ?? sorted[0]
    }

    /// 양쪽 빛줄기(메일 기본): 양 끝 모니터(가로면 왼쪽·오른쪽 끝, 세로면 아래·위 끝)에서 동시에 빛이 출발해
    /// 가운데 모니터 한가운데서 만나고, 만난 자리에서 빛이 퍼지며 카드가 뜬다(2026-12-16 사용자 지시).
    /// 모니터가 한 대면 그 화면의 양 끝에서 온다. 도착할 앱 창이 없으므로 창 테두리는 없다.
    private func runConverge(app: NoteApp, kind: Kind, title: String, subtitle: String, body: String, cfg: Config,
                             gen: Int, onConfirm: @escaping () -> Void, vertical: Bool) {
        let ax = Axis(vertical: vertical)
        let center = Sweep.centerScreen(NSScreen.screens.sorted { ax.mid($0.frame) < ax.mid($1.frame) })
        let cMid = ax.mid(center.frame)
        // 가운데 모니터와 그 축 위로 앞·뒤에 놓인 모니터만 쓴다(위아래로 모일 때 옆에 나란히 놓인 모니터는 빠진다)
        let sorted = NSScreen.screens.filter { $0 == center || abs(ax.mid($0.frame) - cMid) > 1 }
            .sorted { ax.mid($0.frame) < ax.mid($1.frame) }
        let ci = sorted.firstIndex(of: center) ?? 0
        let lowStart = sorted.map { ax.lo($0.frame) }.min()!
        let highStart = sorted.map { ax.hi($0.frame) }.max()!
        let end = cMid
        let color = cfg.color(for: app)
        let dur = cfg.sweepSeconds
        let hold = cfg.holdSeconds
        log("  빛줄기: \(vertical ? "위아래" : "양옆")에서 \(center.localizedName) 가운데로")

        let pairs = sorted.map { s -> (NSScreen, NSWindow) in
            let w = makeOverlay(s)
            w.orderFrontRegardless()
            return (s, w)
        }
        windows = pairs.map { $0.1 }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self, self.generation == gen else { return }
            let t0 = CACurrentMediaTime() + 0.05
            for (i, (s, w)) in pairs.enumerated() {
                let root = w.contentView!.layer!
                let cross = ax.crossMid(s.frame)
                // 낮은 쪽 끝 ~ 가운데 모니터, 가운데 모니터 ~ 높은 쪽 끝
                if i <= ci {
                    self.beam(root, s, vertical: vertical, cross: cross, from: lowStart, to: end,
                              color: color, t0: t0, dur: dur, hold: hold)
                }
                if i >= ci {
                    self.beam(root, s, vertical: vertical, cross: cross, from: highStart, to: end,
                              color: color, t0: t0, dur: dur, hold: hold)
                }
                if s == center {
                    self.addBurst(to: root, at: CGPoint(x: center.frame.midX - s.frame.minX, y: center.frame.midY - s.frame.minY),
                                  color: color, t0: t0 + dur - 0.12)
                    self.showCard(center: NSPoint(x: center.frame.midX, y: center.frame.midY), app: app, kind: kind,
                                  title: title, subtitle: subtitle, body: body, color: color,
                                  delay: 0.05 + dur - 0.15, seconds: cfg.cardSeconds, gen: gen, onConfirm: onConfirm)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05 + dur + hold + 0.9) { [weak self] in
                guard let self, self.generation == gen else { return }
                self.tearDown()
            }
        }
    }

    /// 네 꼭짓점: 고른 모니터 한 대의 네 모서리에서 빛이 동시에 출발해 한 점으로 모이고, 그 자리에서 빛이 퍼지며 카드가 뜬다.
    /// 그 모니터에 앱 창이 보이면 창 가운데로 모이고 창 테두리를 두른다. 아니면 화면 가운데로 모인다.
    /// screenKey: "auto"(앱 창이 있는 모니터, 없으면 노트북 화면)·"primary"(메뉴 막대가 있는 모니터)·모니터 이름
    private func runCorners(app: NoteApp, kind: Kind, title: String, subtitle: String, body: String, cfg: Config,
                            gen: Int, onConfirm: @escaping () -> Void, screenKey: String) {
        let screens = NSScreen.screens
        let appWin = appWindowRect(app)
        let appScreen = appWin.flatMap { r in screens.first { $0.frame.contains(NSPoint(x: r.midX, y: r.midY)) } }
        let fallback = appScreen ?? builtinScreen() ?? screens[0]
        let s: NSScreen
        switch screenKey {
        case "auto": s = fallback
        case "primary": s = screens[0]
        default: s = screens.first { $0.localizedName == screenKey } ?? fallback
        }
        let onApp = appWin != nil && appScreen == s
        let p = onApp ? NSPoint(x: appWin!.midX, y: appWin!.midY) : NSPoint(x: s.frame.midX, y: s.frame.midY)
        let color = cfg.color(for: app)
        let dur = cfg.sweepSeconds
        let hold = cfg.holdSeconds
        log("  빛줄기: \(s.localizedName) 의 네 꼭짓점에서 \(onApp ? "앱 창" : "화면 가운데")로")

        let w = makeOverlay(s)
        w.orderFrontRegardless()
        windows = [w]

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self, self.generation == gen else { return }
            let t0 = CACurrentMediaTime() + 0.05
            let root = w.contentView!.layer!
            let W = s.frame.width, H = s.frame.height
            let t = CGPoint(x: p.x - s.frame.minX, y: p.y - s.frame.minY)
            for c in [CGPoint(x: 0, y: 0), CGPoint(x: W, y: 0), CGPoint(x: 0, y: H), CGPoint(x: W, y: H)] {
                // 꼭짓점에서 모이는 점 쪽으로 돌린 틀 안에 가로 빛줄기를 그린다. 거리가 달라도 같은 시간에 도착한다
                let len = hypot(t.x - c.x, t.y - c.y)
                let f = self.frameLayer(root, at: c, angle: atan2(t.y - c.y, t.x - c.x))
                self.addTrail(to: f, width: len, y: 0, fromX: 0, toX: len, movingLeft: false,
                              color: color, t0: t0, dur: dur, hold: hold)
                self.addComet(to: f, y: 0, fromX: 0, toX: len, movingLeft: false, color: color, t0: t0, dur: dur)
            }
            self.addBurst(to: root, at: t, color: color, t0: t0 + dur - 0.12)
            if onApp, let r = appWin {
                let local = NSRect(x: r.minX - s.frame.minX, y: r.minY - s.frame.minY, width: r.width, height: r.height)
                let screenBox = NSRect(origin: .zero, size: s.frame.size).insetBy(dx: 8, dy: 8)
                let ring = local.insetBy(dx: -5, dy: -5).intersection(screenBox)
                if !ring.isEmpty { self.addRing(to: root, rect: ring, color: color, t0: t0 + dur - 0.1, hold: hold) }
            }
            self.showCard(center: p, app: app, kind: kind, title: title, subtitle: subtitle, body: body,
                          color: color, delay: 0.05 + dur - 0.15, seconds: cfg.cardSeconds, gen: gen, onConfirm: onConfirm)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05 + dur + hold + 0.9) { [weak self] in
                guard let self, self.generation == gen else { return }
                self.tearDown()
            }
        }
    }

    /// 화면 s 의 root 에 빛줄기 하나(자취 + 머리). from·to 는 주축의 전역 좌표, cross 는 교차축의 전역 좌표.
    /// 세로는 가로 빛줄기를 90° 돌린 틀 안에 그린다 — 틀의 (u, v) 가 화면의 (x0 − v, u) 로 가서 u 가 화면의 y 가 된다.
    private func beam(_ root: CALayer, _ s: NSScreen, vertical: Bool, cross: CGFloat, from: CGFloat, to: CGFloat,
                      color: NSColor, t0: CFTimeInterval, dur: Double, hold: Double) {
        if !vertical {
            let y = cross - s.frame.minY, fx = from - s.frame.minX, tx = to - s.frame.minX
            addTrail(to: root, width: s.frame.width, y: y, fromX: fx, toX: tx, movingLeft: tx < fx,
                     color: color, t0: t0, dur: dur, hold: hold)
            addComet(to: root, y: y, fromX: fx, toX: tx, movingLeft: tx < fx, color: color, t0: t0, dur: dur)
            return
        }
        let f = frameLayer(root, at: CGPoint(x: cross - s.frame.minX, y: 0), angle: .pi / 2)
        let fy = from - s.frame.minY, ty = to - s.frame.minY
        addTrail(to: f, width: s.frame.height, y: 0, fromX: fy, toX: ty, movingLeft: ty < fy,
                 color: color, t0: t0, dur: dur, hold: hold)
        addComet(to: f, y: 0, fromX: fy, toX: ty, movingLeft: ty < fy, color: color, t0: t0, dur: dur)
    }

    /// p 에 놓고 angle(라디안, 시계 반대 방향)만큼 돌린 빈 틀. 안에 그린 가로 빛줄기가 그 방향으로 간다.
    private func frameLayer(_ root: CALayer, at p: CGPoint, angle: CGFloat) -> CALayer {
        let f = CALayer()
        f.bounds = .zero
        f.anchorPoint = .zero
        f.position = p
        f.setAffineTransform(CGAffineTransform(rotationAngle: angle))
        root.addSublayer(f)
        return f
    }

    /// 두 빛이 만난 자리: 밝은 섬광 + 퍼져 나가는 고리 두 겹
    private func addBurst(to root: CALayer, at p: CGPoint, color: NSColor, t0: CFTimeInterval) {
        let outline = color.outlineColor
        let flash = CALayer()
        let d: CGFloat = 90
        flash.bounds = CGRect(x: 0, y: 0, width: d, height: d)
        flash.position = p
        flash.cornerRadius = d / 2
        flash.backgroundColor = color.isLight ? color.cgColor : NSColor.white.cgColor
        flash.shadowColor = outline?.cgColor ?? color.cgColor
        flash.shadowOpacity = 1
        flash.shadowRadius = 40
        flash.shadowOffset = .zero
        flash.opacity = 0
        root.addSublayer(flash)
        let fo = CAKeyframeAnimation(keyPath: "opacity")
        fo.values = [0, 1, 0]
        fo.keyTimes = [0, 0.15, 1]
        fo.beginTime = t0
        fo.duration = 0.7
        fo.fillMode = .both
        fo.isRemovedOnCompletion = false
        flash.add(fo, forKey: "fade")
        let fs = CABasicAnimation(keyPath: "transform.scale")
        fs.fromValue = 0.3
        fs.toValue = 1.6
        fs.beginTime = t0
        fs.duration = 0.7
        fs.fillMode = .both
        fs.isRemovedOnCompletion = false
        flash.add(fs, forKey: "grow")

        for (k, delay) in [(0, 0.0), (1, 0.18)] {
            let r: CGFloat = 60
            let ring = CAShapeLayer()
            ring.bounds = CGRect(x: -r, y: -r, width: 2 * r, height: 2 * r)
            ring.position = p
            ring.path = CGPath(ellipseIn: CGRect(x: -r, y: -r, width: 2 * r, height: 2 * r), transform: nil)
            ring.fillColor = nil
            ring.strokeColor = color.cgColor
            ring.lineWidth = k == 0 ? 6 : 3
            ring.shadowColor = outline?.cgColor ?? color.cgColor
            ring.shadowOpacity = 1
            ring.shadowRadius = 14
            ring.shadowOffset = .zero
            ring.opacity = 0
            root.addSublayer(ring)
            let grow = CABasicAnimation(keyPath: "transform.scale")
            grow.fromValue = 0.2
            grow.toValue = 5.5
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [0, 1, 0]
            fade.keyTimes = [0, 0.1, 1]
            let g = CAAnimationGroup()
            g.animations = [grow, fade]
            g.beginTime = t0 + delay
            g.duration = 1.1
            g.timingFunction = CAMediaTimingFunction(name: .easeOut)
            g.fillMode = .both
            g.isRemovedOnCompletion = false
            ring.add(g, forKey: "burst")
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
    private let mailWatcher = MailWatcher()
    private var mailTimer: Timer?
    private var lastMailError: String?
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
    let firstRun: Bool   // 설정 파일을 이번에 처음 만들었는가 (이 맥에서 처음 켬)
    private var loginItem: NSMenuItem!

    init(demo: String?, firstRun: Bool = false) {
        self.demo = demo
        self.firstRun = firstRun
        super.init()
    }

    /// 처음 켰을 때: 필요한 권한·설정을 알려 주고, 로그인 시 자동 실행을 켤지 받는다
    private func welcome() {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "ChatAlert \(appVersion) 를 처음 실행했습니다"
        a.informativeText = """
            메뉴 막대의 종 아이콘이 ChatAlert 입니다. 알림을 읽으려면 권한이 필요합니다.

            1. 전체 디스크 접근 권한 (필수) — macOS 알림 기록과 Apple Mail 메일 색인을 읽습니다.
            2. 손쉬운 사용 (선택) — 카카오톡 배지 읽기, 알림 온 채팅방 창 앞으로 가져오기.

            목록에 ChatAlert 가 없으면 [+] 를 눌러 응용 프로그램 폴더의 ChatAlert 를 추가하세요.
            권한을 준 뒤에도 메뉴 막대 아이콘이 ⚠️ 이면 ChatAlert 를 종료했다가 다시 켜세요.

            @태그 감지를 쓰려면 [설정] 에서 내 표시 이름·Slack 사용자 ID 를 넣으세요(메뉴 막대 아이콘 → 설정…).
            """
        a.addButton(withTitle: "전체 디스크 접근 권한 열기")
        a.addButton(withTitle: "설정 열기")
        a.addButton(withTitle: "닫기")
        // 체크 상자는 '로그인 시 자동 실행' 으로 쓴다 (개발판은 LaunchAgent 가 이미 맡는다)
        if !LoginItem.byLaunchAgent {
            a.showsSuppressionButton = true
            a.suppressionButton?.title = "로그인할 때 자동으로 실행"
            a.suppressionButton?.state = .on
        }
        let r = a.runModal()
        if !LoginItem.byLaunchAgent, a.suppressionButton?.state == .on { LoginItem.set(true) }
        refreshLoginItem()
        switch r {
        case .alertFirstButtonReturn: openPrivacy()
        case .alertSecondButtonReturn: openSettings()
        default: break
        }
    }

    private func alertTranslocated() {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "ChatAlert 를 응용 프로그램 폴더로 옮겨 주세요"
        a.informativeText = """
            지금은 받은 자리(다운로드 폴더 등)에서 바로 열려 macOS 가 임시 위치에서 실행하고 있습니다.
            이 상태에선 권한과 로그인 항목이 유지되지 않습니다.

            Finder 에서 ChatAlert 를 '응용 프로그램' 폴더로 끌어다 놓은 뒤 거기서 다시 여세요.
            """
        a.addButton(withTitle: "종료")
        a.runModal()
        log("임시 위치(AppTranslocation)에서 실행돼 종료: \(Bundle.main.bundlePath)")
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
        if isTranslocated {
            // 임시 위치에서 돌면 권한을 줘도 다음 실행 때 풀린다 — 안내하고 끝낸다
            alertTranslocated()
            exit(0)
        }
        setupMenu()
        if firstRun { welcome() }
        cfgStamp = configStamp()
        log("시작 — 지켜보는 앱: \(watchedLabel), 내 이름: \(cfg.myNames), 모니터 \(NSScreen.screens.count)개")
        timer = Timer.scheduledTimer(withTimeInterval: cfg.pollInterval, repeats: true) { _ in
            MainActor.assumeIsolated { self.tick() }
        }
        tick()
        startKakaoBadgeWatch()
        startMailWatch()
        startUpdateCheck()
    }

    /// 메일 색인을 주기적으로 읽는다(알림 기록과 따로 돈다 — 색인이 커서 0.7초마다 읽을 까닭이 없다)
    private func startMailWatch() {
        mailTimer?.invalidate()
        mailTimer = nil
        guard cfg.mailEnabled else { return }
        mailTimer = Timer.scheduledTimer(withTimeInterval: cfg.mailPollInterval, repeats: true) { _ in
            MainActor.assumeIsolated { self.pollMail() }
        }
        pollMail()
    }

    private func pollMail() {
        let notes = mailWatcher.poll(cfg: cfg)
        if let e = mailWatcher.lastError {
            if e != lastMailError { log("메일 오류: \(e)"); lastMailError = e }
            return
        }
        lastMailError = nil
        for n in notes { handle(n) }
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
                              cfg: self.cfg, onConfirm: { bringForward(.kakao) })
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
            let oldMail = (cfg.mailEnabled, cfg.mailPollInterval)
            cfg = Config.load()
            log("설정 다시 읽음 — 내 이름: \(cfg.myNames)")
            if oldMail != (cfg.mailEnabled, cfg.mailPollInterval) { startMailWatch() }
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
                // 메일은 가짜 메일 대신 가장 최근 받은 메일을 열어 실제 [확인] 동작을 보인다
                if n.app == .mail {
                    log("시험 [확인] — 가장 최근 받은 메일을 엶")
                    openMail(MailWatcher.latestIncomingID(), cfg: self.cfg)
                } else {
                    bringForward(n.app)
                }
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
        case ("activity", .mail):
            // 메일의 버블은 거래·업데이트·프로모션 분류뿐이다
            var n = note("쿠팡", "", "[광고] 이번 주 특가 안내\n지금 바로 확인해 보세요.")
            n.extra["category"] = "3"
            present(kind: .activity, note: n, demo: true)
        case (_, .mail):
            present(kind: .dm, note: note("홍길동", "", "회의 자료 검토 부탁드립니다\n안녕하세요, 내일 회의 전에 첨부한 자료를 한 번 봐 주실 수 있을까요?"), demo: true)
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
        setupEditMenu()
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        // 아이콘을 눌렀을 때 어떤 프로그램인지 맨 위에 보인다(2026-12-16 사용자 지시)
        let nameItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        nameItem.attributedTitle = NSAttributedString(string: "ChatAlert — 메신저·메일 알림",
                                                      attributes: [.font: NSFont.boldSystemFont(ofSize: 13)])
        nameItem.isEnabled = false
        nameItem.toolTip = "버전 \(appVersion)"
        menu.addItem(nameItem)
        stateItem = NSMenuItem(title: "감시 중 — " + watchedLabel, action: nil, keyEquivalent: "")
        stateItem.isEnabled = false
        menu.addItem(stateItem)
        menu.addItem(.separator())
        // 앱마다 시험 항목을 서브메뉴로 둔다 (색·분류가 앱별로 다르므로)
        for a in NoteApp.allCases {
            let parent = NSMenuItem(title: "시험: \(a.label)", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            if a == .mail {
                // 메일은 태그가 없다: 새 메일(양쪽 빛줄기)과 분류 메일(버블)만
                sub.addItem(demoItem("새 메일 효과 (양쪽 빛줄기)", app: a, what: "dm"))
                sub.addItem(demoItem("거래·업데이트·프로모션 메일 버블", app: a, what: "activity"))
                parent.submenu = sub
                menu.addItem(parent)
                continue
            }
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
        let settings = item("설정…", #selector(openSettings))
        settings.keyEquivalent = ","
        menu.addItem(settings)
        menu.addItem(item("로그 열기", #selector(openLog)))
        menu.addItem(item("전체 디스크 접근 권한 설정 열기", #selector(openPrivacy)))
        menu.addItem(item("손쉬운 사용 권한 설정 열기", #selector(openAccessibility)))
        menu.addItem(.separator())
        updateItem = item("업데이트 확인…", #selector(updateMenu))
        menu.addItem(updateItem)
        loginItem = item("로그인 시 자동 실행", #selector(toggleLoginItem))
        menu.addItem(loginItem)
        refreshLoginItem()
        let ver = NSMenuItem(title: "버전 \(appVersion)", action: nil, keyEquivalent: "")
        ver.isEnabled = false
        menu.addItem(ver)
        menu.addItem(item("종료", #selector(quit)))
        status.menu = menu
        setState("감시 중 — " + watchedLabel, symbol: "bell.badge")
    }

    /// 로그인 항목 메뉴의 체크·문구를 지금 상태에 맞춘다
    private func refreshLoginItem() {
        guard let loginItem else { return }
        if LoginItem.byLaunchAgent {
            // build.sh 로 설치한 개발판: LaunchAgent 가 자동 실행을 맡으므로 여기서 바꾸지 않는다
            loginItem.title = "로그인 시 자동 실행 (build.sh 설치)"
            loginItem.state = .on
            loginItem.action = nil
        } else {
            loginItem.state = LoginItem.enabled ? .on : .off
        }
    }

    @objc private func toggleLoginItem() {
        LoginItem.set(!LoginItem.enabled)
        refreshLoginItem()
    }

    /// 메뉴 막대 앱(LSUIElement)은 주 메뉴가 없어 설정 창 입력란에서 ⌘X·⌘C·⌘V·⌘A·⌘Z·⌘W 가 먹지 않는다.
    /// 화면에 보이지 않는 주 메뉴에 편집 항목을 달아 단축키만 살린다.
    private func setupEditMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(NSMenuItem(title: "창 닫기", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        appItem.submenu = appMenu
        main.addItem(appItem)
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "편집")
        edit.addItem(NSMenuItem(title: "실행 취소", action: Selector(("undo:")), keyEquivalent: "z"))
        let redo = NSMenuItem(title: "다시 실행", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(redo)
        edit.addItem(.separator())
        edit.addItem(NSMenuItem(title: "오려두기", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        edit.addItem(NSMenuItem(title: "복사하기", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        edit.addItem(NSMenuItem(title: "붙이기", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        edit.addItem(NSMenuItem(title: "전체 선택", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main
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
        status.button?.toolTip = "ChatAlert — " + text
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
    /// JSON 은 텍스트 편집기로 연다 — 기본 앱으로 열면 .json 이 Xcode 에 묶인 맥에서 Xcode 설치 창이 뜬다(2026-12-17 실측)
    @objc private func openConfig() { openConfigInTextEdit() }

    // MARK: 업데이트

    private var updateItem: NSMenuItem!
    private var updateTimer: Timer?
    private var pendingRelease: Updater.Release?
    private var updating = false
    private var promptedVersion: String?     // 이번 실행에서 이미 물어본 판 ('나중에' 를 누르면 다시 묻지 않는다)

    /// 시작 15초 뒤 한 번, 그 뒤 6시간마다 새 판을 확인한다.
    /// build.sh 로 설치한 개발판은 소스에서 직접 빌드하므로 저절로 확인하지 않는다(메뉴로는 확인할 수 있다).
    private func startUpdateCheck() {
        let last = UserDefaults.standard.string(forKey: "lastRunVersion")
        if let last, last != appVersion { log("업데이트됨: \(last) → \(appVersion)") }
        UserDefaults.standard.set(appVersion, forKey: "lastRunVersion")
        guard !LoginItem.byLaunchAgent else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { self.checkForUpdate(manual: false) }
        updateTimer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { _ in
            MainActor.assumeIsolated { self.checkForUpdate(manual: false) }
        }
    }

    private func refreshUpdateItem() {
        guard let updateItem else { return }
        if updating {
            updateItem.title = "업데이트 받는 중…"
            updateItem.action = nil
        } else if let r = pendingRelease {
            updateItem.attributedTitle = NSAttributedString(string: "업데이트 설치 — \(r.version)",
                                                            attributes: [.font: NSFont.boldSystemFont(ofSize: 13)])
            updateItem.action = #selector(updateMenu)
        } else {
            updateItem.attributedTitle = nil
            updateItem.title = "업데이트 확인…"
            updateItem.action = #selector(updateMenu)
        }
    }

    @objc private func updateMenu() {
        if let r = pendingRelease { installUpdate(r) } else { checkForUpdate(manual: true) }
    }

    private func checkForUpdate(manual: Bool) {
        guard !updating, manual || cfg.autoUpdate else { return }
        Task {
            do {
                let r = try await Updater.latest()
                guard Updater.isNewer(r.version, than: appVersion) else {
                    pendingRelease = nil
                    refreshUpdateItem()
                    if manual { info("최신 버전입니다", "지금 쓰는 \(appVersion) 이 최신입니다.") }
                    return
                }
                pendingRelease = r
                refreshUpdateItem()
                log("새 판 있음: \(appVersion) → \(r.version)")
                if manual {
                    promptUpdate(r)
                } else if cfg.autoInstallUpdates {
                    installUpdate(r)
                } else if promptedVersion != r.version,
                          UserDefaults.standard.string(forKey: "skippedVersion") != r.version {
                    promptUpdate(r)
                }
            } catch {
                log("업데이트 확인 실패: \(error.localizedDescription)")
                if manual { info("업데이트를 확인하지 못했습니다", error.localizedDescription) }
            }
        }
    }

    private func promptUpdate(_ r: Updater.Release) {
        promptedVersion = r.version
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "ChatAlert \(r.version) 이 나왔습니다"
        let notes = r.notes.count > 600 ? String(r.notes.prefix(600)) + " …" : r.notes
        a.informativeText = "지금 쓰는 판은 \(appVersion) 입니다. 설치하면 ChatAlert 가 잠깐 꺼졌다 다시 켜집니다."
            + (notes.isEmpty ? "" : "\n\n" + notes)
        a.addButton(withTitle: "지금 설치")
        a.addButton(withTitle: "나중에")
        a.addButton(withTitle: "이 판 건너뛰기")
        switch a.runModal() {
        case .alertFirstButtonReturn: installUpdate(r)
        case .alertThirdButtonReturn: UserDefaults.standard.set(r.version, forKey: "skippedVersion")
        default: break
        }
    }

    /// 받아서 검사하고(체크섬·서명), 이 앱이 끝나면 바꿔 끼우고 다시 켜는 도우미를 띄운 뒤 끝낸다
    private func installUpdate(_ r: Updater.Release) {
        guard !updating else { return }
        updating = true
        refreshUpdateItem()
        Task {
            do {
                let staged = try await Updater.download(r, replacing: Bundle.main.bundleURL)
                try Updater.launchReplacer(newApp: staged.app, dest: Bundle.main.bundleURL, work: staged.work)
                log("업데이트 설치: \(appVersion) → \(r.version) — 다시 켬")
                exit(0)
            } catch {
                updating = false
                refreshUpdateItem()
                log("업데이트 실패: \(error.localizedDescription)")
                NSApp.activate(ignoringOtherApps: true)
                let a = NSAlert()
                a.messageText = "업데이트하지 못했습니다"
                a.informativeText = error.localizedDescription + "\n\nRelease 페이지에서 직접 받아 설치할 수 있습니다."
                a.addButton(withTitle: "Release 페이지 열기")
                a.addButton(withTitle: "닫기")
                if a.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(r.page) }
            }
        }
    }

    private func info(_ title: String, _ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.runModal()
    }

    private var settingsWindow: NSWindow?
    private var settingsModel: SettingsModel?
    /// 설정 창 — 열 때마다 config.json 을 새로 읽는다(그사이 JSON 을 손으로 고쳤을 수 있다)
    @objc func openSettings() {
        if let w = settingsWindow {
            if !w.isVisible { settingsModel?.reload() }
        } else {
            let model = SettingsModel()
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 780),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable],
                             backing: .buffered, defer: false)
            w.title = "ChatAlert 설정"
            w.isReleasedWhenClosed = false
            w.contentViewController = NSHostingController(rootView: SettingsView(m: model, close: { [weak w] in w?.close() }))
            w.setContentSize(NSSize(width: 760, height: 780))
            w.center()
            // 닫으면 다시 메뉴 막대 앱으로(Dock·⌘Tab 에서 빠진다)
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
                MainActor.assumeIsolated { _ = NSApp.setActivationPolicy(.accessory) }
            }
            settingsWindow = w
            settingsModel = model
        }
        // 설정 창이 떠 있는 동안은 Dock·⌘Tab 에 보이는 보통 앱 창으로 띄운다(Windows 판이 작업 표시줄에 뜨는 것처럼) —
        // 메뉴 막대 앱의 창은 다른 창 뒤로 가면 다시 찾을 길이 없다
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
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

// MARK: - 업데이트

/// GitHub Release 에서 새 판을 찾아 받아 바꿔 끼운다.
/// 받은 판은 ① 체크섬(.sha256) ② 서명 — 지금 앱과 같은 인증서로 서명됐는지(지정 요건) — 을 통과해야 설치한다.
/// 같은 인증서라야 macOS 가 같은 앱으로 알아봐 권한이 유지되고, 남이 만든 앱으로 바뀌지 않는다.
let updateRepo = "kjsk1504/ChatAlert"

struct UpdateError: LocalizedError {
    let errorDescription: String?
    init(_ s: String) { errorDescription = s }
}

enum Updater {
    struct Release {
        let version: String
        let notes: String
        let page: URL
        let zip: URL
        let sha: URL?
    }

    /// 확인할 주소. 시험할 때는 환경 변수 CHATALERT_UPDATE_FEED 로 같은 모양의 JSON(file:// 도 됨)을 줄 수 있다
    static var feedURL: URL {
        if let s = ProcessInfo.processInfo.environment["CHATALERT_UPDATE_FEED"], let u = URL(string: s) { return u }
        return URL(string: "https://api.github.com/repos/\(updateRepo)/releases/latest")!
    }

    private static func fetch(_ url: URL) async throws -> Data {
        var req = URLRequest(url: url, timeoutInterval: 60)
        req.setValue("ChatAlert/\(appVersion)", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let h = resp as? HTTPURLResponse, h.statusCode != 200 {
            throw UpdateError("\(url.host ?? url.path) 응답 \(h.statusCode)")
        }
        return data
    }

    static func latest() async throws -> Release {
        let data = try await fetch(feedURL)
        guard let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let tag = j["tag_name"] as? String else { throw UpdateError("Release 정보를 읽지 못함") }
        let ver = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let assets = j["assets"] as? [[String: Any]] ?? []
        func asset(_ name: String) -> URL? {
            (assets.first { $0["name"] as? String == name }?["browser_download_url"] as? String).flatMap(URL.init(string:))
        }
        guard let zip = asset("ChatAlert-\(ver).zip") else { throw UpdateError("\(ver) Release 에 zip 파일이 없음") }
        let page = (j["html_url"] as? String).flatMap(URL.init(string:))
            ?? URL(string: "https://github.com/\(updateRepo)/releases/latest")!
        return Release(version: ver, notes: j["body"] as? String ?? "", page: page,
                       zip: zip, sha: asset("ChatAlert-\(ver).sha256"))
    }

    /// "1.10.0" > "1.9.2" 처럼 숫자 단위로 비교한다
    static func isNewer(_ a: String, than b: String) -> Bool {
        func parts(_ v: String) -> [Int] { v.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 } }
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    /// 받은 앱이 지금 앱과 같은 서명 요건을 만족하는지 (같은 인증서·같은 식별자)
    static func sameSigner(_ newApp: URL) -> Bool {
        var selfCode: SecCode?, selfStatic: SecStaticCode?, requirement: SecRequirement?, newCode: SecStaticCode?
        guard SecCodeCopySelf([], &selfCode) == errSecSuccess, let sc = selfCode,
              SecCodeCopyStaticCode(sc, [], &selfStatic) == errSecSuccess, let ss = selfStatic,
              SecCodeCopyDesignatedRequirement(ss, [], &requirement) == errSecSuccess, let req = requirement,
              SecStaticCodeCreateWithPath(newApp as CFURL, [], &newCode) == errSecSuccess, let nc = newCode
        else { return false }
        let flags = SecCSFlags(rawValue: UInt32(kSecCSCheckAllArchitectures) | UInt32(kSecCSStrictValidate))
        return SecStaticCodeCheckValidity(nc, flags, req) == errSecSuccess
    }

    /// zip 을 받아 체크섬을 맞추고 풀어서 서명을 검사한다. 바꿔 끼울 앱과 같은 볼륨의 임시 폴더에 둔다.
    static func download(_ r: Release, replacing dest: URL) async throws -> (app: URL, work: URL) {
        let fm = FileManager.default
        let work = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: dest, create: true)
        do {
            guard let shaURL = r.sha else { throw UpdateError("\(r.version) Release 에 체크섬 파일이 없음") }
            let zipData = try await fetch(r.zip)
            let shaText = String(decoding: try await fetch(shaURL), as: UTF8.self)
            let want = shaText.split(separator: "\n")
                .first { $0.hasSuffix("ChatAlert-\(r.version).zip") }?
                .split(separator: " ").first.map { $0.lowercased() }
            let got = SHA256.hash(data: zipData).map { String(format: "%02x", $0) }.joined()
            guard let want, want == got else { throw UpdateError("받은 파일의 체크섬이 맞지 않음") }

            let zip = work.appendingPathComponent("update.zip")
            try zipData.write(to: zip)
            let out = work.appendingPathComponent("new")
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            p.arguments = ["-x", "-k", zip.path, out.path]
            try p.run()
            p.waitUntilExit()
            guard p.terminationStatus == 0 else { throw UpdateError("zip 을 풀지 못함") }
            let app = out.appendingPathComponent("ChatAlert.app")
            guard Bundle(url: app)?.bundleIdentifier == Bundle.main.bundleIdentifier else {
                throw UpdateError("받은 파일에 ChatAlert 앱이 없음")
            }
            guard sameSigner(app) else {
                throw UpdateError("새 판의 서명이 지금 앱과 달라 자동으로 바꾸지 않았습니다(바꾸면 권한이 풀림).")
            }
            return (app, work)
        } catch {
            try? fm.removeItem(at: work)
            throw error
        }
    }

    /// 이 앱이 끝나기를 기다렸다가 새 앱으로 바꿔 끼우고 다시 켜는 셸을 띄운다.
    /// 이 앱과 함께 끝나지 않게 따로 프로세스 그룹을 준다.
    static func launchReplacer(newApp: URL, dest: URL, work: URL) throws {
        guard FileManager.default.isWritableFile(atPath: dest.deletingLastPathComponent().path) else {
            throw UpdateError("\(dest.deletingLastPathComponent().path) 에 쓸 수 없음")
        }
        let script = """
            while /bin/kill -0 "$1" 2>/dev/null; do /bin/sleep 0.2; done
            if /bin/mv "$3" "$4/old.app"; then
              /bin/mv "$2" "$3" || /bin/mv "$4/old.app" "$3"
            fi
            /usr/bin/open "$3"
            # 새 앱이 뜨지 않았으면 한 번 더 연다
            /bin/sleep 6
            /usr/bin/pgrep -x ChatAlert >/dev/null || /usr/bin/open "$3"
            /bin/rm -rf "$4"
            """
        let args = ["/bin/sh", "-c", script, "chatalert-update", String(getpid()), newApp.path, dest.path, work.path]
        var attr: posix_spawnattr_t? = nil
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP))
        posix_spawnattr_setpgroup(&attr, 0)
        var cargs = args.map { strdup($0) } + [nil]
        defer { cargs.forEach { free($0) } }
        var pid: pid_t = 0
        let rc = posix_spawn(&pid, "/bin/sh", nil, &attr, &cargs, environ)
        guard rc == 0 else { throw UpdateError("바꿔 끼울 도우미를 띄우지 못함(\(rc))") }
    }
}

// MARK: - 설정 창

/// JSON 설정 파일을 텍스트 편집기로 연다
func openConfigInTextEdit() {
    _ = ensureConfig()
    let url = URL(fileURLWithPath: configPath)
    if let te = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit") {
        NSWorkspace.shared.open([url], withApplicationAt: te, configuration: NSWorkspace.OpenConfiguration())
    } else {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}

/// 설정 창이 고치는 값. 열 때 config.json 을 읽고 [저장] 할 때 다시 쓴다.
/// 창에 없는 키(손으로 넣은 키·앞으로 늘어날 키)는 그대로 남긴다. 앱은 파일이 바뀐 것을 보고 바로 다시 읽는다.
final class SettingsModel: ObservableObject {
    // 나
    @Published var names = ""
    @Published var userIDs = ""
    @Published var emails = ""
    // 앱별
    @Published var colors: [NoteApp: Color] = [:]
    @Published var dirs: [NoteApp: SweepDir] = [:]
    @Published var cornerScreens: [NoteApp: String] = [:]
    @Published var hide: Set<NoteApp> = []
    // 효과
    @Published var sweepSeconds = 1.3
    @Published var holdSeconds = 2.8
    @Published var cardSeconds = 15.0
    @Published var bubbleSeconds = 7.0
    @Published var bubbleMax = 4.0
    @Published var bubbleOnMainScreen = true
    @Published var mainScreenBubbleOffset = 96.0
    @Published var quietWhenAppFrontmost = false
    // 분류
    @Published var dmTitleHeuristic = true
    @Published var discordChannelHeuristic = true
    @Published var kakaoMutedBubble = true
    @Published var kakaoMutedWaitSeconds = 8.0
    @Published var teamID = ""
    // 메일
    @Published var mailEnabled = true
    @Published var mailBubble: Set<Int> = []
    @Published var mailMaxAgeMinutes = 30.0
    @Published var mailOpenWith = "mail"
    @Published var gmailAccount = ""
    // 고급
    @Published var pollInterval = 0.7
    @Published var mailPollInterval = 2.0
    @Published var logBodyChars = 60.0
    @Published var autoUpdate = true
    @Published var autoInstallUpdates = true

    @Published var message = ""   // 저장 결과

    static let mailCategories: [(Int, String, String)] = [
        (0, "primary", "주요"), (1, "transactions", "거래"), (2, "updates", "업데이트"), (3, "promotions", "프로모션")]

    init() { reload() }

    func reload() {
        let c = Config.load()
        names = c.myNames.joined(separator: ", ")
        userIDs = c.myUserIDs.joined(separator: ", ")
        emails = c.myEmails.joined(separator: ", ")
        colors = Dictionary(uniqueKeysWithValues: NoteApp.allCases.map { ($0, Color(nsColor: c.color(for: $0))) })
        dirs = c.sweepDir
        cornerScreens = c.cornerScreens
        hide = c.hideContentApps
        sweepSeconds = c.sweepSeconds; holdSeconds = c.holdSeconds; cardSeconds = c.cardSeconds
        bubbleSeconds = c.bubbleSeconds; bubbleMax = Double(c.bubbleMax)
        bubbleOnMainScreen = c.bubbleOnMainScreen; mainScreenBubbleOffset = c.mainScreenBubbleOffset
        quietWhenAppFrontmost = c.quietWhenAppFrontmost
        dmTitleHeuristic = c.dmTitleHeuristic; discordChannelHeuristic = c.discordChannelHeuristic
        kakaoMutedBubble = c.kakaoMutedBubble; kakaoMutedWaitSeconds = c.kakaoMutedWaitSeconds
        teamID = c.teamID
        mailEnabled = c.mailEnabled; mailBubble = c.mailBubbleCategories; mailMaxAgeMinutes = c.mailMaxAgeMinutes
        mailOpenWith = c.mailOpenWith; gmailAccount = c.gmailAccount
        pollInterval = c.pollInterval; mailPollInterval = c.mailPollInterval; logBodyChars = Double(c.logBodyChars)
        autoUpdate = c.autoUpdate; autoInstallUpdates = c.autoInstallUpdates
        message = ""
    }

    /// "홍길동, Gildong" → ["홍길동", "Gildong"] (쉼표·줄바꿈으로 나눈다)
    static func list(_ s: String) -> [String] {
        s.split(whereSeparator: { $0 == "," || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    static func hex(_ c: Color) -> String {
        let n = NSColor(c).usingColorSpace(.sRGB) ?? .white
        func b(_ x: CGFloat) -> Int { Int((min(max(x, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", b(n.redComponent), b(n.greenComponent), b(n.blueComponent))
    }

    func save() {
        var j: [String: Any] = [:]
        if let d = FileManager.default.contents(atPath: configPath),
           let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] { j = o }
        j["myNames"] = Self.list(names)
        j["myUserIDs"] = Self.list(userIDs)
        j["myEmails"] = Self.list(emails)
        j["appColors"] = Dictionary(uniqueKeysWithValues: NoteApp.allCases.map { ($0.rawValue, Self.hex(colors[$0] ?? .white)) })
        j["sweepDirections"] = Dictionary(uniqueKeysWithValues: NoteApp.allCases.map { ($0.rawValue, (dirs[$0] ?? $0.defaultSweep).rawValue) })
        j["cornerScreens"] = Dictionary(uniqueKeysWithValues: NoteApp.allCases.map { ($0.rawValue, cornerScreens[$0] ?? "auto") })
        j["hideContent"] = NoteApp.allCases.filter { hide.contains($0) }.map(\.rawValue)
        j["sweepSeconds"] = sweepSeconds; j["holdSeconds"] = holdSeconds; j["cardSeconds"] = cardSeconds
        j["bubbleSeconds"] = bubbleSeconds; j["bubbleMax"] = Int(bubbleMax)
        j["bubbleOnMainScreen"] = bubbleOnMainScreen; j["mainScreenBubbleOffset"] = mainScreenBubbleOffset
        j["quietWhenAppFrontmost"] = quietWhenAppFrontmost
        j.removeValue(forKey: "quietWhenSlackFrontmost")   // 예전 키 — 새 키와 어긋나지 않게 뺀다
        j["dmTitleHeuristic"] = dmTitleHeuristic; j["discordChannelHeuristic"] = discordChannelHeuristic
        j["kakaoMutedBubble"] = kakaoMutedBubble; j["kakaoMutedWaitSeconds"] = kakaoMutedWaitSeconds
        j["teamID"] = teamID.trimmingCharacters(in: .whitespaces)
        j["mailEnabled"] = mailEnabled
        j["mailBubbleCategories"] = Self.mailCategories.filter { mailBubble.contains($0.0) }.map { $0.1 }
        j["mailMaxAgeMinutes"] = mailMaxAgeMinutes
        j["mailOpenWith"] = mailOpenWith
        j["gmailAccount"] = gmailAccount.trimmingCharacters(in: .whitespaces)
        j["pollInterval"] = pollInterval; j["mailPollInterval"] = mailPollInterval; j["logBodyChars"] = Int(logBodyChars)
        j["autoUpdate"] = autoUpdate; j["autoInstallUpdates"] = autoInstallUpdates
        do {
            let data = try JSONSerialization.data(withJSONObject: j, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            try FileManager.default.createDirectory(atPath: (configPath as NSString).deletingLastPathComponent,
                                                    withIntermediateDirectories: true)
            try data.write(to: URL(fileURLWithPath: configPath), options: .atomic)
            log("설정 창에서 저장")
            message = "저장했습니다 — 바로 적용됩니다"
        } catch {
            log("설정 저장 실패: \(error.localizedDescription)")
            message = "저장하지 못했습니다: \(error.localizedDescription)"
        }
    }
}

struct SettingsView: View {
    @ObservedObject var m: SettingsModel
    var close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("내 표시 이름", text: $m.names, prompt: Text("홍길동, Gildong"))
                    TextField("Slack 사용자 ID", text: $m.userIDs, prompt: Text("U0XXXXXXXXX"))
                    TextField("내 메일 주소", text: $m.emails, prompt: Text("me@example.com"))
                } header: {
                    Text("나")
                } footer: {
                    note("여러 개는 쉼표로 나눕니다. 메시지에 이름·ID 가 들어 있으면 @태그로 봅니다. 내 주소에서 온 메일은 띄우지 않습니다.")
                }

                Section {
                    ForEach(NoteApp.allCases, id: \.self) { a in
                        HStack(spacing: 12) {
                            Text(a.label).frame(width: 64, alignment: .leading)
                            // 색: 견본 + 값(Windows 판과 같게), 견본을 누르면 색 고르기 창
                            HStack(spacing: 6) {
                                ColorPicker("", selection: Binding(get: { m.colors[a] ?? .white }, set: { m.colors[a] = $0 }),
                                            supportsOpacity: false)
                                    .labelsHidden()
                                Text(SettingsModel.hex(m.colors[a] ?? .white))
                                    .font(.system(.body, design: .monospaced))
                            }
                            .frame(width: 120, alignment: .leading)
                            Picker("", selection: Binding(get: { m.dirs[a] ?? a.defaultSweep }, set: { m.dirs[a] = $0 })) {
                                Text("자동 — 반대편 모니터부터").tag(SweepDir.auto)
                                Text("← 왼쪽으로").tag(SweepDir.left)
                                Text("오른쪽으로 →").tag(SweepDir.right)
                                Text("↑ 위로").tag(SweepDir.up)
                                Text("↓ 아래로").tag(SweepDir.down)
                                Text("양옆 → 가운데").tag(SweepDir.both)
                                Text("위아래 → 가운데").tag(SweepDir.updown)
                                Text("네 꼭짓점 → 한 점").tag(SweepDir.corners)
                            }
                            .labelsHidden()
                            .frame(width: 200)
                            // 네 꼭짓점을 고르면 어느 모니터에서 할지 고르는 칸이 나온다
                            if (m.dirs[a] ?? a.defaultSweep) == .corners {
                                Picker("", selection: Binding(get: { m.cornerScreens[a] ?? "auto" }, set: { m.cornerScreens[a] = $0 })) {
                                    Text("앱 창이 있는 모니터").tag("auto")
                                    Text("주 모니터").tag("primary")
                                    ForEach(NSScreen.screens.map(\.localizedName), id: \.self) { n in Text(n).tag(n) }
                                    let saved = m.cornerScreens[a] ?? "auto"
                                    if saved != "auto", saved != "primary", !NSScreen.screens.contains(where: { $0.localizedName == saved }) {
                                        Text("연결 안 된 모니터 (\(saved))").tag(saved)
                                    }
                                }
                                .labelsHidden()
                                .frame(width: 170)
                                .help("네 꼭짓점 빛이 모일 모니터")
                            }
                            Spacer()
                            Toggle("내용 숨김", isOn: Binding(get: { m.hide.contains(a) },
                                                           set: { if $0 { m.hide.insert(a) } else { m.hide.remove(a) } }))
                        }
                    }
                } header: {
                    Text("앱별 색·빛줄기 방향")
                } footer: {
                    note("자동은 앱 창이 있는 자리의 반대편 끝 모니터에서 빛줄기가 출발합니다(창이 안 보이면 노트북 화면 기준). 모니터를 위아래로 쌓아 두었으면 자동은 세로로 지나갑니다. 네 꼭짓점은 고른 모니터의 네 모서리에서 빛이 나와 앱 창(없으면 화면 가운데)으로 모입니다. 내용 숨김을 켠 앱은 보낸 사람·본문 없이 '새 메시지가 왔습니다'만 띄웁니다.")
                }

                Section("효과") {
                    num("빛줄기가 지나가는 시간", $m.sweepSeconds, 0.3...5, 0.1, "초")
                    num("도착 뒤 테두리가 남는 시간", $m.holdSeconds, 0.5...10, 0.1, "초")
                    num("태그·DM 카드가 남는 시간", $m.cardSeconds, 3...120, 1, "초")
                    num("버블이 떠 있는 시간", $m.bubbleSeconds, 1...60, 1, "초")
                    num("모니터마다 버블 최대 수", $m.bubbleMax, 1...10, 1, "개")
                    Toggle("주 모니터에도 버블 띄우기", isOn: $m.bubbleOnMainScreen)
                    if m.bubbleOnMainScreen {
                        num("주 모니터에서 버블을 내리는 높이", $m.mainScreenBubbleOffset, 0...400, 4, "pt")
                    }
                    Toggle("그 앱을 보고 있을 때는 띄우지 않기", isOn: $m.quietWhenAppFrontmost)
                }

                Section("분류") {
                    Toggle("Slack: 제목 모양으로 1:1 DM 추정", isOn: $m.dmTitleHeuristic)
                    TextField("Slack 팀 ID", text: $m.teamID, prompt: Text("비우면 자동으로 찾음"))
                    Toggle("Discord: (#채널) 표시로 서버 채널 가려내기", isOn: $m.discordChannelHeuristic)
                    Toggle("카카오톡: 알림 꺼진 채팅방도 버블로 (손쉬운 사용 권한 필요)", isOn: $m.kakaoMutedBubble)
                    if m.kakaoMutedBubble {
                        num("배지가 는 뒤 알림을 기다리는 시간", $m.kakaoMutedWaitSeconds, 1...30, 1, "초")
                    }
                }

                Section {
                    Toggle("새 메일 알림 (Apple Mail)", isOn: $m.mailEnabled)
                    if m.mailEnabled {
                        LabeledContent("버블로만 띄울 분류") {
                            HStack {
                                ForEach(SettingsModel.mailCategories, id: \.0) { c in
                                    Toggle(c.2, isOn: Binding(get: { m.mailBubble.contains(c.0) },
                                                              set: { if $0 { m.mailBubble.insert(c.0) } else { m.mailBubble.remove(c.0) } }))
                                        .toggleStyle(.checkbox)
                                }
                            }
                        }
                        num("이보다 오래된 메일은 무시", $m.mailMaxAgeMinutes, 1...1440, 5, "분")
                        Picker("[확인] 으로 열 곳", selection: $m.mailOpenWith) {
                            Text("Apple Mail").tag("mail")
                            Text("Chrome 의 Gmail").tag("gmail")
                        }
                        if m.mailOpenWith == "gmail" {
                            TextField("Gmail 계정", text: $m.gmailAccount, prompt: Text("비우면 Mail 계정 주소로 찾음"))
                        }
                    }
                } header: {
                    Text("메일")
                } footer: {
                    note("고르지 않은 분류(보통 '주요')는 양쪽 끝 모니터에서 빛이 와 가운데에서 만납니다.")
                }

                Section {
                    Toggle("새 판을 자동으로 확인 (GitHub Release)", isOn: $m.autoUpdate)
                    if m.autoUpdate {
                        Toggle("새 판이 있으면 묻지 않고 설치", isOn: $m.autoInstallUpdates)
                    }
                } header: {
                    Text("업데이트 — 지금 \(appVersion)")
                } footer: {
                    note("시작하고 15초 뒤, 그 뒤 6시간마다 확인합니다. 메뉴의 '업데이트 확인…' 으로 바로 확인할 수도 있습니다.")
                }

                Section {
                    num("알림 기록을 읽는 주기", $m.pollInterval, 0.3...5, 0.1, "초")
                    num("메일 색인을 읽는 주기", $m.mailPollInterval, 0.5...30, 0.5, "초")
                    num("로그에 남길 본문 글자 수", $m.logBodyChars, 0...500, 10, "자")
                    HStack {
                        Button("JSON 파일 직접 편집") { openConfigInTextEdit() }
                        Button("Finder 에서 보기") {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: configPath)])
                        }
                        Button("로그 열기") { NSWorkspace.shared.open(URL(fileURLWithPath: logPath)) }
                    }
                } header: {
                    Text("고급")
                } footer: {
                    note("설정 파일: \(configPath)")
                }
            }
            .formStyle(.grouped)
            .toggleStyle(.checkbox)   // 켜고 끄는 항목은 Windows 판처럼 체크박스로

            Divider()
            HStack {
                Text(m.message).font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("되돌리기") { m.reload() }
                Button("닫기") { close() }.keyboardShortcut(.cancelAction)
                Button("저장") { m.save() }
                    .keyboardShortcut("s", modifiers: .command)
                    .buttonStyle(.borderedProminent)
            }
            .padding(12)
        }
        .frame(minWidth: 560, minHeight: 480)
    }

    private func note(_ s: String) -> some View {
        Text(s).font(.caption).foregroundStyle(.secondary)
    }

    /// 숫자 한 줄: 이름 … [값] 단위 [−][+] (Windows 판과 같은 모양 — 값은 직접 적을 수도 있다)
    private func num(_ title: String, _ v: Binding<Double>, _ r: ClosedRange<Double>, _ step: Double, _ unit: String) -> some View {
        let digits = step < 1 ? 1 : 0
        // 걸음 단위로 맞추고 범위 안으로
        func set(_ x: Double) {
            let q = ((x / step).rounded() * step * 10).rounded() / 10
            v.wrappedValue = min(max(q, r.lowerBound), r.upperBound)
        }
        return HStack(spacing: 6) {
            Text(title)
            Spacer()
            TextField("", value: v, format: .number.precision(.fractionLength(digits)))
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(width: 64)
            Text(unit)
                .foregroundStyle(.secondary)
                .frame(width: 24, alignment: .leading)
            Button("−") { set(v.wrappedValue - step) }
            Button("+") { set(v.wrappedValue + step) }
        }
    }
}

// MARK: - 시작

let args = CommandLine.arguments
var demoArg: String?
if let i = args.firstIndex(of: "--demo") { demoArg = i + 1 < args.count ? args[i + 1] : "mention" }

// 분류 규칙 점검 (카카오톡·Discord 알림 형식을 로그로 확인한 뒤 규칙을 맞출 때 쓴다):
//   ChatAlert --classify <slack|kakao|discord|chatplus> "제목" "부제" "본문"   (메일은 분류 번호로 나뉘어 해당 없음)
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

// 카카오톡 [확인] 점검: 이름이 같은 채팅방 창(없으면 목록 창)을 앞으로 가져온다
//   ChatAlert --kakao-room "형"
if let i = args.firstIndex(of: "--kakao-room") {
    let name = i + 1 < args.count ? args[i + 1] : ""
    MainActor.assumeIsolated { bringForward(.kakao, names: [name]) }
    RunLoop.main.run(until: Date().addingTimeInterval(4))
    exit(0)
}

// 메일 [확인] 점검: 가장 최근 받은 메일을 [확인]과 똑같이 연다
//   ChatAlert --mail-open-latest
if args.contains("--mail-open-latest") {
    MainActor.assumeIsolated { openMail(MailWatcher.latestIncomingID(), cfg: Config.load()) }
    RunLoop.main.run(until: Date().addingTimeInterval(1))
    exit(0)
}

// 메일 판별 점검: 맨 끝 N 행을 새 메일처럼 판별해 보인다(받은 지 오래됐거나 읽은 것도 띄울 것으로 친다)
//   ChatAlert --mail-recent 20
if let i = args.firstIndex(of: "--mail-recent") {
    let back = Int64(i + 1 < args.count ? args[i + 1] : "20") ?? 20
    var cfg = Config.load()
    cfg.mailMaxAgeMinutes = 1e9
    let w = MailWatcher(settleSeconds: 0, startBack: back, includeRead: true)
    let notes = w.poll(cfg: cfg)
    if let e = w.lastError { print("오류: \(e)"); exit(1) }
    for n in notes {
        let (kind, why) = classify(n, cfg)
        let how = kind == .activity ? "버블" : "양쪽 빛줄기"
        print("\(n.uuid) → \(how) (\(why)) | 보낸이=\(n.title.prefix(12)) | 제목=\(n.body.split(separator: "\n").first.map { String($0.prefix(20)) } ?? "") | 열기=\(n.iden.isEmpty ? "없음" : "message://")")
    }
    print("새 메일로 칠 것 \(notes.count)통 (건너뛴 이유는 로그에)")
    exit(0)
}

if demoArg == nil {
    // 이미 떠 있으면 하나만 둔다
    // 업데이트로 다시 켤 때는 방금 끝난 옛 앱이 실행 목록에 잠깐 남아 있어, 새 앱이 스스로 꺼진 적이 있다
    // (2026-12-17 1.0.9 → 1.1.0). 프로세스가 정말 살아 있는지 보고, 3초까지 끝나기를 기다린다.
    let me = Bundle.main.bundleIdentifier ?? ""
    func others() -> [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: me).filter {
            $0.processIdentifier != getpid() && !$0.isTerminated && kill($0.processIdentifier, 0) == 0
        }
    }
    var running = others()
    let until = Date().addingTimeInterval(3)
    while !me.isEmpty && !running.isEmpty && Date() < until {
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        running = others()
    }
    if !me.isEmpty && !running.isEmpty {
        log("이미 떠 있어 끝냄 (pid \(running.map { $0.processIdentifier }))")
        exit(0)
    }
}

// 처음 켠 맥이면 설정 파일을 만든다 (시험 모드는 설정을 건드리지 않는다)
let firstRun = demoArg == nil ? ensureConfig() : false

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = MainActor.assumeIsolated { App(demo: demoArg, firstRun: firstRun) }
app.delegate = delegate
app.run()
