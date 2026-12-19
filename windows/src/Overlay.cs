// 태그·DM: 모니터를 가로지르는 빛줄기 (맥 판 Sweep 을 WPF 로 옮김)
//
// 맥은 모니터마다 화면 전체를 덮는 투명 창을 띄웠다. Windows 의 투명(레이어드) 창은 화면 전체 크기면
// 그릴 때마다 큰 비트맵을 복사해 무거우므로, 빛줄기가 지나가는 높이의 띠 모양 창만 띄운다.
// 좌표는 모두 물리 픽셀(가상 데스크톱 기준)로 계산하고, 창 안에서 그릴 때 그 모니터 배율로 나눠 WPF 단위로 바꾼다.
// 애니메이션은 하나의 시계(Anim.Now)로 모든 창을 같은 시각에 그려 모니터 사이에서 빛이 이어져 보이게 한다.

using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Effects;
using System.Windows.Shapes;
using System.Windows.Threading;

namespace ChatAlert;

/// 프레임마다 도는 애니메이션 모음. 함수가 false 를 돌려주면 빠진다.
static class Anim
{
    static readonly Stopwatch clock = Stopwatch.StartNew();
    public static double Now => clock.Elapsed.TotalSeconds;
    static readonly List<Func<double, bool>> actors = new();
    static bool hooked;

    public static void Add(Func<double, bool> f)
    {
        actors.Add(f);
        if (!hooked) { CompositionTarget.Rendering += Tick; hooked = true; }
    }

    /// 그린 프레임 수와 프레임 사이 가장 긴 간격(초) — 시험 모드 끝에 로그로 남겨 끊김을 확인한다
    public static int Frames;
    public static double LongestGap;
    static double lastFrame;

    static void Tick(object? s, EventArgs e)
    {
        var t = Now;
        if (lastFrame > 0 && t - lastFrame < 1) LongestGap = Math.Max(LongestGap, t - lastFrame);
        lastFrame = t;
        Frames++;
        foreach (var a in actors.ToArray())
        {
            bool keep;
            try { keep = a(t); } catch (Exception ex) { Log.Write("애니메이션 오류: " + ex.Message); keep = false; }
            if (!keep) actors.Remove(a);
        }
        if (actors.Count == 0) { CompositionTarget.Rendering -= Tick; hooked = false; lastFrame = 0; }
    }

    public static void After(double seconds, Action a)
    {
        var t = new DispatcherTimer { Interval = TimeSpan.FromSeconds(Math.Max(0, seconds)) };
        t.Tick += (_, _) => { t.Stop(); a(); };
        t.Start();
    }

    /// 꺾은선 보간: values[i] 가 times[i](0~1) 시점의 값
    public static double Keyframes(double[] values, double[] times, double p)
    {
        if (p <= times[0]) return values[0];
        for (int i = 1; i < times.Length; i++)
            if (p <= times[i]) return values[i - 1] + (values[i] - values[i - 1]) * (p - times[i - 1]) / (times[i] - times[i - 1]);
        return values[^1];
    }

    /// CSS·CoreAnimation 과 같은 3차 베지어 시간 함수
    public static Func<double, double> Bezier(double x1, double y1, double x2, double y2) => t =>
    {
        if (t <= 0) return 0;
        if (t >= 1) return 1;
        double lo = 0, hi = 1, u = t;
        for (int i = 0; i < 40; i++)
        {
            u = (lo + hi) / 2;
            double x = 3 * (1 - u) * (1 - u) * u * x1 + 3 * (1 - u) * u * u * x2 + u * u * u;
            if (x < t) lo = u; else hi = u;
        }
        return 3 * (1 - u) * (1 - u) * u * y1 + 3 * (1 - u) * u * u * y2 + u * u * u;
    };

    public static readonly Func<double, double> EaseOut = Bezier(0, 0, 0.58, 1);
}

