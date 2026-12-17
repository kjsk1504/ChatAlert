// 알림 읽기 — Windows 알림 기록(wpndatabase.db)과 카카오톡 PC 의 자체 알림 창

using System;
using System.Collections.Generic;
using System.Linq;
using System.Text;
using System.Xml.Linq;

namespace ChatAlert;

/// Windows 알림 기록에서 지켜보는 앱의 토스트 알림만 읽는다.
/// 기록은 %LOCALAPPDATA%\Microsoft\Windows\Notifications\wpndatabase.db (SQLite, WAL) 이고
/// Notification 표의 Payload 가 토스트 XML, HandlerId → NotificationHandler.PrimaryId 가 보낸 앱의 AUMID 다.
/// ArrivalTime 은 FILETIME(1601-01-01 UTC 부터 100ns 단위)이다. (실측 2026-12-17)
sealed class ToastWatcher
{
    readonly HashSet<string> seen = new();
    readonly Queue<string> seenOrder = new();
    // 시작 이전 알림은 다시 띄우지 않는다
    long since = DateTime.UtcNow.ToFileTimeUtc() - 3 * 10_000_000L;
    public string? LastError { get; private set; }

    public List<AlertNote> Poll(Config cfg)
    {
        var outList = new List<AlertNote>();
        int rc = Sqlite.Open(Paths.NotifDB, out var db);
        try
        {
            if (rc != Sqlite.OK)
            {
                LastError = $"알림 기록 열기 실패({rc}): {Sqlite.Error(db)}";
                return outList;
            }
            Sqlite.BusyTimeout(db, 300);
            const string sql = @"SELECT n.Id, n.ArrivalTime, h.PrimaryId, n.Payload
                FROM Notification n JOIN NotificationHandler h ON h.RecordId = n.HandlerId
                WHERE n.Type = 'toast' AND n.ArrivalTime >= ?1 ORDER BY n.ArrivalTime";
            if (Sqlite.Prepare(db, sql, out var st) != Sqlite.OK)
            {
                LastError = "알림 기록 읽기 실패: " + Sqlite.Error(db);
                return outList;
            }
            try
            {
                Sqlite.BindInt64(st, 1, since);
                long newest = since;
                while (true)
                {
                    int s = Sqlite.Step(st);
                    if (s != Sqlite.ROW)
                    {
                        if (s != Sqlite.DONE) { LastError = "알림 기록 읽기 실패: " + Sqlite.Error(db); return outList; }
                        break;
                    }
                    long id = Sqlite.ColumnInt64(st, 0);
                    long at = Sqlite.ColumnInt64(st, 1);
                    newest = Math.Max(newest, at);
                    // 같은 Id 가 내용만 바뀌어 다시 들어오는 때가 있어(휴대폰 연결의 대화 묶음 알림) 도착 시각까지 함께 본다
                    var key = $"{id}:{at}";
                    if (seen.Contains(key)) continue;
                    Remember(key);
                    var aumid = Sqlite.Text(st, 2);
                    var payload = Encoding.UTF8.GetString(Sqlite.Blob(st, 3));
                    var app = Match(cfg, aumid, payload);
                    if (app == null) continue;
                    var n = Parse(app.Value, aumid, payload);
                    if (n != null) { n.Extra["id"] = id.ToString(); outList.Add(n); }
                }
                LastError = null;
                // 늦게 기록되는 알림을 놓치지 않도록 2분 여유를 둔다(중복은 Id·시각으로 거른다)
                since = Math.Max(since, newest - 120 * 10_000_000L);
            }
            finally { Sqlite.Finalize(st); }
        }
        finally { if (db != IntPtr.Zero) Sqlite.Close(db); }
        return outList;
    }

    void Remember(string key)
    {
        seen.Add(key);
        seenOrder.Enqueue(key);
        while (seenOrder.Count > 3000) seen.Remove(seenOrder.Dequeue());
    }

    /// 발신자 AUMID(와 알림 내용)로 어느 앱의 알림인지 정한다
    public static NoteApp? Match(Config cfg, string aumid, string payload)
    {
        var low = aumid.ToLowerInvariant();
        string? lowPayload = null;
        foreach (var app in NoteAppInfo.All)
        {
            if (app == NoteApp.Mail && !cfg.MailEnabled) continue;
            foreach (var rule in cfg.Sources[app])
            {
                var parts = rule.Split('|', 2);
                if (parts[0].Length == 0 || !low.Contains(parts[0])) continue;
                if (parts.Length == 2 && parts[1].Length > 0)
                {
                    lowPayload ??= payload.ToLowerInvariant();
                    if (!lowPayload.Contains(parts[1])) continue;
                }
                return app;
            }
        }
        return null;
    }

