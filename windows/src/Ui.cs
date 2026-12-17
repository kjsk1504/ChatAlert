// 도착 카드·버블·앱 아이콘 (맥 판 showCard·BubbleCenter 를 WPF 로 옮김)

using System;
using System.Collections.Generic;
using System.Drawing;
using System.Globalization;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using Brushes = System.Windows.Media.Brushes;
using Color = System.Windows.Media.Color;
using FontFamily = System.Windows.Media.FontFamily;
using Point = System.Windows.Point;

namespace ChatAlert;

static class AppIcons
{
    static readonly Dictionary<NoteApp, ImageSource> cache = new();

    /// 실행 중인 그 앱의 .exe 아이콘. 못 찾으면 앱 색 동그라미에 첫 글자.
    public static ImageSource Get(NoteApp app, Color color)
    {
        if (cache.TryGetValue(app, out var hit)) return hit;
        string? path = null;
        foreach (var pid in Native.Pids(app.ProcessNames()))
            if ((path = Native.ProcessPath(pid)) != null) break;
        if (path == null && app == NoteApp.Kakao)
        {
            var p = @"C:\Program Files (x86)\Kakao\KakaoTalk\KakaoTalk.exe";
            if (System.IO.File.Exists(p)) path = p;
        }
        if (path != null)
        {
            try
            {
                using var ico = Icon.ExtractAssociatedIcon(path);
                if (ico != null)
                {
                    var src = Imaging.CreateBitmapSourceFromHIcon(ico.Handle, Int32Rect.Empty, BitmapSizeOptions.FromEmptyOptions());
                    src.Freeze();
                    return cache[app] = src;
                }
            }
            catch { }
        }
        return Letter(app, color);   // 캐시하지 않는다 — 나중에 앱이 켜지면 진짜 아이콘을 쓴다
    }

    static ImageSource Letter(NoteApp app, Color color)
    {
        var g = new DrawingGroup();
        g.Children.Add(new GeometryDrawing(new SolidColorBrush(color), null, new EllipseGeometry(new Point(16, 16), 16, 16)));
        var ft = new FormattedText(app.Label()[..1], CultureInfo.CurrentCulture, FlowDirection.LeftToRight,
            new Typeface(new FontFamily("Segoe UI"), FontStyles.Normal, FontWeights.Bold, FontStretches.Normal), 17,
            new SolidColorBrush(color.ReadableText()), 1.0);
        g.Children.Add(new GeometryDrawing(new SolidColorBrush(color.ReadableText()), null,
            ft.BuildGeometry(new Point(16 - ft.Width / 2, 16 - ft.Height / 2))));
        var img = new DrawingImage(g);
        img.Freeze();
        return img;
    }
}

static class UiParts
{
    public static readonly FontFamily Font = new("Segoe UI Variable Text, Segoe UI, Malgun Gothic");
    public static readonly SolidColorBrush CardBg = Freeze(new SolidColorBrush(Color.FromArgb(247, 30, 31, 36)));
    public static readonly SolidColorBrush Secondary = Freeze(new SolidColorBrush(Color.FromRgb(0xB4, 0xB6, 0xBC)));

    static SolidColorBrush Freeze(SolidColorBrush b) { b.Freeze(); return b; }

    public static TextBlock Label(string s, double size, FontWeight weight, System.Windows.Media.Brush? color = null, int lines = 1)
    {
        var t = new TextBlock
        {
            Text = s, FontSize = size, FontWeight = weight, FontFamily = Font,
            Foreground = color ?? Brushes.White, TextTrimming = TextTrimming.CharacterEllipsis,
            TextWrapping = lines == 1 ? TextWrapping.NoWrap : TextWrapping.Wrap,
        };
        if (lines > 1) t.MaxHeight = size * 1.36 * lines;
        TextOptions.SetTextFormattingMode(t, TextFormattingMode.Display);
        return t;
    }

