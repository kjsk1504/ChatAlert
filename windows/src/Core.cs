// ChatAlert Windows 판 — 기본 자료형·설정·로그
//
// 맥 판(ChatAlert.swift)과 같은 설정 파일(~/.config/chat-alert/config.json)을 읽는다.
// Windows 에만 있는 키는 windowsSources·kakaoPopupWatch·kakaoPopupWaitSeconds 이다.

using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Windows.Media;

namespace ChatAlert;

static class Paths
{
    public static readonly string Home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
    // CHATALERT_CONFIG 로 다른 설정 파일을 줄 수 있다(시험용)
    public static readonly string Config = Environment.GetEnvironmentVariable("CHATALERT_CONFIG") is { Length: > 0 } c
        ? c : Path.Combine(Home, ".config", "chat-alert", "config.json");
    public static readonly string LogDir = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "ChatAlert");
    public static readonly string Log = Path.Combine(LogDir, "ChatAlert.log");
    /// Windows 알림 기록(알림 센터) — 앱마다 받은 토스트 알림의 XML 이 들어 있다
    public static readonly string NotifDB = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "Microsoft", "Windows", "Notifications", "wpndatabase.db");
    public static string ExeDir => AppContext.BaseDirectory;

    public static string Version
    {
        get
        {
            var v = typeof(Paths).Assembly.GetName().Version;
            return v == null ? "개발판" : $"{v.Major}.{v.Minor}.{v.Build}";
        }
    }

    /// 설정 파일이 없으면 실행 파일 옆 config.example.json 으로 만든다. 새로 만들었으면 true.
    public static bool EnsureConfig()
    {
        if (File.Exists(Config)) return false;
        Directory.CreateDirectory(Path.GetDirectoryName(Config)!);
        var src = Path.Combine(ExeDir, "config.example.json");
        try
        {
            if (File.Exists(src)) { File.Copy(src, Config); return true; }
        }
        catch { }
        File.WriteAllText(Config, "{\n  \"myNames\": [],\n  \"myUserIDs\": []\n}\n", new UTF8Encoding(false));
        return true;
    }
}

static class Log
{
    static readonly object gate = new();

    public static void Write(string msg)
    {
        var line = $"[{DateTime.Now:yyyy-MM-dd HH:mm:ss}] {msg}\n";
        lock (gate)
        {
            try
            {
                Directory.CreateDirectory(Paths.LogDir);
                // 2MB 를 넘으면 .old 로 돌린다
                var fi = new FileInfo(Paths.Log);
                if (fi.Exists && fi.Length > 2_000_000)
                {
                    File.Delete(Paths.Log + ".old");
                    File.Move(Paths.Log, Paths.Log + ".old");
                }
                File.AppendAllText(Paths.Log, line, new UTF8Encoding(false));
            }
            catch { }
        }
        if (Program.Console) System.Console.Write(line);
    }
}

// MARK: - 지켜보는 앱

/// 알림을 다시 보여 줄 앱. 설정 키(slack·kakao·discord·chatplus·mail)는 맥 판과 같다.
/// Windows 에는 채팅+ PC 앱이 없어 chatplus 는 '휴대폰 연결(Phone Link)'로 들어오는 문자를 가리킨다.
enum NoteApp { Slack, Kakao, Discord, ChatPlus, Mail }

/// 빛줄기 방향. Auto 는 앱 창이 있는 자리의 반대편 끝 모니터에서 출발한다(창이 왼쪽에 있으면 오른쪽 끝에서).
/// 모니터가 위아래로 쌓여 있으면 Auto 는 세로로 간다. Both 는 양옆에서, BothV 는 위아래에서 가운데로 모인다.
/// Corners 는 고른 모니터 한 대의 네 꼭짓점에서 빛이 나와 한 점(앱 창 가운데, 없으면 화면 가운데)으로 모인다.
enum SweepDir { Left, Right, Both, Auto, Up, Down, BothV, Corners }

enum Kind { Mention, Dm, Activity }

static class NoteAppInfo
{
    public static readonly NoteApp[] All = { NoteApp.Slack, NoteApp.Kakao, NoteApp.Discord, NoteApp.ChatPlus, NoteApp.Mail };

