// 분류(맥 판 classify… 를 그대로 옮김)와 [확인]을 눌렀을 때 갈 곳

using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Linq;
using System.Text.RegularExpressions;

namespace ChatAlert;

static class Classifier
{
    public static string KindLabel(this Kind k) => k switch { Kind.Mention => "태그", Kind.Dm => "DM", _ => "활동" };

    /// 식별자 문자열에서 Slack 채널 ID(C…/D…/G…)를 찾는다. D 로 시작하면 1:1 DM.
    public static string? SlackChannelID(string s)
    {
        // UUID 조각이 채널 ID 처럼 보이지 않게 먼저 지운다
        var cleaned = Regex.Replace(s, "[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}", " ");
        var m = Regex.Match(cleaned, "(?<![A-Za-z0-9])[CDG][A-Z0-9]{8,11}(?![A-Za-z0-9])");
        return m.Success ? m.Value : null;
    }

    public static (Kind, string) Classify(AlertNote n, Config cfg)
    {
        // 메일은 본문에 내 이름이 흔히 들어 있어('홍길동 님께') 이름 감지를 건너뛴다
        if (n.App == NoteApp.Mail) return ClassifyMail(n, cfg);
        // 카카오톡 PC 알림 창은 내용을 못 읽는다 — 알림이 떴다는 것 자체가 '알림 허용 채팅방'이다
        if (n.Source == "kakao-popup") return (Kind.Dm, "카카오톡 PC 알림 창");
        var text = string.Join("\n", n.Title, n.Subtitle, n.Body).ToLowerInvariant();
        foreach (var id in cfg.MyUserIDs.Where(s => s.Length > 0))
            if (text.Contains(id.ToLowerInvariant())) return (Kind.Mention, $"본문에 {id}");
        foreach (var name in cfg.MyNames.Where(s => s.Length > 0))
        {
            var low = name.ToLowerInvariant();
            if (text.Contains("@" + low)) return (Kind.Mention, $"본문에 @{name}");
            // Discord·카카오톡·문자는 멘션을 꼭 @ 로 적지 않으므로 이름만 있어도 태그로 본다
            if (n.App != NoteApp.Slack && text.Contains(low)) return (Kind.Mention, $"본문에 내 이름 '{name}'");
        }
        return n.App switch
        {
            NoteApp.Slack => ClassifySlack(n, cfg),
            NoteApp.Discord => ClassifyDiscord(n, cfg),
            NoteApp.Kakao => (Kind.Dm, "알림 허용 채팅방"),
            NoteApp.ChatPlus => ClassifyChatPlus(n),
            _ => ClassifyMail(n, cfg),
        };
    }

    /// 메일: Windows 메일 알림에는 Apple Mail 같은 분류(주요·프로모션…)가 없어 모두 새 메일(양쪽 빛줄기)로 본다.
    /// 내 주소에서 온 메일(myEmails)은 버블로 낮춘다.
    static (Kind, string) ClassifyMail(AlertNote n, Config cfg)
    {
        if (n.Extra.TryGetValue("category", out var c))
            return c == "0" ? (Kind.Dm, "분류 '주요'") : (Kind.Activity, $"분류 {c}");
        var head = (n.Title + " " + n.Body).ToLowerInvariant();
        if (cfg.MyEmails.Any(e => e.Length > 0 && head.Contains(e.ToLowerInvariant()))) return (Kind.Activity, "내 주소");
        return (Kind.Dm, "새 메일");
    }

    static (Kind, string) ClassifySlack(AlertNote n, Config cfg)
    {
        var ids = string.Join(" ", n.Extra.Values);
        if (SlackChannelID(ids) is { } ch)
            return ch.StartsWith('D') ? (Kind.Dm, $"채널 ID {ch}") : (Kind.Activity, $"채널 ID {ch}");
        if (cfg.DmTitleHeuristic)
        {
            var head = n.Title + " " + n.Subtitle;
            bool isChannel = head.Contains('#') || head.Contains("🔒");
            bool isGroup = n.Title.Contains(',') || n.Title.Contains('、');
            bool isThread = head.ToLowerInvariant().Contains("thread") || head.Contains("스레드");
            if (n.Title.Length > 0 && !isChannel && !isGroup && !isThread)
                return (Kind.Dm, "제목 추정(채널·여러 명·스레드 표시 없음)");
        }
        return (Kind.Activity, "기본");
    }

    /// Discord: 서버 채널 메시지는 버블, DM·그룹 DM 은 빛줄기 (제목의 채널 표시 # 로 가른다)
    static (Kind, string) ClassifyDiscord(AlertNote n, Config cfg)
    {
        if (!cfg.DiscordChannelHeuristic) return (Kind.Dm, "Discord 추정 끔 → 모두 DM 취급");
        var head = n.Title + " " + n.Subtitle;
        if (head.Contains("(#")) return (Kind.Activity, "제목에 서버 채널 표시 '(#'");
        if (n.Title.StartsWith('#')) return (Kind.Activity, "제목이 '#' 로 시작(채널)");
        var low = n.Body.ToLowerInvariant();
        if (low.Contains("@everyone") || low.Contains("@here")) return (Kind.Activity, "본문에 @everyone/@here");
        return (Kind.Dm, "제목에 채널 표시 없음 → DM 추정");
    }

    /// 문자: 나에게 온 문자라 기본은 빛줄기. 광고 문자(본문이 "(광고)" 로 시작 — 정보통신망법 제50조)만 버블.
    static (Kind, string) ClassifyChatPlus(AlertNote n)
    {
        var body = n.Body.Trim();
        var head = body.Length > 15 ? body[..15] : body;
        if (head.Contains("(광고)") || head.Contains("[광고]")) return (Kind.Activity, "광고 문자(본문이 '(광고)'로 시작)");
        return (Kind.Dm, "문자 메시지");
    }
}