/// 테두리 없는 투명 창. Px 는 물리 픽셀 위치. clickThrough 면 마우스가 뒤로 통과한다.
class LayerWindow : Window
{
    public RECT Px;
    public double S = 1;                 // 이 창의 배율 (WPF 단위 → 픽셀)
    public readonly Canvas Root = new();
    readonly bool clickThrough;
    public IntPtr Handle { get; private set; }

    public LayerWindow(RECT px, bool clickThrough)
    {
        Px = px;
        this.clickThrough = clickThrough;
        WindowStyle = WindowStyle.None;
        AllowsTransparency = true;
        Background = Brushes.Transparent;
        ShowInTaskbar = false;
        Topmost = true;
        ShowActivated = false;
        ResizeMode = ResizeMode.NoResize;
        Focusable = false;
        Content = Root;
        // 처음엔 화면 밖에 만들고, 보인 뒤 SetWindowPos 로 정확한 픽셀 위치에 놓는다
        Left = -32000; Top = -32000; Width = 16; Height = 16;
        SourceInitialized += (_, _) =>
        {
            Handle = new WindowInteropHelper(this).Handle;
            HwndSource.FromHwnd(Handle)?.AddHook(Hook);
            // 작업 표시줄·Alt+Tab 에 안 나오고, 눌러도 포커스를 가져가지 않는다. 효과 창은 마우스가 뒤로 통과한다
            int ex = Native.GetWindowLong(Handle, Native.GWL_EXSTYLE) | Native.WS_EX_TOOLWINDOW | Native.WS_EX_NOACTIVATE;
            if (clickThrough) ex |= Native.WS_EX_TRANSPARENT;
            Native.SetWindowLong(Handle, Native.GWL_EXSTYLE, ex);
        };
    }

    public void ShowAt()
    {
        Show();
        Place();
    }

    public void Place()
    {
        if (Handle == IntPtr.Zero) return;
        Native.SetWindowPos(Handle, Native.HWND_TOPMOST, Px.Left, Px.Top, Px.Width, Px.Height, Native.SWP_NOACTIVATE | Native.SWP_SHOWWINDOW);
        S = PresentationSource.FromVisual(this)?.CompositionTarget?.TransformToDevice.M11 ?? 1;
        Root.Width = Px.Width / S;
        Root.Height = Px.Height / S;
    }

    public void MoveTo(int x, int y)
    {
        Px = new RECT { Left = x, Top = y, Right = x + Px.Width, Bottom = y + Px.Height };
        if (Handle != IntPtr.Zero)
            Native.SetWindowPos(Handle, Native.HWND_TOPMOST, x, y, 0, 0, Native.SWP_NOACTIVATE | Native.SWP_NOSIZE);
    }

    IntPtr Hook(IntPtr hwnd, int msg, IntPtr wParam, IntPtr lParam, ref bool handled)
    {
        // 배율이 다른 모니터로 옮기면 WPF 가 창 크기를 배율에 맞춰 바꾸므로 픽셀 위치·크기를 다시 맞춘다
        if (msg == 0x02E0 /* WM_DPICHANGED */) Dispatcher.BeginInvoke(Place, DispatcherPriority.Send);
        return IntPtr.Zero;
    }

    /// 전역 픽셀 좌표 → 이 창 안의 WPF 좌표
    public double X(double gx) => (gx - Px.Left) / S;
    public double Y(double gy) => (gy - Px.Top) / S;
}

static class Glow
{
    public static DropShadowEffect Of(Color c, double radius) =>
        new() { Color = c, BlurRadius = radius * 1.6, ShadowDepth = 0, Opacity = 1, RenderingBias = RenderingBias.Performance };

    public static SolidColorBrush Brush(Color c) { var b = new SolidColorBrush(c); b.Freeze(); return b; }
}

sealed class Sweep
{
    readonly List<LayerWindow> windows = new();
    int generation;
    CardWindow? card;
    static readonly Func<double, double> timing = Anim.Bezier(0.35, 0.0, 0.15, 1.0);   // 처음엔 빠르게, 도착하며 감속