    /// 둥근 버튼. 노란색·흰색처럼 밝은 강조색 위에서는 흰 글자가 안 보이므로 글자색을 뒤집는다.
    public static Border Pill(string title, Color color, bool filled, double w, double h, Action onClick)
    {
        var t = Label(title, 13, FontWeights.SemiBold, new SolidColorBrush(filled ? color.ReadableText() : Colors.White));
        t.HorizontalAlignment = HorizontalAlignment.Center;
        t.VerticalAlignment = VerticalAlignment.Center;
        var b = new Border
        {
            Width = w, Height = h, CornerRadius = new CornerRadius(h / 2), Child = t, Cursor = Cursors.Hand,
            Background = new SolidColorBrush(filled ? color : Color.FromArgb(36, 255, 255, 255)),
        };
        b.MouseLeftButtonUp += (_, e) => { e.Handled = true; onClick(); };
        return b;
    }
}

/// 태그·DM 도착 카드 — 클릭할 수 있게 마우스를 받는다(포커스는 뺏지 않는다)
sealed class CardWindow : LayerWindow
{
    const double W = 480, H = 186;
    public event Action? Confirm;
    public event Action? Dismiss;
    bool closing;

    public CardWindow(NoteApp app, Kind kind, string title, string subtitle, string body, Color color)
        : base(new RECT(), clickThrough: false)
    {
        Root.Opacity = 0;
        var card = new Border
        {
            Width = W, Height = H, CornerRadius = new CornerRadius(18), Background = UiParts.CardBg,
            BorderBrush = new SolidColorBrush(color), BorderThickness = new Thickness(2),
        };
        var c = new Canvas { Width = W, Height = H, ClipToBounds = true };
        card.Child = c;
        // 모서리를 둥글게 자른다
        c.Clip = new RectangleGeometry(new Rect(0, 0, W - 4, H - 4), 16, 16);
        var stripe = new System.Windows.Shapes.Rectangle { Width = 8, Height = H, Fill = new SolidColorBrush(color) };
        c.Children.Add(stripe);
        // 어느 앱의 알림인지 아이콘으로 바로 알 수 있게 한다
        var icon = new System.Windows.Controls.Image { Width = 22, Height = 22, Source = AppIcons.Get(app, color) };
        Put(c, icon, 24, 14);
        var tag = (kind == Kind.Dm ? "✉  " + app.DmLabel() : "@  나를 태그함") + "  ·  " + app.Label();
        var head = UiParts.Label(tag, 14, FontWeights.Bold, new SolidColorBrush(color));
        head.Width = W - 44 - 30;
        Put(c, head, 24 + 22 + 8, 14);
        var who = UiParts.Label(subtitle.Length == 0 ? title : $"{title}  ·  {subtitle}", 21, FontWeights.SemiBold);
        who.Width = W - 44;
        // 본문이 없으면(내용 숨김) 제목을 머리글과 버튼 사이 가운데로 내린다
        Put(c, who, 24, body.Length == 0 ? 64 : 42);
        var msg = UiParts.Label(body, 15, FontWeights.Normal, UiParts.Secondary, lines: 2);
        msg.Width = W - 44;
        Put(c, msg, 24, 80);
        var confirm = UiParts.Pill(app.ConfirmLabel(), color, true, 170, 32, () => Confirm?.Invoke());
        Put(c, confirm, W - 18 - 170, H - 14 - 32 - 4);
        var close = UiParts.Pill("닫기", color, false, 72, 32, () => Dismiss?.Invoke());
        Put(c, close, W - 18 - 170 - 10 - 72, H - 14 - 32 - 4);
        Root.Children.Add(card);
        // 빈 곳 클릭은 무시(카드 뒤 창으로 클릭이 새지 않게만 한다)
        card.MouseLeftButtonUp += (_, e) => e.Handled = true;
    }