/// [확인]을 누르면 그 앱을 앞으로 가져온다(맥 판과 같이 대화를 찾아가지 않고 앱 창에 포커스만 준다).
static class Opener
{
    /// 그 앱의 창 중 화면에 보이는 가장 큰 것(빛줄기 도착점). 최소화·숨김 창은 뺀다.
    public static IntPtr MainWindow(NoteApp app, bool includeMinimized = false)
    {
        var pids = Native.Pids(app.ProcessNames());
        if (pids.Count == 0) return IntPtr.Zero;
        IntPtr best = IntPtr.Zero;
        long bestArea = 0;
        foreach (var h in Native.TopWindows(h => pids.Contains(Native.Pid(h))))
        {
            if (!Native.IsWindowVisible(h) || Native.IsCloaked(h)) continue;
            if (!includeMinimized && Native.IsIconic(h)) continue;
            if (Native.Owner(h) != IntPtr.Zero) continue;
            var r = Native.Bounds(h);
            if (!Native.IsIconic(h) && (r.Width < 300 || r.Height < 200)) continue;
            if (Native.Text(h).Length == 0) continue;     // 제목 없는 창은 알림·도구 창
            long area = Native.IsIconic(h) ? 1 : (long)r.Width * r.Height;
            if (area > bestArea) { best = h; bestArea = area; }
        }
        return best;
    }

    public static RECT? AppWindowRect(NoteApp app)
    {
        var h = MainWindow(app);
        return h == IntPtr.Zero ? null : Native.Bounds(h);
    }

    /// '친구들 3명' → '친구들', '연구실 (7)' → '연구실'
    static string Bare(string s) => Regex.Replace(s, @"\s*(\d+명|\(\d+\))$", "").Trim();

    public static void Open(AlertNote n, Config cfg)
    {
        if (n.App == NoteApp.Mail && cfg.MailOpenWith == "gmail")
        {
            Log.Write("이동: Gmail 을 기본 브라우저로 엶");
            Shell("https://mail.google.com/");
            return;
        }
        // 카카오톡: 알림 온 채팅방 창이 열려 있으면 그 창을, 없으면 목록 창을 올린다
        if (n.App == NoteApp.Kakao)
        {
            var names = new[] { n.Title, n.Subtitle }.Select(Bare).Where(s => s.Length > 0).ToList();
            var pids = Native.Pids(NoteApp.Kakao.ProcessNames());
            if (pids.Count > 0 && names.Count > 0)
            {
                var room = Native.TopWindows(h => pids.Contains(Native.Pid(h)) && Native.IsWindowVisible(h))
                    .FirstOrDefault(h => names.Contains(Bare(Native.Text(h))));
                if (room != IntPtr.Zero)
                {
                    Log.Write($"이동: 카카오톡 채팅방 '{Native.Text(room)}' 창을 앞으로");
                    Native.ForceForeground(room);
                    return;
                }
            }
        }
        BringForward(n.App, n.Source);
    }

    /// 앱 창을 맨 앞으로. PC 앱이 없으면(휴대폰 연결로만 들어온 알림) 알림을 보낸 앱을 AUMID 로 띄운다.
    public static void BringForward(NoteApp app, string source = "")
    {
        var h = MainWindow(app, includeMinimized: true);
        if (h != IntPtr.Zero)
        {
            Log.Write($"이동: {app.Label()} 창 '{Native.Text(h)}' 을(를) 앞으로");
            Native.ForceForeground(h);
            return;
        }
        // 실행 중이지 않거나 트레이로 숨은 앱: 다시 실행하면 대부분 기존 창을 되살린다
        var aumid = source.Contains('!') || source.Contains('.') ? source : "";
        if (aumid.Length > 0 && source != "kakao-popup")
        {
            Log.Write($"이동: {app.Label()} 창이 없어 알림 보낸 앱({aumid})을 실행");
            Shell("shell:AppsFolder\\" + aumid);
            return;
        }
        var exe = app switch
        {
            NoteApp.Kakao => @"C:\Program Files (x86)\Kakao\KakaoTalk\KakaoTalk.exe",
            NoteApp.Slack => Environment.ExpandEnvironmentVariables(@"%LOCALAPPDATA%\slack\slack.exe"),
            NoteApp.Discord => Environment.ExpandEnvironmentVariables(@"%LOCALAPPDATA%\Discord\Update.exe"),
            _ => "",
        };
        if (exe.Length > 0 && System.IO.File.Exists(exe))
        {
            Log.Write($"이동: {app.Label()} 실행 ({exe})");
            if (app == NoteApp.Discord) Process.Start(new ProcessStartInfo(exe, "--processStart Discord.exe") { UseShellExecute = true });
            else Shell(exe);
            return;
        }
        if (app == NoteApp.ChatPlus) { Shell("ms-phone:"); return; }
        Log.Write($"이동 실패: {app.Label()} 창을 찾지 못함");
    }

    public static void Shell(string target)
    {
        try { Process.Start(new ProcessStartInfo(target) { UseShellExecute = true }); }
        catch (Exception e) { Log.Write($"열기 실패 {target}: {e.Message}"); }
    }

    public static void Shell2(string exe, string args)
    {
        try { Process.Start(new ProcessStartInfo(exe, args) { UseShellExecute = true }); }
        catch (Exception e) { Log.Write($"실행 실패 {exe}: {e.Message}"); }
    }

    public static bool IsFrontmost(NoteApp app)
    {
        var fg = Native.GetForegroundWindow();
        if (fg == IntPtr.Zero) return false;
        return Native.Pids(app.ProcessNames()).Contains(Native.Pid(fg));
    }
}
