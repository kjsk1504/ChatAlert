// ChatAlert Windows 판 — 시작점
//
// 실행 방법:
//   ChatAlert.exe                       트레이 앱으로 감시 (한 번에 하나만 뜬다)
//   ChatAlert.exe --demo kakao-dm       효과만 한 번 보여 주고 끝냄  ([slack|kakao|discord|chatplus|mail-]mention|dm|activity)
//   ChatAlert.exe --classify slack "제목" "부제" "본문"    분류 규칙 점검
//   ChatAlert.exe --sources             알림 기록에 등록된 발신자(AUMID)와 지켜보는 앱 대응
//   ChatAlert.exe --recent 20           알림 기록의 최근 토스트 N 개를 읽어 분류해 보임(띄우지 않음)
//   ChatAlert.exe --kakao-windows       지금 보이는 카카오톡 창과 알림 창 판정

using System;
using System.Collections.Generic;
using System.Linq;
using System.Text;
using System.Threading;
using System.Windows;

namespace ChatAlert;

static class Program
{
    /// 명령줄 점검 모드면 로그를 표준 출력에도 쓴다
    public static bool Console;

    [STAThread]
    static int Main(string[] args)
    {
        System.Console.OutputEncoding = new UTF8Encoding(false);
        var cmd = args.Length > 0 ? args[0] : "";
        switch (cmd)
        {
            case "--classify" when args.Length >= 3:
            {
                Console = true;
                var app = NoteAppInfo.FromKey(args[1]) ?? NoteApp.Slack;
                var n = new AlertNote { App = app, Title = args[2], Subtitle = args.ElementAtOrDefault(3) ?? "", Body = args.ElementAtOrDefault(4) ?? "" };
                var (kind, why) = Classifier.Classify(n, Config.Load());
                System.Console.WriteLine($"{app.Label()} → {kind.KindLabel()} ({why})");
                return 0;
            }
            case "--sources":
                foreach (var (aumid, app, cond) in Diagnostics.Handlers(Config.Load()))
                    System.Console.WriteLine($"{(app?.Label() ?? "-"),-8} {aumid} {cond}");
                return 0;
            case "--recent":
                Diagnostics.Recent(int.TryParse(args.ElementAtOrDefault(1), out var k) ? k : 20);
                return 0;
            case "--kakao-windows":
                Diagnostics.KakaoWindows();
                return 0;
            case "--settings-shot" when args.Length >= 2:
            {
                var wpfShot = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
                SettingsWindow.Snapshot(args[1], double.TryParse(args.ElementAtOrDefault(2), out var y) ? y : 0, args.ElementAtOrDefault(3) == "save");
                return 0;
            }
            case "--settings":
            {
                // 설정 창만 띄운다(트레이 앱 없이)
                var wpfSettings = new Application { ShutdownMode = ShutdownMode.OnLastWindowClose };
                SettingsWindow.Show(() => { });
                wpfSettings.Run();
                return 0;
            }
            case "--set-color" when args.Length >= 3:
            {
                // 앱 색을 설정 파일에 저장한다(설정 창에서 색을 고르는 것과 같다). 예: --set-color kakao #FEE500 · 기본 색으로: --set-color kakao default
                Console = true;
                if (NoteAppInfo.FromKey(args[1]) is not { } app) { System.Console.WriteLine($"모르는 앱: {args[1]}"); return 2; }
                var hex = args[2].Equals("default", StringComparison.OrdinalIgnoreCase) ? app.DefaultColor() : args[2];
                if (ColorUtil.Parse(hex) is not { } c) { System.Console.WriteLine($"#RRGGBB 꼴이 아님: {hex}"); return 2; }
                return Config.SetValue("appColors", app.Key(), $"#{c.R:X2}{c.G:X2}{c.B:X2}") ? 0 : 1;
            }
        }

        var demo = cmd == "--demo" ? (args.ElementAtOrDefault(1) ?? "mention") : null;
        Mutex? single = null;
        if (demo == null)
        {
            single = new Mutex(true, @"Local\ChatAlert.Windows", out var mine);
            if (!mine) return 0;   // 이미 떠 있다
        }
        bool firstRun = demo == null && Paths.EnsureConfig();

        Native.DisablePowerThrottling();
        var wpf = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
        wpf.DispatcherUnhandledException += (_, e) =>
        {
            Log.Write("처리하지 못한 오류: " + e.Exception);
            e.Handled = true;
        };
        var ctl = new Controller(firstRun);
        wpf.Startup += (_, _) =>
        {
            if (demo != null)
            {
                // 시험 모드: 감시하지 않고 효과만 한 번 보여 주고 끝낸다
                Anim.After(0.3, () => ctl.RunDemo(demo));
                Anim.After(0.3 + ctl.DemoSeconds, () =>
                {
                    Log.Write($"시험 {demo} 끝 — 그린 프레임 {Anim.Frames}개, 가장 긴 프레임 간격 {Anim.LongestGap * 1000:0}ms");
                    wpf.Shutdown();
                });
                return;
            }
            ctl.Start();
        };
        wpf.Run();
        GC.KeepAlive(single);
        return 0;
    }
}