    public void Run(NoteApp app, Kind kind, string title, string subtitle, string body, Config cfg, Action onConfirm)
    {
        TearDown();
        CloseCard();
        int gen = ++generation;
        var mons = Monitor.All();
        if (mons.Count == 0) return;
        var dir = cfg.SweepDirs.GetValueOrDefault(app, app.DefaultSweep());
        if (dir == SweepDir.Both) { RunConverge(app, kind, title, subtitle, body, cfg, gen, onConfirm, mons); return; }

        // 도착점: 보이는 그 앱의 창. 없으면 주 모니터 가운데.
        var appWin = Opener.AppWindowRect(app);
        var target = (appWin is { } aw ? Monitor.At(mons, aw.CenterX, aw.CenterY) : null)
                     ?? mons.FirstOrDefault(m => m.Primary) ?? mons[0];
        int ti = mons.IndexOf(target);
        double endX = appWin?.CenterX ?? target.Bounds.CenterX;
        // 왼쪽으로 가면 오른쪽 끝 모니터에서, 오른쪽으로 가면 왼쪽 끝 모니터에서 출발해 앱 창까지 온다.
        // 자동이면 도착점이 전체 화면 가운데보다 왼쪽일 때 오른쪽 끝에서 와서, 빛줄기가 늘 반대편 모니터를 가로질러 온다.
        bool movingLeft = dir == SweepDir.Auto ? endX < (mons[0].Bounds.Left + mons[^1].Bounds.Right) / 2.0
                                               : dir == SweepDir.Left;
        var path = movingLeft ? mons.Skip(ti).ToList() : mons.Take(ti + 1).ToList();
        double startX = movingLeft ? path.Max(m => m.Bounds.Right) : path.Min(m => m.Bounds.Left);
        var color = cfg.ColorFor(app);
        double dur = cfg.SweepSeconds, hold = cfg.HoldSeconds;
        Log.Write($"  빛줄기: {(movingLeft ? "오른쪽 끝 → 왼쪽" : "왼쪽 끝 → 오른쪽")}으로 {target.Name} 까지"
                  + (dir == SweepDir.Auto ? " (자동)" : ""));

        // 1) 빈 투명 창을 먼저 띄운다(창을 만드는 시간 때문에 애니메이션 시작이 밀리지 않게)
        var strips = new List<(Monitor m, LayerWindow w, double y)>();
        foreach (var m in path)
        {
            // 앱 창이 있으면 모든 모니터에서 그 창과 같은 높이 비율로 그려 빛줄기가 경계에서 어긋나지 않고 한 줄로 이어진다
            double y = appWin is { } aw2 ? m.Bounds.Top + (aw2.CenterY - target.Bounds.Top) * m.Bounds.Height / (double)target.Bounds.Height
                                         : m.Bounds.CenterY;
            var w = new LayerWindow(Band(m, y, 260), clickThrough: true);
            w.ShowAt();
            windows.Add(w);
            strips.Add((m, w, y));
        }
        LayerWindow? ringWin = null;
        RECT ringRect = default;
        if (appWin is { } a)
        {
            // 창이 화면을 꽉 채우면 테두리가 화면 밖으로 나가므로 화면 안쪽으로 맞춘다
            var box = Inset(target.Bounds, (int)(8 * target.Scale));
            ringRect = Intersect(Inset(a, -(int)(5 * target.Scale)), box);
            if (ringRect.Width > 0 && ringRect.Height > 0)
            {
                ringWin = new LayerWindow(Intersect(Inset(ringRect, -(int)(40 * target.Scale)), target.Bounds), clickThrough: true);
                ringWin.ShowAt();
                windows.Add(ringWin);
            }
        }

        var c = PrepareCard(app, kind, title, subtitle, body, color, onConfirm);

        // 2) 창이 올라온 뒤 시작 시각을 잡고 그린다
        Anim.After(0.12, () =>
        {
            if (generation != gen) return;
            double t0 = Anim.Now + 0.05;
            foreach (var (m, w, y) in strips)
            {
                AddTrail(w, w.Y(y), w.X(startX), w.X(endX), movingLeft, color, t0, dur, hold);
                AddComet(w, w.Y(y), w.X(startX), w.X(endX), movingLeft, color, t0, dur);
            }
            if (ringWin != null) AddRing(ringWin, ringRect, color, t0 + dur - 0.1, hold);
            var center = appWin is { } r ? (r.CenterX, r.CenterY) : (target.Bounds.CenterX, target.Bounds.CenterY);
            ShowCard(c, center, mons, 0.05 + dur - 0.15, cfg.CardSeconds);
            Anim.After(0.05 + dur + hold + 0.9, () => { if (generation == gen) TearDown(); });
        });
    }