    /// 토스트 XML → 알림. 첫 글자 칸이 제목, 나머지가 본문이다(ToastGeneric 형식).
    public static AlertNote? Parse(NoteApp app, string aumid, string payload)
    {
        XElement root;
        try { root = XElement.Parse(payload); } catch { return null; }
        var n = new AlertNote { App = app, Source = aumid };
        var binding = root.Descendants("binding").FirstOrDefault();
        var texts = new List<string>();
        if (binding != null)
            foreach (var t in binding.Descendants("text"))
            {
                var v = t.Value.Trim();
                if ((string?)t.Attribute("placement") == "attribution") { n.Extra["attribution"] = v; continue; }
                if (v.Length > 0) texts.Add(v);
            }
        n.Title = texts.FirstOrDefault() ?? "";
        n.Body = string.Join("\n", texts.Skip(1));
        if ((string?)root.Attribute("launch") is { Length: > 0 } launch) n.Extra["launch"] = launch;
        // 버튼·입력 칸에 실린 인자(채널 주소 등)도 남긴다 — 분류·이동 규칙을 실제 알림으로 맞추려고
        int i = 0;
        foreach (var a in root.Descendants("action"))
            if ((string?)a.Attribute("arguments") is { Length: > 0 } args) n.Extra[$"action[{i++}]"] = args;
        n.Extra["aumid"] = aumid;
        return n;
    }
}

/// 카카오톡 PC 는 Windows 알림을 쓰지 않고 화면 오른쪽 아래에 자체 알림 창을 띄운다.
/// 그 창이 새로 나타나는 것을 보고 '알림 허용 채팅방'의 새 메시지로 친다(맥 판에서 카카오톡 알림 = 빛줄기와 같음).
/// 알림 창은 직접 그린 창(EVA_Window 계열)이라 보낸 사람·내용은 읽지 못한다 — 기본 설정이 내용 숨김이라 쓰지 않는다.
/// 판정에 쓰는 창 모양(클래스·크기·위치)은 실제 알림으로 아직 못 맞췄다. 새로 뜨는 카카오톡 창은 모두 로그에 남긴다.
sealed class KakaoPopupWatcher
{
    HashSet<IntPtr> visible = new();
    bool primed;

    public List<AlertNote> Poll(List<Monitor> monitors)
    {
        var outList = new List<AlertNote>();
        var pids = Native.Pids(NoteApp.Kakao.ProcessNames());
        var now = new HashSet<IntPtr>();
        if (pids.Count > 0)
            foreach (var h in Native.TopWindows(h => Native.IsWindowVisible(h) && pids.Contains(Native.Pid(h)) && !Native.IsCloaked(h)))
                now.Add(h);
        if (primed)
            foreach (var h in now.Where(h => !visible.Contains(h)))
            {
                var cls = Native.Class(h);
                var title = Native.Text(h);
                var r = Native.Bounds(h);
                var isPopup = LooksLikePopup(cls, title, r, monitors, out var why);
                Log.Write($"[카카오톡 창] 새 창 cls={cls} 제목=[{title}] 위치={r} → {(isPopup ? "알림 창" : "알림 아님")} ({why})");
                if (!isPopup) continue;
                var n = new AlertNote { App = NoteApp.Kakao, Title = "카카오톡 알림", Source = "kakao-popup" };
                n.Extra["cls"] = cls;
                n.Extra["rect"] = r.ToString();
                n.Extra["hwnd"] = h.ToInt64().ToString();
                outList.Add(n);
            }
        visible = now;
        primed = true;
        return outList;
    }

    /// 카카오톡 알림 창 모양: 제목 없는 작은 창이 어떤 모니터 작업 영역의 왼쪽이나 오른쪽 가장자리에 붙어 뜬다.
    /// 팝업 위치는 카카오톡 설정에서 바꿀 수 있어(설정 > 알림 > 표시 위치) 네 구석을 다 받는다.
    /// 목록 창 안에 뜨는 제목 없는 창(로그아웃 안내 같은 대화 상자 — 실측 262x165)은 뺀다.
    public static bool LooksLikePopup(string cls, string title, RECT r, List<Monitor> monitors, out string why)
    {
        if (!cls.StartsWith("EVA_", StringComparison.Ordinal)) { why = "카카오톡 창 클래스가 아님"; return false; }
        if (title.Length > 0) { why = "제목 있음(목록·채팅방 창)"; return false; }
        if (r.Width < 150 || r.Width > 560 || r.Height < 50 || r.Height > 400) { why = $"크기 {r.Width}x{r.Height} 가 알림 창 같지 않음"; return false; }
        var main = Opener.MainWindow(NoteApp.Kakao);
        if (main != IntPtr.Zero)
        {
            var mr = Native.Bounds(main);
            if (r.Left >= mr.Left && r.Right <= mr.Right && r.Top >= mr.Top && r.Bottom <= mr.Bottom)
            { why = "카카오톡 목록 창 안의 대화 상자"; return false; }
        }
        var m = Monitor.At(monitors, r.CenterX, r.CenterY);
        if (m == null) { why = "어느 모니터에도 없음"; return false; }
        var w = m.Work;
        double fromRight = w.Right - r.Right, fromLeft = r.Left - w.Left;
        double edge = 140 * m.Scale;
        bool nearRight = fromRight >= -2 && fromRight <= edge, nearLeft = fromLeft >= -2 && fromLeft <= edge;
        if (!nearRight && !nearLeft) { why = $"화면 가장자리에서 떨어짐(왼쪽 {fromLeft}px·오른쪽 {fromRight}px)"; return false; }
        why = $"{(nearRight ? "오른쪽" : "왼쪽")} 가장자리({(r.CenterY < w.Top + w.Height / 2.0 ? "위" : "아래")})";
        return true;
    }
}
