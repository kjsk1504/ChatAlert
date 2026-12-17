// 앱: 작업 표시줄 알림 영역(트레이) 아이콘, 감시 주기, 알림 처리

using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Text;
using System.Linq;
using System.Runtime.InteropServices;
using System.Windows.Forms;
using System.Windows.Threading;
using Microsoft.Win32;

namespace ChatAlert;

/// 로그인 시 자동 실행 — HKCU\…\Run 의 ChatAlert 값
static class LoginItem
{
    const string Key = @"Software\Microsoft\Windows\CurrentVersion\Run";
    static string Command => $"\"{Environment.ProcessPath}\"";

    public static bool Enabled
    {
        get
        {
            using var k = Registry.CurrentUser.OpenSubKey(Key);
            return (k?.GetValue("ChatAlert") as string) is { Length: > 0 };
        }
    }

    public static void Set(bool on)
    {
        using var k = Registry.CurrentUser.CreateSubKey(Key);
        if (on) k.SetValue("ChatAlert", Command); else k.DeleteValue("ChatAlert", false);
        Log.Write($"로그인 시 자동 실행 {(on ? "켬" : "끔")}");
    }
}

sealed class Controller
{
    readonly ToastWatcher watcher = new();
    readonly KakaoPopupWatcher kakao = new();
    readonly Sweep sweep = new();
    readonly BubbleCenter bubbles = new();
    Config cfg = Config.Load();
    DateTime? cfgStamp;
    DispatcherTimer? timer;
    bool paused;
    string? lastLoggedError;
    readonly Dictionary<string, double> recent = new();   // 중복 거르기: 알림 열쇠 → 띄운 시각
    readonly bool firstRun;

    NotifyIcon? tray;
    ToolStripMenuItem? stateItem, pauseItem, loginItem;
    Icon? iconOn, iconPaused, iconWarn;

    public Controller(bool firstRun) { this.firstRun = firstRun; }

    static string WatchedLabel => string.Join("·", NoteAppInfo.All.Select(a => a.Label()));