    /// 가운데 모니터: 모니터가 홀수 개면 한가운데, 짝수 개면 주 모니터
    static Monitor CenterMonitor(List<Monitor> sorted) =>
        sorted.Count % 2 == 1 ? sorted[sorted.Count / 2] : sorted.FirstOrDefault(m => m.Primary) ?? sorted[0];

    /// 양쪽 빛줄기(메일): 왼쪽 끝과 오른쪽 끝 모니터에서 동시에 빛이 출발해 가운데 모니터 한가운데서 만나고,
    /// 만난 자리에서 빛이 퍼지며 카드가 뜬다.
    void RunConverge(NoteApp app, Kind kind, string title, string subtitle, string body, Config cfg, int gen,
                     Action onConfirm, List<Monitor> sorted)
    {
        var center = CenterMonitor(sorted);
        int ci = sorted.IndexOf(center);
        double leftStart = sorted[0].Bounds.Left, rightStart = sorted[^1].Bounds.Right;
        double endX = center.Bounds.CenterX;
        var color = cfg.ColorFor(app);
        double dur = cfg.SweepSeconds, hold = cfg.HoldSeconds;

        var strips = new List<(int i, Monitor m, LayerWindow w)>();
        for (int i = 0; i < sorted.Count; i++)
        {
            var m = sorted[i];
            // 가운데 모니터는 퍼지는 고리(지름 약 660)가 들어가게 높게 띄운다
            var w = new LayerWindow(Band(m, m.Bounds.CenterY, m == center ? 820 : 260), clickThrough: true);
            w.ShowAt();
            windows.Add(w);
            strips.Add((i, m, w));
        }
        var c = PrepareCard(app, kind, title, subtitle, body, color, onConfirm);
        Anim.After(0.12, () =>
        {
            if (generation != gen) return;
            double t0 = Anim.Now + 0.05;
            foreach (var (i, m, w) in strips)
            {
                double y = w.Y(m.Bounds.CenterY), toX = w.X(endX);
                if (i <= ci)
                {
                    AddTrail(w, y, w.X(leftStart), toX, false, color, t0, dur, hold);
                    AddComet(w, y, w.X(leftStart), toX, false, color, t0, dur);
                }
                if (i >= ci)
                {
                    AddTrail(w, y, w.X(rightStart), toX, true, color, t0, dur, hold);
                    AddComet(w, y, w.X(rightStart), toX, true, color, t0, dur);
                }
                if (m == center) AddBurst(w, toX, y, color, t0 + dur - 0.12);
            }
            ShowCard(c, (center.Bounds.CenterX, center.Bounds.CenterY), sorted, 0.05 + dur - 0.15, cfg.CardSeconds);
            Anim.After(0.05 + dur + hold + 0.9, () => { if (generation == gen) TearDown(); });
        });
    }