    public static string Key(this NoteApp a) => a switch
    {
        NoteApp.Slack => "slack",
        NoteApp.Kakao => "kakao",
        NoteApp.Discord => "discord",
        NoteApp.ChatPlus => "chatplus",
        _ => "mail",
    };

    public static NoteApp? FromKey(string k) => All.Cast<NoteApp?>().FirstOrDefault(a => a!.Value.Key() == k.ToLowerInvariant());

    public static string Label(this NoteApp a) => a switch
    {
        NoteApp.Slack => "Slack",
        NoteApp.Kakao => "카카오톡",
        NoteApp.Discord => "Discord",
        NoteApp.ChatPlus => "문자",
        _ => "Mail",
    };

    public static string DefaultColor(this NoteApp a) => a switch
    {
        NoteApp.Slack => "#FFFFFF",
        NoteApp.Kakao => "#FEE500",
        NoteApp.Discord => "#9B6BFF",
        NoteApp.ChatPlus => "#3B7CF3",
        _ => "#FF7A45",
    };

    /// 빛줄기 방향 기본값 — Slack·문자는 왼쪽으로, 카카오톡·Discord 는 오른쪽으로, 메일은 양쪽에서 가운데로(맥 판과 같음)
    public static SweepDir DefaultSweep(this NoteApp a) => a switch
    {
        NoteApp.Slack or NoteApp.ChatPlus or NoteApp.Kakao or NoteApp.Discord => SweepDir.Auto,
        _ => SweepDir.Both,
    };

    public static string DmLabel(this NoteApp a) => a switch
    {
        NoteApp.Slack => "개인 메시지 (DM)",
        NoteApp.Kakao => "카카오톡 메시지",
        NoteApp.Discord => "다이렉트 메시지 (DM)",
        NoteApp.ChatPlus => "문자 메시지",
        _ => "새 메일",
    };

    public static string ConfirmLabel(this NoteApp a) => a switch
    {
        NoteApp.Slack => "확인 — Slack 열기",
        NoteApp.Kakao => "확인 — 카카오톡 열기",
        NoteApp.Discord => "확인 — Discord 열기",
        NoteApp.ChatPlus => "확인 — 휴대폰 연결 열기",
        _ => "확인 — 메일 열기",
    };

    /// 그 앱의 PC 프로그램 프로세스 이름(.exe 뺀 것). 창 위치를 찾고 앞으로 가져올 때 쓴다.
    public static string[] ProcessNames(this NoteApp a) => a switch
    {
        NoteApp.Slack => new[] { "slack" },
        NoteApp.Kakao => new[] { "KakaoTalk" },
        NoteApp.Discord => new[] { "Discord", "DiscordPTB", "DiscordCanary" },
        NoteApp.ChatPlus => new[] { "PhoneExperienceHost" },        // 휴대폰 연결(Phone Link)
        _ => new[] { "olk", "OUTLOOK", "HxOutlook" },               // 새 Outlook · 클래식 Outlook · Windows 메일
    };

    /// Windows 알림 기록에서 그 앱으로 칠 알림 발신자(AUMID) 규칙의 기본값.
    /// 소문자로 바꾼 AUMID 에 이 글자가 들어 있으면 그 앱이다. "aumid조각|내용조각" 꼴이면 알림 XML 에 뒤 조각도 있어야 한다
    /// (Chrome 이 보내는 Gmail 웹 알림처럼 한 발신자가 여러 사이트 알림을 보내는 경우).
    /// 휴대폰 연결(Phone Link)이 휴대폰 알림을 PC 로 옮겨 오는 것(YourPhoneNotifications_…)도 같이 잡는다.
    public static string[] DefaultSources(this NoteApp a) => a switch
    {
        NoteApp.Slack => new[] { "com.squirrel.slack.slack", ".slack_", "yourphonenotifications_com.slack" },
        NoteApp.Kakao => new[] { "kakaotalk", "yourphonenotifications_com.kakao.talk" },
        NoteApp.Discord => new[] { "com.squirrel.discord", "discord.discord", "yourphonenotifications_com.discord" },
        NoteApp.ChatPlus => new[] { "!yourphonemessages_" },
        _ => new[] { "microsoft.outlookforwindows", "microsoft.office.outlook", "microsoft.windowslive.mail",
                     "chrome|mail.google.com" },
    };
}