    static void Put(Canvas c, UIElement e, double x, double y)
    {
        Canvas.SetLeft(e, x);
        Canvas.SetTop(e, y);
        c.Children.Add(e);
    }

    /// center(픽셀)를 가운데로 하되, 앱 창이 화면 가장자리에 붙어 있으면 그 모니터 안쪽으로 당긴다
    public void ShowCentered((double x, double y) center, List<Monitor> mons)
    {
        var m = Monitor.At(mons, center.x, center.y) ?? mons.First();
        double s = m.Scale;
        int w = (int)Math.Round(W * s), h = (int)Math.Round(H * s), pad = (int)(12 * s);
        int x = (int)(center.x - w / 2.0), y = (int)(center.y - h / 2.0);
        x = Math.Min(Math.Max(x, m.Work.Left + pad), m.Work.Right - w - pad);
        y = Math.Min(Math.Max(y, m.Work.Top + pad), m.Work.Bottom - h - pad);
        Px = new RECT { Left = x, Top = y, Right = x + w, Bottom = y + h };
        ShowAt();
        double t0 = Anim.Now;
        Anim.Add(t => { if (closing) return false; Root.Opacity = Math.Min(1, (t - t0) / 0.25); return Root.Opacity < 1; });
    }

    public void FadeClose()
    {
        if (closing) return;
        closing = true;
        if (!IsVisible) { Close(); return; }
        double t0 = Anim.Now, from = Root.Opacity;
        Anim.Add(t =>
        {
            Root.Opacity = Math.Max(0, from * (1 - (t - t0) / 0.25));
            if (Root.Opacity > 0) return true;
            Close();
            return false;
        });
    }
}

/// 그 밖의 활동: 모든 모니터 오른쪽 위 버블
sealed class BubbleCenter
{
    const double W = 370, H = 86, Gap = 10, Margin = 14;

    sealed class Bubble
    {
        public List<(Monitor m, LayerWindow w)> Panels = new();
        public bool Alive = true;
    }

    readonly List<Bubble> bubbles = new();   // 0 번이 가장 최근(맨 위)
    Config lastCfg = new();

    /// 돌려주는 함수를 부르면 그 버블을 닫는다
    public Action Show(NoteApp app, string title, string subtitle, string body, Config cfg, Action onConfirm)
    {
        lastCfg = cfg;
        var b = new Bubble();
        var mons = Monitor.All().Where(m => cfg.BubbleOnMainScreen || !m.Primary).ToList();
        foreach (var m in mons)
        {
            // 버블 아무 곳이나 누르면 그 앱으로 이동하고, 모든 모니터의 같은 버블을 닫는다
            var w = MakeBubble(app, cfg.ColorFor(app), title, subtitle, body, () => { onConfirm(); Dismiss(b); });
            b.Panels.Add((m, w));
        }
        bubbles.Insert(0, b);
        while (bubbles.Count > cfg.BubbleMax) Dismiss(bubbles[^1], animated: false);
        Layout(b);
        Anim.After(cfg.BubbleSeconds, () => Dismiss(b));
        return () => Dismiss(b);
    }

    static (int x, int y) Frame(Monitor m, int index)
    {
        double s = m.Scale;
        int x = (int)(m.Work.Right - (W + Margin) * s);
        int y = (int)(m.Work.Top + (Margin + index * (H + Gap)) * s);
        return (x, y);
    }

    void Layout(Bubble? newest)
    {
        for (int i = 0; i < bubbles.Count; i++)
        {
            var b = bubbles[i];
            foreach (var (m, w) in b.Panels)
            {
                var (x, y) = Frame(m, i);
                if (b == newest)
                {
                    // 오른쪽에서 30 만큼 미끄러져 들어오며 나타난다
                    int dx = (int)(30 * m.Scale);
                    w.Px = new RECT { Left = x + dx, Top = y, Right = x + dx + (int)(W * m.Scale), Bottom = y + (int)(H * m.Scale) };
                    w.Root.Opacity = 0;
                    w.ShowAt();
                    Tween(w, x, y, 0.25, fadeIn: true);
                }
                else Tween(w, x, y, 0.2, fadeIn: false);
            }
        }
    }