    /// 모니터 m 에서 세로 위치 y 를 가운데로 하는 높이 h(WPF 단위)의 띠 (픽셀)
    static RECT Band(Monitor m, double y, double h)
    {
        int half = (int)(h * m.Scale / 2);
        int top = Math.Max(m.Bounds.Top, (int)y - half), bottom = Math.Min(m.Bounds.Bottom, (int)y + half);
        return new RECT { Left = m.Bounds.Left, Right = m.Bounds.Right, Top = top, Bottom = bottom };
    }

    static RECT Inset(RECT r, int d) => new() { Left = r.Left + d, Top = r.Top + d, Right = r.Right - d, Bottom = r.Bottom - d };
    static RECT Intersect(RECT a, RECT b) => new()
    {
        Left = Math.Max(a.Left, b.Left), Top = Math.Max(a.Top, b.Top),
        Right = Math.Max(Math.Max(a.Left, b.Left), Math.Min(a.Right, b.Right)),
        Bottom = Math.Max(Math.Max(a.Top, b.Top), Math.Min(a.Bottom, b.Bottom)),
    };

    void TearDown()
    {
        foreach (var w in windows) w.Close();
        windows.Clear();
    }

    void CloseCard()
    {
        var c = card;
        card = null;
        c?.FadeClose();
    }

    /// 빛의 머리: 밝은 점 + 색 꼬리. 강조색이 흰색처럼 밝으면 어두운 테두리를 둘러 밝은 배경에서도 보이게 한다.
    static void AddComet(LayerWindow w, double y, double fromX, double toX, bool movingLeft, Color color, double t0, double dur)
    {
        const double tailW = 620, h = 12, d = 30;
        var outline = color.Outline();
        var box = new Canvas { Width = tailW, Height = 40, Opacity = 0, IsHitTestVisible = false };
        var hot = color.IsLight() ? color : Colors.White;
        var clear = color.WithAlpha(0);
        var grad = new LinearGradientBrush { StartPoint = new Point(0, 0.5), EndPoint = new Point(1, 0.5) };
        if (movingLeft)
        {
            grad.GradientStops.Add(new GradientStop(hot, 0));
            grad.GradientStops.Add(new GradientStop(color, 0.12));
            grad.GradientStops.Add(new GradientStop(clear, 1));
        }
        else
        {
            grad.GradientStops.Add(new GradientStop(clear, 0));
            grad.GradientStops.Add(new GradientStop(color, 0.88));
            grad.GradientStops.Add(new GradientStop(hot, 1));
        }
        var tail = new Rectangle
        {
            Width = tailW, Height = h, RadiusX = h / 2, RadiusY = h / 2, Fill = grad,
            Effect = Glow.Of(outline ?? color, 22),
        };
        if (outline is { } o) { tail.Stroke = Glow.Brush(o); tail.StrokeThickness = 1; }
        Canvas.SetTop(tail, (40 - h) / 2);
        box.Children.Add(tail);
        var head = new Ellipse
        {
            Width = d, Height = d, Fill = Glow.Brush(color.IsLight() ? color : Colors.White),
            Effect = Glow.Of(outline ?? color, 26),
        };
        if (outline is { } o2) { head.Stroke = Glow.Brush(o2); head.StrokeThickness = 2; }
        Canvas.SetLeft(head, movingLeft ? -d / 2 : tailW - d / 2);
        Canvas.SetTop(head, 20 - d / 2);
        box.Children.Add(head);
        w.Root.Children.Add(box);
        Canvas.SetTop(box, y - 20);

        double total = dur + 0.5;
        Anim.Add(t =>
        {
            if (!w.IsVisible) return false;
            double p = (t - t0) / dur;
            double x = fromX + (toX - fromX) * timing(Math.Clamp(p, 0, 1));
            // 왼쪽으로 가면 머리가 상자 왼쪽 끝, 오른쪽으로 가면 오른쪽 끝에 있다
            Canvas.SetLeft(box, movingLeft ? x : x - tailW);
            double q = (t - t0) / total;
            box.Opacity = t < t0 ? 0 : Anim.Keyframes(new[] { 1.0, 1.0, 0.0 }, new[] { 0, dur / total, 1 }, q);
            return q < 1;
        });
    }