    public void Start()
    {
        SetupTray();
        cfgStamp = Config.Stamp();
        var mons = Monitor.All();
        Log.Write($"시작 {Paths.Version} — 지켜보는 앱: {WatchedLabel}, 내 이름: [{string.Join(", ", cfg.MyNames)}], 모니터 {mons.Count}개: {string.Join(" | ", mons)}");
        LogSources();
        timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(cfg.PollInterval) };
        timer.Tick += (_, _) => Tick();
        timer.Start();
        Tick();
        if (firstRun)
            tray?.ShowBalloonTip(8000, "ChatAlert 를 처음 실행했습니다",
                "작업 표시줄 오른쪽 아래 종 아이콘이 ChatAlert 입니다. 메뉴의 '설정 파일 편집'에서 내 이름·Slack 사용자 ID 를 넣으세요.",
                ToolTipIcon.Info);
    }

    /// 알림 기록에 등록된 앱 중 지켜보는 앱으로 잡히는 것을 로그에 남긴다(무엇을 보고 있는지 확인용)
    void LogSources()
    {
        foreach (var (aumid, app, cond) in Diagnostics.Handlers(cfg).Where(h => h.app != null))
            Log.Write($"  알림 발신자 {aumid} → {app!.Value.Label()} {cond}");
        Log.Write($"  카카오톡 PC 알림 창 감시: {(cfg.KakaoPopupWatch ? "켬" : "끔")}");
    }

    void Tick()
    {
        var stamp = Config.Stamp();
        if (stamp != cfgStamp)
        {
            cfgStamp = stamp;
            cfg = Config.Load();
            Log.Write($"설정 다시 읽음 — 내 이름: [{string.Join(", ", cfg.MyNames)}]");
            if (timer != null) timer.Interval = TimeSpan.FromSeconds(cfg.PollInterval);
        }
        var notes = watcher.Poll(cfg);
        if (watcher.LastError is { } e)
        {
            if (e != lastLoggedError) { Log.Write("오류: " + e); lastLoggedError = e; }
            SetState("⚠ 알림 기록을 못 읽음 — 로그를 보세요", iconWarn);
        }
        else
        {
            lastLoggedError = null;
            SetState(paused ? "일시정지 중" : "감시 중 — " + WatchedLabel, paused ? iconPaused : iconOn);
        }
        if (cfg.KakaoPopupWatch) notes.AddRange(kakao.Poll(Monitor.All()));
        foreach (var n in notes) Handle(n);
    }

    void Handle(AlertNote n)
    {
        var (kind, why) = Classifier.Classify(n, cfg);
        var bodyLog = cfg.LogBodyChars > 0 ? (n.Body.Length > cfg.LogBodyChars ? n.Body[..cfg.LogBodyChars] : n.Body).Replace("\n", "⏎") : "(생략)";
        // 원본 필드를 그대로 남긴다 — 분류 규칙을 나중에 실제 알림으로 맞추기 위해
        var extra = string.Join(" ", n.Extra.OrderBy(k => k.Key).Select(k => $"{k.Key}={k.Value}"));
        Log.Write($"[{n.App.Label()}/{kind.KindLabel()}] {why} | 제목={n.Title} | 부제={n.Subtitle} | 본문={bodyLog} | {extra}");
        if (paused) return;
        if (cfg.QuietWhenAppFrontmost && Opener.IsFrontmost(n.App))
        {
            Log.Write($"  → {n.App.Label()} 을(를) 보고 있어 띄우지 않음");
            return;
        }
        // 같은 알림이 PC 앱과 휴대폰 연결로 두 번 들어오는 경우(카카오톡 PC 알림 창 + 휴대폰 카카오톡 알림 등)
        var hide = cfg.HideContentApps.Contains(n.App);
        var key = n.App.Key() + "|" + (hide ? "" : (n.Title + "|" + n.Body).Trim().ToLowerInvariant());
        var now = Anim.Now;
        foreach (var k in recent.Where(r => now - r.Value > 120).Select(r => r.Key).ToList()) recent.Remove(k);
        if (recent.TryGetValue(key, out var at) && now - at < cfg.DuplicateWindowSeconds)
        {
            Log.Write($"  → 같은 알림이 {now - at:0.0}초 전에 떠서 넘어감");
            return;
        }
        recent[key] = now;
        Present(kind, n, demo: false);
    }

    void Present(Kind kind, AlertNote n, bool demo)
    {
        Action go = () =>
        {
            if (demo)
            {
                Log.Write($"시험 [확인] — {n.App.Label()} 을(를) 앞으로 가져옴");
                if (n.App == NoteApp.Mail) Opener.Open(n, cfg); else Opener.BringForward(n.App);
            }
            else Opener.Open(n, cfg);
        };
        // 내용을 숨기는 앱은 알림이 왔다는 것만 보인다(어느 앱인지는 아이콘·색·머리글로 안다)
        var hide = cfg.HideContentApps.Contains(n.App) || n.Source == "kakao-popup";
        var title = hide ? "새 메시지가 왔습니다" : n.Title;
        var subtitle = hide ? "" : n.Subtitle;
        var body = hide ? "" : n.Body;
        if (kind == Kind.Activity) bubbles.Show(n.App, title, subtitle, body, cfg, go);
        else sweep.Run(n.App, kind, title, subtitle, body, cfg, go);
    }

    /// 시험: "mention"·"dm"·"activity" 앞에 앱 이름을 붙일 수 있다 (예: "kakao-dm", "mail-activity")
    public void RunDemo(string what)
    {
        var app = NoteApp.Slack;
        foreach (var a in NoteAppInfo.All)
            if (what.StartsWith(a.Key() + "-")) { app = a; what = what[(a.Key().Length + 1)..]; }
        AlertNote N(string t, string s, string b) => new() { App = app, Title = t, Subtitle = s, Body = b };
        var me = cfg.MyNames.FirstOrDefault() ?? "나";
        switch (what, app)
        {
            case ("activity", NoteApp.Mail):
                Present(Kind.Activity, N("쿠팡", "", "[광고] 이번 주 특가 안내\n지금 바로 확인해 보세요."), true); break;
            case (_, NoteApp.Mail):
                Present(Kind.Dm, N("홍길동", "", "회의 자료 검토 부탁드립니다\n안녕하세요, 내일 회의 전에 첨부한 자료를 한 번 봐 주실 수 있을까요?"), true); break;
            case ("dm", NoteApp.Discord):
                Present(Kind.Dm, N("gildong", "", "서버 들어와 있어? 같이 볼 게 있는데"), true); break;
            case ("dm", NoteApp.ChatPlus):
                Present(Kind.Dm, N("홍길동", "", "오늘 저녁 7시에 정문에서 봬요."), true); break;
            case ("dm", _):
                Present(Kind.Dm, N("홍길동", "", "잠깐 시간 되세요? 오늘 회의 자료 관련해서 여쭤볼 게 있어요."), true); break;
            case ("activity", NoteApp.Kakao):
                Present(Kind.Activity, N("연구실 단톡방", "", "새 메시지 2개"), true); break;
            case ("activity", NoteApp.ChatPlus):
                Present(Kind.Activity, N("1588-0000", "", "(광고) 이번 달 요금제 혜택 안내"), true); break;
            case ("activity", NoteApp.Discord):
                Present(Kind.Activity, N("chulsoo (#공지, 연구 서버)", "", "다음 주 점검 일정 올렸습니다."), true); break;
            case ("activity", _):
                Present(Kind.Activity, N("#general", "스레드 답글", "김철수: 내일 배포 일정은 오전 10시로 확정했습니다."), true);
                Anim.After(0.8, () => Present(Kind.Activity, N("홍길동, 김철수", "", "단체 DM 시험 메시지입니다."), true));
                break;
            case (_, NoteApp.Kakao):
                Present(Kind.Mention, N("연구실 단톡방 (7)", "", $"김철수 : {me} 님 이 결과 한 번 봐 주실 수 있을까요?"), true); break;
            case (_, NoteApp.ChatPlus):
                Present(Kind.Mention, N("김철수", "", $"{me} 님, 내일 발표 자료 확인 부탁드려요."), true); break;
            case (_, NoteApp.Discord):
                Present(Kind.Mention, N("chulsoo (#연구-공유, 연구 서버)", "", $"@{me} 이 실험 결과 한 번 봐 주세요"), true); break;
            default:
                Present(Kind.Mention, N("#연구-공유", "", $"김철수: @{me} 이 실험 결과 한 번 봐 주실 수 있을까요?"), true); break;
        }
    }

    public double DemoSeconds => Math.Max(cfg.SweepSeconds + cfg.CardSeconds, cfg.BubbleSeconds) + 1.5;

    // MARK: 트레이

    void SetupTray()
    {
        iconOn = TrayIcons.Make('\uEA8F', null);
        iconPaused = TrayIcons.Make('\uE7ED', null);
        iconWarn = TrayIcons.Make('\uE7BA', null);
        var menu = new ContextMenuStrip { ShowImageMargin = false, ShowCheckMargin = true };
        var name = new ToolStripMenuItem("ChatAlert — 메신저·메일 알림") { Enabled = false, ToolTipText = "버전 " + Paths.Version };
        name.Font = new Font(name.Font, FontStyle.Bold);
        menu.Items.Add(name);
        stateItem = new ToolStripMenuItem("감시 중 — " + WatchedLabel) { Enabled = false };
        menu.Items.Add(stateItem);
        menu.Items.Add(new ToolStripSeparator());
        // 앱마다 시험 항목을 하위 메뉴로 둔다 (색·분류가 앱별로 다르므로)
        foreach (var a in NoteAppInfo.All)
        {
            var parent = new ToolStripMenuItem("시험: " + a.Label());
            if (a == NoteApp.Mail)
            {
                parent.DropDownItems.Add(DemoItem("새 메일 효과 (양쪽 빛줄기)", a, "dm"));
                parent.DropDownItems.Add(DemoItem("메일 버블", a, "activity"));
            }
            else
            {
                parent.DropDownItems.Add(DemoItem("태그 효과", a, "mention"));
                parent.DropDownItems.Add(DemoItem(a == NoteApp.Slack ? "DM 효과" : a.DmLabel() + " 효과", a, "dm"));
                parent.DropDownItems.Add(DemoItem(a == NoteApp.ChatPlus ? "광고 문자 버블" : "활동 버블", a, "activity"));
            }
            menu.Items.Add(parent);
        }
        menu.Items.Add(ColorMenu());
        menu.Items.Add(new ToolStripSeparator());
        pauseItem = new ToolStripMenuItem("일시정지", null, (_, _) => TogglePause());
        menu.Items.Add(pauseItem);
        menu.Items.Add(new ToolStripMenuItem("설정 파일 편집", null, (_, _) => Opener.Shell2("notepad.exe", $"\"{Paths.Config}\"")));
        menu.Items.Add(new ToolStripMenuItem("로그 열기", null, (_, _) => Opener.Shell2("notepad.exe", $"\"{Paths.Log}\"")));
        menu.Items.Add(new ToolStripMenuItem("Windows 알림 설정 열기", null, (_, _) => Opener.Shell("ms-settings:notifications")));
        menu.Items.Add(new ToolStripSeparator());
        loginItem = new ToolStripMenuItem("로그인 시 자동 실행", null, (_, _) => { LoginItem.Set(!LoginItem.Enabled); RefreshLogin(); });
        menu.Items.Add(loginItem);
        RefreshLogin();
        menu.Items.Add(new ToolStripMenuItem("버전 " + Paths.Version) { Enabled = false });
        menu.Items.Add(new ToolStripMenuItem("종료", null, (_, _) => Quit()));
        tray = new NotifyIcon { Icon = iconOn, Text = "ChatAlert", ContextMenuStrip = menu, Visible = true };
    }

    /// 색 바꾸기: 앱마다 지금 색 견본을 보여 주고, 누르면 색 고르기 창을 띄워 설정 파일(appColors)에 저장한다.
    /// 고르면 그 앱의 효과를 한 번 띄워 새 색을 바로 보여 준다.
    ToolStripMenuItem ColorMenu()
    {
        var parent = new ToolStripMenuItem("색 바꾸기");
        var items = new Dictionary<NoteApp, ToolStripMenuItem>();
        foreach (var a in NoteAppInfo.All)
        {
            var item = new ToolStripMenuItem(a.Label(), null, (_, _) => PickColor(a));
            items[a] = item;
            parent.DropDownItems.Add(item);
        }
        parent.DropDownItems.Add(new ToolStripSeparator());
        var reset = new ToolStripMenuItem("모두 기본 색으로", null, (_, _) =>
        {
            foreach (var a in NoteAppInfo.All) Config.SetValue("appColors", a.Key(), a.DefaultColor());
            ReloadConfig();
        });
        parent.DropDownItems.Add(reset);
        // 메뉴를 열 때마다 견본을 지금 설정에 맞춘다(설정 파일을 직접 고친 경우도)
        parent.DropDownOpening += (_, _) =>
        {
            foreach (var (a, item) in items)
            {
                var c = cfg.ColorFor(a);
                item.Image?.Dispose();
                item.Image = Swatch(System.Drawing.Color.FromArgb(c.R, c.G, c.B));
                item.Text = $"{a.Label()}    #{c.R:X2}{c.G:X2}{c.B:X2}";
            }
        };
        return parent;
    }

    static Bitmap Swatch(System.Drawing.Color c)
    {
        var bmp = new Bitmap(16, 16);
        using var g = Graphics.FromImage(bmp);
        g.SmoothingMode = SmoothingMode.AntiAlias;
        using var b = new SolidBrush(c);
        using var p = new Pen(System.Drawing.Color.FromArgb(120, 0, 0, 0));
        g.FillEllipse(b, 1, 1, 13, 13);
        g.DrawEllipse(p, 1, 1, 13, 13);
        return bmp;
    }

    void PickColor(NoteApp a)
    {
        var cur = cfg.ColorFor(a);
        // 트레이에는 부모 창이 없어 색 창이 다른 창 뒤에 숨을 수 있으므로, 보이지 않는 맨 위 창을 주인으로 쓴다
        using var owner = new Form
        {
            ShowInTaskbar = false, TopMost = true, FormBorderStyle = FormBorderStyle.None,
            StartPosition = FormStartPosition.Manual, Location = Cursor.Position, Size = new System.Drawing.Size(1, 1), Opacity = 0,
        };
        owner.Show();
        owner.Activate();
        using var dlg = new ColorDialog
        {
            FullOpen = true, AnyColor = true,
            Color = System.Drawing.Color.FromArgb(cur.R, cur.G, cur.B),
            // 사용자 지정 색 칸에 앱들의 기본 색을 넣어 둔다(되돌리기 쉽게). 값은 0x00BBGGRR.
            CustomColors = NoteAppInfo.All.Select(x => ColorUtil.Parse(x.DefaultColor())!.Value)
                .Select(c => c.R | (c.G << 8) | (c.B << 16)).ToArray(),
        };
        var ok = dlg.ShowDialog(owner) == DialogResult.OK;
        owner.Close();
        if (!ok) return;
        var hex = $"#{dlg.Color.R:X2}{dlg.Color.G:X2}{dlg.Color.B:X2}";
        if (!Config.SetValue("appColors", a.Key(), hex))
        {
            tray?.ShowBalloonTip(5000, "색을 저장하지 못했습니다", "로그를 보세요.", ToolTipIcon.Warning);
            return;
        }
        ReloadConfig();
        RunDemo(a == NoteApp.Mail ? "mail-dm" : $"{a.Key()}-mention");
    }

    /// 설정 파일을 바로 다시 읽는다(다음 주기를 기다리지 않게)
    void ReloadConfig()
    {
        cfgStamp = Config.Stamp();
        cfg = Config.Load();
    }

    ToolStripMenuItem DemoItem(string title, NoteApp a, string what) =>
        new(title, null, (_, _) => RunDemo($"{a.Key()}-{what}"));

    void RefreshLogin() { if (loginItem != null) loginItem.Checked = LoginItem.Enabled; }

    void TogglePause()
    {
        paused = !paused;
        if (pauseItem != null) pauseItem.Checked = paused;
        Log.Write(paused ? "일시정지" : "다시 시작");
        Tick();
    }

    string lastState = "";
    void SetState(string text, Icon? icon)
    {
        if (text == lastState || tray == null) return;
        lastState = text;
        if (stateItem != null) stateItem.Text = text;
        if (icon != null) tray.Icon = icon;
        var tip = "ChatAlert — " + text;
        tray.Text = tip.Length > 63 ? tip[..63] : tip;
    }

    public void Quit()
    {
        Log.Write("종료");
        if (tray != null) { tray.Visible = false; tray.Dispose(); }
        System.Windows.Application.Current.Shutdown();
    }
}