// MARK: - 설정

sealed class Config
{
    public List<string> MyNames = new();
    public List<string> MyUserIDs = new();
    public double PollInterval = 0.7;
    public double SweepSeconds = 1.3;
    public double HoldSeconds = 2.8;
    public Dictionary<NoteApp, string> AppColors = NoteAppInfo.All.ToDictionary(a => a, a => a.DefaultColor());
    public Dictionary<NoteApp, SweepDir> SweepDirs = NoteAppInfo.All.ToDictionary(a => a, a => a.DefaultSweep());
    // 네 꼭짓점 방식에서 쓸 모니터: "auto"(앱 창이 있는 모니터, 없으면 주 모니터)·"primary"·모니터 장치 이름(\\.\DISPLAY2 등)
    public Dictionary<NoteApp, string> CornerScreens = NoteAppInfo.All.ToDictionary(a => a, a => "auto");
    public Dictionary<NoteApp, string[]> Sources = NoteAppInfo.All.ToDictionary(a => a, a => a.DefaultSources());
    public bool MailEnabled = true;
    public List<string> MyEmails = new();
    public string MailOpenWith = "mail";       // "mail"(Outlook 등 메일 앱) 또는 "gmail"(기본 브라우저의 Gmail)
    public double BubbleSeconds = 7;
    public int BubbleMax = 4;
    public bool BubbleOnMainScreen = true;
    // 맥은 주 모니터 오른쪽 위에 macOS 배너가 떠서 버블을 내렸지만 Windows 알림은 오른쪽 아래에 뜨므로 쓰지 않는다
    public bool DmTitleHeuristic = true;
    public bool DiscordChannelHeuristic = true;
    public HashSet<NoteApp> HideContentApps = new() { NoteApp.Kakao, NoteApp.Discord, NoteApp.ChatPlus };
    public bool QuietWhenAppFrontmost = false;
    public int LogBodyChars = 60;
    public double CardSeconds = 15;
    // 카카오톡 PC 는 Windows 알림 대신 자체 알림 창을 띄운다 — 그 창이 뜨는 것을 보고 잡는다
    public bool KakaoPopupWatch = true;
    // 같은 알림이 PC 앱과 휴대폰 연결로 두 번 들어오면(같은 앱·같은 내용) 이 시간 안의 두 번째는 띄우지 않는다
    public double DuplicateWindowSeconds = 8;

    public Color ColorFor(NoteApp a) =>
        ColorUtil.Parse(AppColors.GetValueOrDefault(a) ?? a.DefaultColor()) ?? ColorUtil.Parse(a.DefaultColor())!.Value;