    /// 머리가 지나간 자리에 남는 가는 선과 넓은 은은한 띠
    static void AddTrail(LayerWindow w, double y, double fromX, double toX, bool movingLeft, Color color,
                         double t0, double dur, double hold)
    {
        double width = w.Root.Width;
        var outline = color.Outline();
        var parts = new List<FrameworkElement>();
        const double glowH = 110;
        var glowBrush = new LinearGradientBrush { StartPoint = new Point(0.5, 0), EndPoint = new Point(0.5, 1) };
        glowBrush.GradientStops.Add(new GradientStop(color.WithAlpha(0), 0));
        glowBrush.GradientStops.Add(new GradientStop(color.WithAlpha(0.22), 0.5));
        glowBrush.GradientStops.Add(new GradientStop(color.WithAlpha(0), 1));
        var glow = new Rectangle { Height = glowH, Fill = glowBrush };
        Canvas.SetTop(glow, y - glowH / 2);
        parts.Add(glow);
        // 밝은 강조색이면 선 뒤에 어두운 띠를 깔아 밝은 배경에서도 선이 보이게 한다
        if (outline is { } o)
        {
            var shade = new Rectangle { Height = 10, RadiusX = 5, RadiusY = 5, Fill = Glow.Brush(o) };
            Canvas.SetTop(shade, y - 5);
            parts.Add(shade);
        }
        var line = new Rectangle { Height = 4, Fill = Glow.Brush(color.WithAlpha(0.75)), Effect = Glow.Of(outline ?? color, 10) };
        Canvas.SetTop(line, y - 2);
        parts.Add(line);
        foreach (var p in parts) { p.Width = 0; p.IsHitTestVisible = false; w.Root.Children.Insert(0, p); }

        double fadeAt = t0 + dur + hold * 0.45;
        Anim.Add(t =>
        {
            if (!w.IsVisible) return false;
            double x = fromX + (toX - fromX) * timing(Math.Clamp((t - t0) / dur, 0, 1));
            if (t < t0) x = fromX;
            // 출발점과 머리 사이(지나간 쪽)만 보인다
            double a = Math.Clamp(Math.Min(fromX, x), 0, width), b = Math.Clamp(Math.Max(fromX, x), 0, width);
            double op = t < fadeAt ? 1 : Math.Max(0, 1 - (t - fadeAt) / 0.9);
            foreach (var p in parts)
            {
                Canvas.SetLeft(p, a);
                p.Width = Math.Max(0, b - a);
                p.Opacity = op;
            }
            return op > 0;
        });
    }

    /// 도착 앱 창의 테두리 깜빡임
    static void AddRing(LayerWindow w, RECT ring, Color color, double t0, double hold)
    {
        var values = new[] { 0, 1, 0.25, 1, 0.25, 1, 1, 0 };
        var times = new[] { 0, 0.08, 0.2, 0.32, 0.44, 0.56, 0.8, 1 };
        double x = w.X(ring.Left), y = w.Y(ring.Top), rw = ring.Width / w.S, rh = ring.Height / w.S;
        var shapes = new List<Rectangle>();
        if (color.Outline() is { } o)
            shapes.Add(new Rectangle { Stroke = Glow.Brush(o), StrokeThickness = 11 });
        shapes.Add(new Rectangle { Stroke = Glow.Brush(color), StrokeThickness = 6, Effect = Glow.Of(color.Outline() ?? color, 16) });
        foreach (var s in shapes)
        {
            s.Width = rw; s.Height = rh; s.RadiusX = 14; s.RadiusY = 14; s.Opacity = 0; s.IsHitTestVisible = false;
            Canvas.SetLeft(s, x); Canvas.SetTop(s, y);
            w.Root.Children.Add(s);
        }
        double total = hold + 0.6;
        Anim.Add(t =>
        {
            if (!w.IsVisible) return false;
            double q = (t - t0) / total;
            double op = t < t0 ? 0 : Anim.Keyframes(values, times, q);
            foreach (var s in shapes) s.Opacity = op;
            return q < 1;
        });
    }