    static void Tween(LayerWindow w, int x, int y, double dur, bool fadeIn)
    {
        int fx = w.Px.Left, fy = w.Px.Top;
        double t0 = Anim.Now;
        var ease = Anim.EaseOut;
        Anim.Add(t =>
        {
            if (!w.IsVisible) return false;
            double p = Math.Clamp((t - t0) / dur, 0, 1), e = ease(p);
            w.MoveTo((int)(fx + (x - fx) * e), (int)(fy + (y - fy) * e));
            if (fadeIn) w.Root.Opacity = p;
            return p < 1;
        });
    }

    void Dismiss(Bubble b, bool animated = true)
    {
        if (!b.Alive) return;
        b.Alive = false;
        bubbles.Remove(b);
        foreach (var (_, w) in b.Panels)
        {
            if (!animated || !w.IsVisible) { w.Close(); continue; }
            double t0 = Anim.Now, from = w.Root.Opacity;
            Anim.Add(t =>
            {
                w.Root.Opacity = Math.Max(0, from * (1 - (t - t0) / 0.3));
                if (w.Root.Opacity > 0) return true;
                w.Close();
                return false;
            });
        }
        Layout(null);
    }

    static LayerWindow MakeBubble(NoteApp app, Color color, string title, string subtitle, string body, Action onClick)
    {
        var w = new LayerWindow(new RECT(), clickThrough: false);
        var card = new Border
        {
            Width = W, Height = H, CornerRadius = new CornerRadius(16), Background = UiParts.CardBg,
            BorderBrush = new SolidColorBrush(color.WithAlpha(0.65)), BorderThickness = new Thickness(1.5), Cursor = Cursors.Hand,
        };
        var c = new Canvas { Width = W, Height = H };
        c.Clip = new RectangleGeometry(new Rect(0, 0, W - 3, H - 3), 14.5, 14.5);
        card.Child = c;
        // 왼쪽 세로 줄무늬로 어느 앱인지 색으로 알린다
        var stripe = new System.Windows.Shapes.Rectangle { Width = 5, Height = H, Fill = new SolidColorBrush(color) };
        c.Children.Add(stripe);
        var icon = new System.Windows.Controls.Image { Width = 38, Height = 38, Source = AppIcons.Get(app, color) };
        Canvas.SetLeft(icon, 14); Canvas.SetTop(icon, (H - 38) / 2 - 1.5);
        c.Children.Add(icon);
        const double x = 64, btnW = 52;
        double tw = W - x - 14 - btnW - 8;
        var t = UiParts.Label(subtitle.Length == 0 ? title : $"{title}  ·  {subtitle}", 13, FontWeights.SemiBold);
        t.Width = tw;
        // 본문이 없으면(내용 숨김) 제목을 세로 가운데에 둔다
        Canvas.SetLeft(t, x); Canvas.SetTop(t, body.Length == 0 ? (H - 18) / 2 - 2 : 13);
        c.Children.Add(t);
        var m = UiParts.Label(body, 12, FontWeights.Normal, UiParts.Secondary, lines: 2);
        m.Width = tw;
        Canvas.SetLeft(m, x); Canvas.SetTop(m, 34);
        c.Children.Add(m);
        var ok = UiParts.Pill("확인", color, true, btnW, 28, onClick);
        Canvas.SetLeft(ok, W - 14 - btnW); Canvas.SetTop(ok, (H - 28) / 2 - 1.5);
        c.Children.Add(ok);
        card.MouseLeftButtonUp += (_, e) => { e.Handled = true; onClick(); };
        w.Root.Children.Add(card);
        return w;
    }
}