static class Diagnostics
{
    /// 알림 기록에 등록된 모든 발신자와, 그중 지켜보는 앱으로 잡히는 것
    public static List<(string aumid, NoteApp? app, string cond)> Handlers(Config cfg)
    {
        var list = new List<(string, NoteApp?, string)>();
        if (Sqlite.Open(Paths.NotifDB, out var db) != Sqlite.OK) return list;
        try
        {
            if (Sqlite.Prepare(db, "SELECT PrimaryId FROM NotificationHandler ORDER BY PrimaryId", out var st) != Sqlite.OK) return list;
            while (Sqlite.Step(st) == Sqlite.ROW)
            {
                var id = Sqlite.Text(st, 0);
                // 내용 조건이 붙은 규칙(chrome|mail.google.com)은 발신자만으로 정해지지 않으므로 앞 조각만 본다
                NoteApp? app = null;
                string cond = "";
                foreach (var a in NoteAppInfo.All)
                {
                    var rule = cfg.Sources[a].FirstOrDefault(r => r.Split('|')[0] is { Length: > 0 } p && id.ToLowerInvariant().Contains(p));
                    if (rule == null) continue;
                    app = a;
                    if (rule.Split('|') is { Length: 2 } parts) cond = $"(알림 내용에 '{parts[1]}' 이 있을 때만)";
                    break;
                }
                list.Add((id, app, cond));
            }
            Sqlite.Finalize(st);
        }
        finally { Sqlite.Close(db); }
        return list;
    }

    public static void Recent(int count)
    {
        var cfg = Config.Load();
        if (Sqlite.Open(Paths.NotifDB, out var db) != Sqlite.OK) { System.Console.WriteLine("알림 기록을 열지 못함"); return; }
        try
        {
            const string sql = @"SELECT n.ArrivalTime, h.PrimaryId, n.Payload FROM Notification n
                JOIN NotificationHandler h ON h.RecordId = n.HandlerId WHERE n.Type = 'toast' ORDER BY n.ArrivalTime DESC LIMIT ?1";
            if (Sqlite.Prepare(db, sql, out var st) != Sqlite.OK) { System.Console.WriteLine(Sqlite.Error(db)); return; }
            Sqlite.BindInt64(st, 1, count);
            while (Sqlite.Step(st) == Sqlite.ROW)
            {
                var at = DateTime.FromFileTimeUtc(Sqlite.ColumnInt64(st, 0)).ToLocalTime();
                var aumid = Sqlite.Text(st, 1);
                var payload = Encoding.UTF8.GetString(Sqlite.Blob(st, 2));
                var app = ToastWatcher.Match(cfg, aumid, payload);
                var n = ToastWatcher.Parse(app ?? NoteApp.Slack, aumid, payload);
                if (n == null) { System.Console.WriteLine($"{at:MM-dd HH:mm:ss} {aumid} (XML 아님)"); continue; }
                var verdict = "지켜보지 않음";
                if (app != null)
                {
                    var (k, why) = Classifier.Classify(n, cfg);
                    verdict = $"{app.Value.Label()}/{k.KindLabel()} ({why})";
                }
                System.Console.WriteLine($"{at:MM-dd HH:mm:ss} {aumid}\n    → {verdict} | 제목={n.Title} | 본문={Trim(n.Body)}");
            }
            Sqlite.Finalize(st);
        }
        finally { Sqlite.Close(db); }
    }

    static string Trim(string s) => (s.Length > 60 ? s[..60] + "…" : s).Replace("\n", "⏎");

    public static void KakaoWindows()
    {
        var mons = Monitor.All();
        System.Console.WriteLine("모니터: " + string.Join(" | ", mons));
        var pids = Native.Pids(NoteApp.Kakao.ProcessNames());
        if (pids.Count == 0) { System.Console.WriteLine("카카오톡이 실행 중이 아님"); return; }
        foreach (var h in Native.TopWindows(h => pids.Contains(Native.Pid(h)) && Native.IsWindowVisible(h)))
        {
            var cls = Native.Class(h);
            var title = Native.Text(h);
            var r = Native.Bounds(h);
            var popup = KakaoPopupWatcher.LooksLikePopup(cls, title, r, mons, out var why);
            System.Console.WriteLine($"{h} cls={cls} 제목=[{title}] {r} 최소화={Native.IsIconic(h)} → {(popup ? "알림 창" : "아님")} ({why})");
        }
        var main = Opener.MainWindow(NoteApp.Kakao);
        System.Console.WriteLine($"빛줄기 도착 창: {(main == IntPtr.Zero ? "없음" : $"{Native.Text(main)} {Native.Bounds(main)}")}");
    }
}