    /// 두 빛이 만난 자리: 밝은 섬광 + 퍼져 나가는 고리 두 겹
    static void AddBurst(LayerWindow w, double cx, double cy, Color color, double t0)
    {
        var outline = color.Outline();
        const double d = 90;
        var flash = new Ellipse
        {
            Width = d, Height = d, Opacity = 0, IsHitTestVisible = false,
            Fill = Glow.Brush(color.IsLight() ? color : Colors.White),
            Effect = Glow.Of(outline ?? color, 40),
            RenderTransformOrigin = new Point(0.5, 0.5),
        };
        var fs = new ScaleTransform(0.3, 0.3);
        flash.RenderTransform = fs;
        Canvas.SetLeft(flash, cx - d / 2); Canvas.SetTop(flash, cy - d / 2);
        w.Root.Children.Add(flash);
        Anim.Add(t =>
        {
            if (!w.IsVisible) return false;
            double q = (t - t0) / 0.7;
            flash.Opacity = t < t0 ? 0 : Anim.Keyframes(new[] { 0.0, 1, 0 }, new[] { 0, 0.15, 1 }, q);
            fs.ScaleX = fs.ScaleY = 0.3 + 1.3 * Math.Clamp(q, 0, 1);
            return q < 1;
        });
        foreach (var (k, delay) in new[] { (0, 0.0), (1, 0.18) })
        {
            const double r = 60;
            var ring = new Ellipse
            {
                Width = 2 * r, Height = 2 * r, Opacity = 0, IsHitTestVisible = false,
                Stroke = Glow.Brush(color), StrokeThickness = k == 0 ? 6 : 3,
                Effect = Glow.Of(outline ?? color, 14),
                RenderTransformOrigin = new Point(0.5, 0.5),
            };
            var sc = new ScaleTransform(0.2, 0.2);
            ring.RenderTransform = sc;
            Canvas.SetLeft(ring, cx - r); Canvas.SetTop(ring, cy - r);
            w.Root.Children.Add(ring);
            double start = t0 + delay;
            Anim.Add(t =>
            {
                if (!w.IsVisible) return false;
                double q = (t - start) / 1.1;
                double e = Anim.EaseOut(Math.Clamp(q, 0, 1));
                ring.Opacity = t < start ? 0 : Anim.Keyframes(new[] { 0.0, 1, 0 }, new[] { 0, 0.1, 1 }, e);
                sc.ScaleX = sc.ScaleY = 0.2 + 5.3 * e;
                return q < 1;
            });
        }
    }

    /// 도착 지점 카드: 어느 앱에서 누가, 무엇을 + [닫기] [확인 — 열기].
    /// 새 창을 처음 그리는 데 시간이 걸려(실측 약 1초 — 글꼴·아이콘 읽기) 빛줄기를 띄울 때 화면 밖에 미리 만들어 둔다.
    CardWindow PrepareCard(NoteApp app, Kind kind, string title, string subtitle, string body, Color color, Action onConfirm)
    {
        var c = new CardWindow(app, kind, title, subtitle, body, color);
        card = c;
        c.Confirm += () => { CloseCard(); onConfirm(); };
        c.Dismiss += CloseCard;
        c.Show();
        return c;
    }

    void ShowCard(CardWindow c, (double x, double y) center, List<Monitor> mons, double delay, double seconds)
    {
        Anim.After(delay, () =>
        {
            if (card != c) return;
            c.ShowCentered(center, mons);
            Anim.After(seconds, () => { if (card == c) CloseCard(); });
        });
    }
}