/// 트레이 아이콘: Windows 기호 글꼴(Segoe Fluent Icons / MDL2 Assets)의 종 모양을 그린다
static class TrayIcons
{
    [DllImport("user32.dll")] static extern bool DestroyIcon(IntPtr h);

    /// 작업 표시줄이 밝은 테마면 종을 검게 그린다(흰 종은 안 보인다)
    static bool LightTaskbar()
    {
        using var k = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize");
        return k?.GetValue("SystemUsesLightTheme") is int v && v == 1;
    }

    public static Icon Make(char glyph, Color? badge)
    {
        int size = 32;
        using var bmp = new Bitmap(size, size);
        using (var g = Graphics.FromImage(bmp))
        {
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.TextRenderingHint = TextRenderingHint.AntiAliasGridFit;
            g.Clear(Color.Transparent);
            var family = new[] { "Segoe Fluent Icons", "Segoe MDL2 Assets" }
                .FirstOrDefault(f => FontFamily.Families.Any(x => x.Name == f)) ?? "Segoe UI Symbol";
            // 작업 표시줄은 16px 로 줄여 보여 주므로 가는 선이 흐려진다 — 글자를 윤곽선으로 바꿔 크게 채우고 테두리로 굵힌다
            using var path = new GraphicsPath();
            using var ff = new FontFamily(family);
            var fmt = new StringFormat { Alignment = StringAlignment.Center, LineAlignment = StringAlignment.Center };
            path.AddString(glyph.ToString(), ff, 0, 28, new RectangleF(0, 1, size, size), fmt);
            var fg = LightTaskbar() ? Color.Black : Color.White;
            using var brush = new SolidBrush(fg);
            using var pen = new Pen(fg, 2.2f) { LineJoin = LineJoin.Round };
            g.FillPath(brush, path);
            g.DrawPath(pen, path);
            if (badge is { } c)
            {
                using var b = new SolidBrush(c);
                g.FillEllipse(b, size - 13, 1, 12, 12);
            }
        }
        var h = bmp.GetHicon();
        var icon = (Icon)Icon.FromHandle(h).Clone();
        DestroyIcon(h);
        return icon;
    }
}