    public static Config Load()
    {
        var c = new Config();
        string text;
        try { text = File.ReadAllText(Paths.Config, Encoding.UTF8); } catch { return c; }
        JsonElement j;
        try
        {
            using var doc = JsonDocument.Parse(text, new JsonDocumentOptions { AllowTrailingCommas = true, CommentHandling = JsonCommentHandling.Skip });
            j = doc.RootElement.Clone();
        }
        catch (Exception e)
        {
            Log.Write($"설정 파일을 읽지 못함(기본값 사용): {e.Message}");
            return c;
        }
        if (j.ValueKind != JsonValueKind.Object) return c;

        double? Num(string k) => j.TryGetProperty(k, out var v) && v.ValueKind == JsonValueKind.Number ? v.GetDouble() : null;
        bool? Bool(string k) => j.TryGetProperty(k, out var v) && (v.ValueKind == JsonValueKind.True || v.ValueKind == JsonValueKind.False) ? v.GetBoolean() : null;
        string? Str(string k) => j.TryGetProperty(k, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null;
        List<string>? Strs(string k) => j.TryGetProperty(k, out var v) && v.ValueKind == JsonValueKind.Array
            ? v.EnumerateArray().Where(x => x.ValueKind == JsonValueKind.String).Select(x => x.GetString()!).ToList() : null;

        if (Strs("myNames") is { } names) c.MyNames = names;
        if (Strs("myUserIDs") is { } ids) c.MyUserIDs = ids;
        if (Num("pollInterval") is { } pi) c.PollInterval = Math.Max(0.3, pi);
        if (Num("sweepSeconds") is { } ss) c.SweepSeconds = Math.Max(0.3, ss);
        if (Num("holdSeconds") is { } hs) c.HoldSeconds = Math.Max(0.5, hs);
        if (j.TryGetProperty("appColors", out var colors) && colors.ValueKind == JsonValueKind.Object)
            foreach (var p in colors.EnumerateObject())
                if (NoteAppInfo.FromKey(p.Name) is { } a && p.Value.ValueKind == JsonValueKind.String) c.AppColors[a] = p.Value.GetString()!;
        if (j.TryGetProperty("sweepDirections", out var dirs) && dirs.ValueKind == JsonValueKind.Object)
            foreach (var p in dirs.EnumerateObject())
            {
                if (NoteAppInfo.FromKey(p.Name) is not { } a || p.Value.ValueKind != JsonValueKind.String) continue;
                switch (p.Value.GetString()!.ToLowerInvariant())
                {
                    case "left": c.SweepDirs[a] = SweepDir.Left; break;
                    case "right": c.SweepDirs[a] = SweepDir.Right; break;
                    case "both": c.SweepDirs[a] = SweepDir.Both; break;
                    case "auto": c.SweepDirs[a] = SweepDir.Auto; break;
                    case "up": c.SweepDirs[a] = SweepDir.Up; break;
                    case "down": c.SweepDirs[a] = SweepDir.Down; break;
                    case "updown": c.SweepDirs[a] = SweepDir.BothV; break;
                    case "corners": c.SweepDirs[a] = SweepDir.Corners; break;
                }
            }
        // "cornerScreens": {"slack": "auto" | "primary" | "\\.\DISPLAY2"} — 네 꼭짓점 방식의 모니터
        if (j.TryGetProperty("cornerScreens", out var cs0) && cs0.ValueKind == JsonValueKind.Object)
            foreach (var p in cs0.EnumerateObject())
                if (NoteAppInfo.FromKey(p.Name) is { } a && p.Value.ValueKind == JsonValueKind.String && p.Value.GetString()!.Length > 0)
                    c.CornerScreens[a] = p.Value.GetString()!;
        // "windowsSources": {"slack": ["com.squirrel.slack.slack", ...]} — 앱별 알림 발신자 규칙을 통째로 바꾼다
        if (j.TryGetProperty("windowsSources", out var src) && src.ValueKind == JsonValueKind.Object)
            foreach (var p in src.EnumerateObject())
                if (NoteAppInfo.FromKey(p.Name) is { } a && p.Value.ValueKind == JsonValueKind.Array)
                    c.Sources[a] = p.Value.EnumerateArray().Where(x => x.ValueKind == JsonValueKind.String)
                        .Select(x => x.GetString()!.ToLowerInvariant()).Where(s => s.Length > 0).ToArray();
        if (Bool("mailEnabled") is { } me) c.MailEnabled = me;
        if (Strs("myEmails") is { } em) c.MyEmails = em;
        if (Str("mailOpenWith")?.ToLowerInvariant() is "gmail" or "mail") c.MailOpenWith = Str("mailOpenWith")!.ToLowerInvariant();
        if (Num("bubbleSeconds") is { } bs) c.BubbleSeconds = Math.Max(1, bs);
        if (Num("bubbleMax") is { } bm) c.BubbleMax = Math.Max(1, (int)bm);
        if (Bool("bubbleOnMainScreen") is { } bo) c.BubbleOnMainScreen = bo;
        if (Bool("dmTitleHeuristic") is { } dh) c.DmTitleHeuristic = dh;
        if (Bool("discordChannelHeuristic") is { } dc) c.DiscordChannelHeuristic = dc;
        if (Strs("hideContent") is { } hide)
            c.HideContentApps = hide.Select(NoteAppInfo.FromKey).Where(a => a != null).Select(a => a!.Value).ToHashSet();
        if (Bool("quietWhenSlackFrontmost") is { } qs) c.QuietWhenAppFrontmost = qs;
        if (Bool("quietWhenAppFrontmost") is { } qa) c.QuietWhenAppFrontmost = qa;
        if (Num("logBodyChars") is { } lb) c.LogBodyChars = Math.Max(0, (int)lb);
        if (Num("cardSeconds") is { } cs) c.CardSeconds = Math.Max(3, cs);
        if (Bool("kakaoPopupWatch") is { } kp) c.KakaoPopupWatch = kp;
        if (Num("duplicateWindowSeconds") is { } dw) c.DuplicateWindowSeconds = Math.Max(0, dw);
        return c;
    }

    /// 설정 파일을 JSON 객체로 읽어 change 로 고친 뒤 다시 쓴다. 고치지 않은 키(맥 판 전용 키·손으로 넣은 키)는 그대로 남는다.
    /// 주석은 남지 않는다. 실패하면 오류 문구, 성공하면 null.
    public static string? Update(Action<JsonObject> change, string what)
    {
        try
        {
            Paths.EnsureConfig();
            var opts = new JsonDocumentOptions { AllowTrailingCommas = true, CommentHandling = JsonCommentHandling.Skip };
            JsonObject root;
            try { root = JsonNode.Parse(File.ReadAllText(Paths.Config, Encoding.UTF8), documentOptions: opts) as JsonObject ?? new JsonObject(); }
            catch (JsonException) { root = new JsonObject(); }   // 깨진 파일은 창의 값으로 새로 쓴다
            change(root);
            var write = new JsonSerializerOptions
            {
                WriteIndented = true, IndentSize = 2,
                Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping,   // 한글을 \uXXXX 로 바꾸지 않는다
            };
            // 쓰다 끊겨도 설정이 깨지지 않게 임시 파일에 쓴 뒤 바꿔 끼운다
            var tmp = Paths.Config + ".tmp";
            File.WriteAllText(tmp, root.ToJsonString(write) + "\n", new UTF8Encoding(false));
            File.Move(tmp, Paths.Config, overwrite: true);
            Log.Write($"설정 저장: {what}");
            return null;
        }
        catch (Exception e)
        {
            Log.Write($"설정 저장 실패({what}): {e.Message}");
            return e.Message;
        }
    }

    /// 설정 파일의 한 객체 안 값 하나를 바꿔 저장한다(예: appColors.kakao). value 가 null 이면 그 값을 지운다.
    public static bool SetValue(string section, string key, string? value) => Update(root =>
    {
        if (root[section] is not JsonObject obj) { obj = new JsonObject(); root[section] = obj; }
        if (value == null) obj.Remove(key); else obj[key] = value;
    }, $"{section}.{key} = {value ?? "(기본값)"}") == null;

    public static DateTime? Stamp()
    {
        try { return File.Exists(Paths.Config) ? File.GetLastWriteTimeUtc(Paths.Config) : null; } catch { return null; }
    }
}

static class ColorUtil
{
    public static Color? Parse(string hex)
    {
        var s = hex.Trim();
        if (s.StartsWith('#')) s = s[1..];
        if (s.Length != 6 || !uint.TryParse(s, System.Globalization.NumberStyles.HexNumber, null, out var v)) return null;
        return Color.FromRgb((byte)(v >> 16), (byte)(v >> 8), (byte)v);
    }

    /// 밝은 색인지 (상대 휘도 기준). 흰색 강조색은 밝은 배경에서 묻힌다.
    public static bool IsLight(this Color c) => 0.2126 * c.R / 255 + 0.7152 * c.G / 255 + 0.0722 * c.B / 255 > 0.62;

    /// 밝은 강조색일 때 형태가 묻히지 않게 둘러 줄 어두운 테두리색. 어두운 색이면 필요 없다(null).
    public static Color? Outline(this Color c) => c.IsLight() ? Color.FromArgb(140, 0, 0, 0) : null;

    /// 이 색을 배경으로 깔았을 때 읽히는 글자색
    public static Color ReadableText(this Color c) => c.IsLight() ? Colors.Black : Colors.White;

    public static Color WithAlpha(this Color c, double a) => Color.FromArgb((byte)Math.Round(Math.Clamp(a, 0, 1) * 255), c.R, c.G, c.B);
}

// MARK: - 알림

sealed class AlertNote
{
    public string Uuid = Guid.NewGuid().ToString();
    public NoteApp App = NoteApp.Slack;
    public string Title = "";
    public string Subtitle = "";
    public string Body = "";
    public string Source = "";              // 보낸 쪽: Windows 알림이면 AUMID, 카카오톡 알림 창이면 "kakao-popup"
    public Dictionary<string, string> Extra = new();
}
