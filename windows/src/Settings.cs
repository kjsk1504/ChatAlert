// 설정 창 — 맥 판 설정 창(SettingsView)과 같은 항목·같은 설정 파일 키를 쓴다.
// 열 때 config.json 을 새로 읽고 [저장] 할 때 다시 쓴다. 창에 없는 키(맥 판 전용 키·손으로 넣은 키)는 그대로 남겨,
// 같은 설정 파일을 맥에서 써도 잃는 값이 없다. 앱은 파일이 바뀐 것을 보고 바로 다시 읽는다.

using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text.Json.Nodes;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Shapes;

namespace ChatAlert;

sealed class SettingsWindow : Window
{
    static SettingsWindow? open;

    /// 이미 떠 있으면 앞으로 가져오고, 없으면 새로 띄운다
    public static void Show(Action onSaved)
    {
        if (open != null)
        {
            if (open.WindowState == WindowState.Minimized) open.WindowState = WindowState.Normal;
            open.Activate();
            return;
        }
        open = new SettingsWindow(onSaved);
        open.Closed += (_, _) => open = null;
        open.Show();
        open.Activate();
        Native.ForceForeground(new WindowInteropHelper(open).Handle);
    }

    /// 점검용: 화면 밖에 띄운 설정 창을 PNG 로 그린다(사용 중인 화면을 가리지 않게). --settings-shot <png> [위에서부터 px]
    public static void Snapshot(string png, double scrollTo, bool save = false)
    {
        var w = new SettingsWindow(() => { }) { WindowStartupLocation = WindowStartupLocation.Manual, Left = -20000, Top = -20000, ShowActivated = false, ShowInTaskbar = false };
        w.Show();
        w.UpdateLayout();
        if (save) w.Save();   // 점검: 값을 고치지 않고 [저장] — 저장한 파일이 원래 설정과 같은 뜻인지 본다
        if (w.Content is DockPanel dp && dp.Children.OfType<ScrollViewer>().FirstOrDefault() is { } sv) { sv.ScrollToVerticalOffset(scrollTo); w.UpdateLayout(); }
        var src = (FrameworkElement)w.Content;
        var dpi = VisualTreeHelper.GetDpi(w);
        var rtb = new System.Windows.Media.Imaging.RenderTargetBitmap((int)(src.ActualWidth * dpi.DpiScaleX), (int)(src.ActualHeight * dpi.DpiScaleY),
            dpi.PixelsPerInchX, dpi.PixelsPerInchY, PixelFormats.Pbgra32);
        // 창 배경(Mica)은 그림에 안 잡히므로 테마 배경색을 먼저 깐다
        var dv = new DrawingVisual();
        using (var dc = dv.RenderOpen())
        {
            var bg = w.TryFindResource("SolidBackgroundFillColorBaseBrush") as Brush ?? Brushes.White;
            dc.DrawRectangle(bg, null, new Rect(0, 0, src.ActualWidth, src.ActualHeight));
        }
        rtb.Render(dv);
        rtb.Render(src);
        var enc = new System.Windows.Media.Imaging.PngBitmapEncoder();
        enc.Frames.Add(System.Windows.Media.Imaging.BitmapFrame.Create(rtb));
        using (var f = File.Create(png)) enc.Save(f);
        w.Close();
    }

    readonly Action onSaved;
    readonly StackPanel body = new() { Margin = new Thickness(20, 8, 20, 20) };
    readonly TextBlock message = new() { VerticalAlignment = VerticalAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis };

    // 나
    readonly TextBox names = new(), userIDs = new(), emails = new();
    // 앱별
    readonly Dictionary<NoteApp, Color> colors = new();
    readonly Dictionary<NoteApp, (Rectangle swatch, TextBlock hex)> colorViews = new();
    readonly Dictionary<NoteApp, ComboBox> dirs = new();
    readonly Dictionary<NoteApp, ComboBox> screens = new();   // 네 꼭짓점 방식에서 쓸 모니터(그 방식을 고를 때만 보인다)
    readonly Dictionary<NoteApp, CheckBox> hide = new();
    // 효과
    readonly NumberBox sweepSeconds = new(0.3, 5, 0.1), holdSeconds = new(0.5, 10, 0.1), cardSeconds = new(3, 120, 1),
        bubbleSeconds = new(1, 60, 1), bubbleMax = new(1, 10, 1);
    readonly CheckBox bubbleOnMain = new(), quietFront = new();
    // 분류
    readonly CheckBox dmTitle = new(), discordChannel = new(), kakaoPopup = new();
    readonly NumberBox duplicateWindow = new(0, 60, 1);
    // 메일
    readonly CheckBox mailEnabled = new();
    readonly ComboBox mailOpenWith = new();
    // 고급
    readonly NumberBox pollInterval = new(0.3, 5, 0.1), logBodyChars = new(0, 500, 10);

    static readonly (SweepDir dir, string key, string label)[] dirChoices =
    {
        (SweepDir.Auto, "auto", "자동 — 반대편 모니터부터"),
        (SweepDir.Left, "left", "← 왼쪽으로"),
        (SweepDir.Right, "right", "오른쪽으로 →"),
        (SweepDir.Up, "up", "↑ 위로"),
        (SweepDir.Down, "down", "↓ 아래로"),
        (SweepDir.Both, "both", "양옆 → 가운데"),
        (SweepDir.BothV, "updown", "위아래 → 가운데"),
        (SweepDir.Corners, "corners", "네 꼭짓점 → 한 점"),
    };

    SettingsWindow(Action onSaved)
    {
        this.onSaved = onSaved;
        Title = "ChatAlert 설정";
        Width = 720;
        Height = 780;
        MinWidth = 560;
        MinHeight = 480;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        FontFamily = UiParts.Font;
        FontSize = 13;
#pragma warning disable WPF0001   // .NET 9 의 Windows 11 모양(Fluent) 테마 — 시스템 밝은/어두운 설정을 따른다
        ThemeMode = ThemeMode.System;
#pragma warning restore WPF0001

        BuildBody();
        var scroll = new ScrollViewer { Content = body, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };

        var bar = new DockPanel { Margin = new Thickness(20, 10, 20, 14), LastChildFill = true };
        var buttons = new StackPanel { Orientation = Orientation.Horizontal };
        buttons.Children.Add(Btn("되돌리기", (_, _) => Fill()));
        buttons.Children.Add(Btn("닫기", (_, _) => Close(), cancel: true));
        var save = Btn("저장", (_, _) => Save(), primary: true);
        save.ToolTip = "Ctrl+S";
        buttons.Children.Add(save);
        DockPanel.SetDock(buttons, Dock.Right);
        bar.Children.Add(buttons);
        bar.Children.Add(message);

        var root = new DockPanel();
        var sep = new Border { Height = 1, Opacity = 0.25 };
        sep.SetResourceReference(Border.BackgroundProperty, SystemColors.ControlTextBrushKey);
        var bottom = new StackPanel();
        bottom.Children.Add(sep);
        bottom.Children.Add(bar);
        DockPanel.SetDock(bottom, Dock.Bottom);
        root.Children.Add(bottom);
        root.Children.Add(scroll);
        Content = root;

        KeyDown += (_, e) =>
        {
            if (e.Key == Key.S && Keyboard.Modifiers == ModifierKeys.Control) { Save(); e.Handled = true; }
        };
        Fill();
    }

    // MARK: 화면

    void BuildBody()
    {
        Section("나",
            "여러 개는 쉼표로 나눕니다. 메시지에 이름·ID 가 들어 있으면 @태그로 봅니다. 내 주소에서 온 메일은 띄우지 않습니다.",
            Row("내 표시 이름", Field(names, "홍길동, Gildong")),
            Row("Slack 사용자 ID", Field(userIDs, "U0XXXXXXXXX")),
            Row("내 메일 주소", Field(emails, "me@example.com")));

        var appRows = new List<UIElement>();
        foreach (var a in NoteAppInfo.All)
        {
            var g = new Grid { Margin = new Thickness(0, 4, 0, 4) };
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(72) });
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(120) });
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var label = new TextBlock { Text = a.Label(), VerticalAlignment = VerticalAlignment.Center };
            g.Children.Add(label);

            // 색: 견본 + 값, 누르면 색 고르기 창
            var swatch = new Rectangle { Width = 18, Height = 18, RadiusX = 4, RadiusY = 4, StrokeThickness = 1, Stroke = new SolidColorBrush(Color.FromArgb(110, 0, 0, 0)) };
            var hex = new TextBlock { Margin = new Thickness(8, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center, FontFamily = new FontFamily("Cascadia Mono, Consolas") };
            var content = new StackPanel { Orientation = Orientation.Horizontal };
            content.Children.Add(swatch);
            content.Children.Add(hex);
            var app = a;
            var colorBtn = new Button { Content = content, HorizontalAlignment = HorizontalAlignment.Left, Padding = new Thickness(8, 4, 10, 4), ToolTip = "눌러서 색 고르기" };
            colorBtn.Click += (_, _) => PickColor(app);
            colorViews[a] = (swatch, hex);
            Grid.SetColumn(colorBtn, 1);
            g.Children.Add(colorBtn);

            var combo = new ComboBox { Margin = new Thickness(8, 0, 8, 0), VerticalAlignment = VerticalAlignment.Center };
            foreach (var d in dirChoices) combo.Items.Add(new ComboBoxItem { Content = d.label, Tag = d.dir });
            dirs[a] = combo;
            // 네 꼭짓점을 고르면 옆에 어느 모니터에서 할지 고르는 칸이 나온다
            var screen = new ComboBox { Margin = new Thickness(0, 0, 8, 0), VerticalAlignment = VerticalAlignment.Center, MinWidth = 150, Visibility = Visibility.Collapsed, ToolTip = "네 꼭짓점 빛이 모일 모니터" };
            screens[a] = screen;
            combo.SelectionChanged += (_, _) =>
                screen.Visibility = combo.SelectedIndex >= 0 && dirChoices[combo.SelectedIndex].dir == SweepDir.Corners ? Visibility.Visible : Visibility.Collapsed;
            var dirCell = new Grid();
            dirCell.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            dirCell.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            dirCell.Children.Add(combo);
            Grid.SetColumn(screen, 1);
            dirCell.Children.Add(screen);
            Grid.SetColumn(dirCell, 2);
            g.Children.Add(dirCell);

            var h = new CheckBox { Content = "내용 숨김", VerticalAlignment = VerticalAlignment.Center };
            hide[a] = h;
            Grid.SetColumn(h, 3);
            g.Children.Add(h);
            appRows.Add(g);
        }
        Section("앱별 색·빛줄기 방향",
            "자동은 앱 창이 있는 자리의 반대편 끝 모니터에서 빛줄기가 출발합니다(창이 안 보이면 주 모니터 기준). " +
            "모니터를 위아래로 쌓아 두었으면 자동은 세로로 지나갑니다. " +
            "네 꼭짓점은 고른 모니터의 네 모서리에서 빛이 나와 앱 창(없으면 화면 가운데)으로 모입니다. " +
            "내용 숨김을 켠 앱은 보낸 사람·본문 없이 '새 메시지가 왔습니다'만 띄웁니다.",
            appRows.ToArray());

        Section("효과", null,
            NumRow("빛줄기가 지나가는 시간", sweepSeconds, "초"),
            NumRow("도착 뒤 테두리가 남는 시간", holdSeconds, "초"),
            NumRow("태그·DM 카드가 남는 시간", cardSeconds, "초"),
            NumRow("버블이 떠 있는 시간", bubbleSeconds, "초"),
            NumRow("모니터마다 버블 최대 수", bubbleMax, "개"),
            Check(bubbleOnMain, "주 모니터에도 버블 띄우기"),
            Check(quietFront, "그 앱을 보고 있을 때는 띄우지 않기"));

        Section("분류",
            "카카오톡 PC 는 Windows 알림 대신 자체 알림 창을 띄워서, 그 창이 새로 뜨는 것을 보고 새 메시지로 봅니다(내용은 읽지 못함).",
            Check(dmTitle, "Slack: 제목 모양으로 1:1 DM 추정"),
            Check(discordChannel, "Discord: (#채널) 표시로 서버 채널 가려내기"),
            Check(kakaoPopup, "카카오톡 PC 알림 창 감시"),
            NumRow("PC 앱·휴대폰 연결로 두 번 온 같은 알림을 거르는 시간", duplicateWindow, "초"));

        mailOpenWith.Items.Add(new ComboBoxItem { Content = "메일 앱 (Outlook 등)", Tag = "mail" });
        mailOpenWith.Items.Add(new ComboBoxItem { Content = "기본 브라우저의 Gmail", Tag = "gmail" });
        mailOpenWith.MinWidth = 220;
        Section("메일",
            "새 메일(Outlook·Windows 메일·Chrome 의 Gmail 알림)은 기본으로 양옆 끝 모니터에서 빛이 와 가운데에서 만납니다(방향은 위 '앱별 색·빛줄기 방향'의 Mail 에서 바꿉니다).",
            Check(mailEnabled, "새 메일 알림"),
            Row("[확인] 으로 열 곳", mailOpenWith, stretch: false));

        var tools = new WrapPanel { Margin = new Thickness(-8, 6, 0, 0) };   // 버튼마다 붙은 왼쪽 여백만큼 당긴다
        tools.Children.Add(Btn("JSON 파일 직접 편집", (_, _) => Opener.Shell2("notepad.exe", $"\"{Paths.Config}\"")));
        tools.Children.Add(Btn("탐색기에서 보기", (_, _) => Opener.Shell2("explorer.exe", $"/select,\"{Paths.Config}\"")));
        tools.Children.Add(Btn("로그 열기", (_, _) => Opener.Shell2("notepad.exe", $"\"{Paths.Log}\"")));
        Section("고급",
            $"설정 파일: {Paths.Config}\n알림 발신자 규칙(windowsSources)은 JSON 파일에서 고칩니다. 지금 {Paths.Version}.",
            NumRow("알림 기록을 읽는 주기", pollInterval, "초"),
            NumRow("로그에 남길 본문 글자 수", logBodyChars, "자"),
            tools);
    }

    void Section(string title, string? note, params UIElement[] rows)
    {
        body.Children.Add(new TextBlock
        {
            Text = title, FontSize = 14, FontWeight = FontWeights.SemiBold, Margin = new Thickness(2, 16, 0, 6),
        });
        var card = new Border { CornerRadius = new CornerRadius(8), Padding = new Thickness(14, 8, 14, 8), BorderThickness = new Thickness(1) };
        card.SetResourceReference(Border.BackgroundProperty, "CardBackgroundFillColorDefaultBrush");
        card.SetResourceReference(Border.BorderBrushProperty, "CardStrokeColorDefaultBrush");
        var stack = new StackPanel();
        foreach (var r in rows) stack.Children.Add(r);
        card.Child = stack;
        body.Children.Add(card);
        if (note != null)
        {
            var t = new TextBlock { Text = note, FontSize = 12, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(4, 6, 4, 0), Opacity = 0.7 };
            body.Children.Add(t);
        }
    }

    static UIElement Row(string label, FrameworkElement control, bool stretch = true)
    {
        var g = new Grid { Margin = new Thickness(0, 4, 0, 4) };
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(150) });
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        g.Children.Add(new TextBlock { Text = label, VerticalAlignment = VerticalAlignment.Center });
        control.HorizontalAlignment = stretch ? HorizontalAlignment.Stretch : HorizontalAlignment.Left;
        Grid.SetColumn(control, 1);
        g.Children.Add(control);
        return g;
    }

    static FrameworkElement Field(TextBox box, string placeholder)
    {
        // 비어 있을 때 흐린 예시 글자를 겹쳐 보인다
        var hint = new TextBlock { Text = placeholder, Opacity = 0.45, IsHitTestVisible = false, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(11, 0, 0, 0) };
        box.TextChanged += (_, _) => hint.Visibility = box.Text.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
        var g = new Grid();
        g.Children.Add(box);
        g.Children.Add(hint);
        return g;
    }

    static UIElement NumRow(string label, NumberBox n, string unit)
    {
        var g = new Grid { Margin = new Thickness(0, 3, 0, 3) };
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        g.Children.Add(new TextBlock { Text = label, VerticalAlignment = VerticalAlignment.Center, TextWrapping = TextWrapping.Wrap });
        var right = new StackPanel { Orientation = Orientation.Horizontal };
        right.Children.Add(n.Box);
        right.Children.Add(new TextBlock { Text = unit, Width = 24, Margin = new Thickness(6, 0, 6, 0), VerticalAlignment = VerticalAlignment.Center, Opacity = 0.7 });
        right.Children.Add(n.Minus);
        right.Children.Add(n.Plus);
        Grid.SetColumn(right, 1);
        g.Children.Add(right);
        return g;
    }

    static UIElement Check(CheckBox c, string label)
    {
        c.Content = label;
        c.Margin = new Thickness(0, 5, 0, 5);
        return c;
    }

    static Button Btn(string text, RoutedEventHandler click, bool primary = false, bool cancel = false)
    {
        var b = new Button { Content = text, Margin = new Thickness(8, 0, 0, 0), Padding = new Thickness(14, 5, 14, 5), MinWidth = 76, IsCancel = cancel };
        if (primary) b.SetResourceReference(StyleProperty, "AccentButtonStyle");
        b.Click += click;
        return b;
    }

    // MARK: 값

    /// 설정 파일을 새로 읽어 창에 채운다
    void Fill()
    {
        var c = Config.Load();
        names.Text = string.Join(", ", c.MyNames);
        userIDs.Text = string.Join(", ", c.MyUserIDs);
        emails.Text = string.Join(", ", c.MyEmails);
        foreach (var a in NoteAppInfo.All)
        {
            SetColor(a, c.ColorFor(a));
            var d = c.SweepDirs.GetValueOrDefault(a, a.DefaultSweep());
            dirs[a].SelectedIndex = Array.FindIndex(dirChoices, x => x.dir == d);
            FillScreens(screens[a], c.CornerScreens.GetValueOrDefault(a) ?? "auto");
            hide[a].IsChecked = c.HideContentApps.Contains(a);
        }
        sweepSeconds.Value = c.SweepSeconds;
        holdSeconds.Value = c.HoldSeconds;
        cardSeconds.Value = c.CardSeconds;
        bubbleSeconds.Value = c.BubbleSeconds;
        bubbleMax.Value = c.BubbleMax;
        bubbleOnMain.IsChecked = c.BubbleOnMainScreen;
        quietFront.IsChecked = c.QuietWhenAppFrontmost;
        dmTitle.IsChecked = c.DmTitleHeuristic;
        discordChannel.IsChecked = c.DiscordChannelHeuristic;
        kakaoPopup.IsChecked = c.KakaoPopupWatch;
        duplicateWindow.Value = c.DuplicateWindowSeconds;
        mailEnabled.IsChecked = c.MailEnabled;
        mailOpenWith.SelectedIndex = c.MailOpenWith == "gmail" ? 1 : 0;
        pollInterval.Value = c.PollInterval;
        logBodyChars.Value = c.LogBodyChars;
        message.Text = "";
    }

    /// 모니터 고르기 칸: 앱 창이 있는 모니터 · 주 모니터 · 지금 연결된 모니터들(주 모니터에서 본 자리로 이름 붙임)
    static void FillScreens(ComboBox box, string selected)
    {
        box.Items.Clear();
        box.Items.Add(new ComboBoxItem { Content = "앱 창이 있는 모니터", Tag = "auto" });
        box.Items.Add(new ComboBoxItem { Content = "주 모니터", Tag = "primary" });
        var mons = Monitor.All();
        var primary = mons.FirstOrDefault(m => m.Primary) ?? mons.FirstOrDefault();
        var used = new Dictionary<string, int>();
        foreach (var m in mons)
        {
            string where = "주";
            if (!m.Primary && primary != null)
            {
                double dx = m.Bounds.CenterX - primary.Bounds.CenterX, dy = m.Bounds.CenterY - primary.Bounds.CenterY;
                where = Math.Abs(dx) >= Math.Abs(dy) ? (dx < 0 ? "왼쪽" : "오른쪽") : (dy < 0 ? "위" : "아래");
            }
            used[where] = used.GetValueOrDefault(where) + 1;
            string label = $"{where} 모니터{(used[where] > 1 ? " " + used[where] : "")} ({m.Bounds.Width}×{m.Bounds.Height})";
            box.Items.Add(new ComboBoxItem { Content = label, Tag = m.Name });
        }
        int i = box.Items.Cast<ComboBoxItem>().ToList().FindIndex(x => string.Equals((string)x.Tag, selected, StringComparison.OrdinalIgnoreCase));
        if (i < 0)
        {
            // 지금은 연결되지 않은 모니터 — 고른 값을 지우지 않고 남겨 둔다(그동안은 앱 창이 있는 모니터로 한다)
            box.Items.Add(new ComboBoxItem { Content = "연결 안 된 모니터", Tag = selected });
            i = box.Items.Count - 1;
        }
        box.SelectedIndex = i;
    }

    void SetColor(NoteApp a, Color c)
    {
        colors[a] = c;
        var (swatch, hex) = colorViews[a];
        swatch.Fill = new SolidColorBrush(c);
        hex.Text = Hex(c);
    }

    static string Hex(Color c) => $"#{c.R:X2}{c.G:X2}{c.B:X2}";

    sealed class DialogOwner : System.Windows.Forms.IWin32Window
    {
        public IntPtr Handle { get; init; }
    }

    void PickColor(NoteApp a)
    {
        var cur = colors[a];
        using var dlg = new System.Windows.Forms.ColorDialog
        {
            FullOpen = true, AnyColor = true,
            Color = System.Drawing.Color.FromArgb(cur.R, cur.G, cur.B),
            // 사용자 지정 색 칸에 앱들의 기본 색을 넣어 둔다(되돌리기 쉽게). 값은 0x00BBGGRR.
            CustomColors = NoteAppInfo.All.Select(x => ColorUtil.Parse(x.DefaultColor())!.Value)
                .Select(c => c.R | (c.G << 8) | (c.B << 16)).ToArray(),
        };
        if (dlg.ShowDialog(new DialogOwner { Handle = new WindowInteropHelper(this).Handle }) != System.Windows.Forms.DialogResult.OK) return;
        SetColor(a, Color.FromRgb(dlg.Color.R, dlg.Color.G, dlg.Color.B));
        message.Text = "저장해야 적용됩니다";
    }

    /// "홍길동, Gildong" → ["홍길동", "Gildong"] (쉼표·줄바꿈으로 나눈다)
    static JsonArray List(string s) =>
        new(s.Split(new[] { ',', '\n' }).Select(x => x.Trim()).Where(x => x.Length > 0).Select(x => (JsonNode)JsonValue.Create(x)!).ToArray());

    void Save()
    {
        var bad = new[] { sweepSeconds, holdSeconds, cardSeconds, bubbleSeconds, bubbleMax, duplicateWindow, pollInterval, logBodyChars }
            .FirstOrDefault(n => !n.Valid);
        if (bad != null)
        {
            message.Text = $"숫자가 아닌 값이 있습니다: '{bad.Box.Text}'";
            bad.Box.Focus();
            return;
        }
        var err = Config.Update(j =>
        {
            j["myNames"] = List(names.Text);
            j["myUserIDs"] = List(userIDs.Text);
            j["myEmails"] = List(emails.Text);
            var col = new JsonObject();
            var dir = new JsonObject();
            var scr = new JsonObject();
            foreach (var a in NoteAppInfo.All)
            {
                col[a.Key()] = Hex(colors[a]);
                dir[a.Key()] = dirChoices[Math.Max(0, dirs[a].SelectedIndex)].key;
                scr[a.Key()] = (screens[a].SelectedItem as ComboBoxItem)?.Tag as string ?? "auto";
            }
            j["appColors"] = col;
            j["sweepDirections"] = dir;
            j["cornerScreens"] = scr;
            j["hideContent"] = new JsonArray(NoteAppInfo.All.Where(a => hide[a].IsChecked == true).Select(a => (JsonNode)JsonValue.Create(a.Key())!).ToArray());
            j["sweepSeconds"] = sweepSeconds.Value;
            j["holdSeconds"] = holdSeconds.Value;
            j["cardSeconds"] = cardSeconds.Value;
            j["bubbleSeconds"] = bubbleSeconds.Value;
            j["bubbleMax"] = (int)bubbleMax.Value;
            j["bubbleOnMainScreen"] = bubbleOnMain.IsChecked == true;
            j["quietWhenAppFrontmost"] = quietFront.IsChecked == true;
            j.Remove("quietWhenSlackFrontmost");   // 예전 키 — 새 키와 어긋나지 않게 뺀다(맥 판과 같게)
            j["dmTitleHeuristic"] = dmTitle.IsChecked == true;
            j["discordChannelHeuristic"] = discordChannel.IsChecked == true;
            j["kakaoPopupWatch"] = kakaoPopup.IsChecked == true;
            j["duplicateWindowSeconds"] = duplicateWindow.Value;
            j["mailEnabled"] = mailEnabled.IsChecked == true;
            j["mailOpenWith"] = (string)((ComboBoxItem)mailOpenWith.SelectedItem).Tag;
            j["pollInterval"] = pollInterval.Value;
            j["logBodyChars"] = (int)logBodyChars.Value;
        }, "설정 창");
        if (err != null) { message.Text = "저장하지 못했습니다: " + err; return; }
        message.Text = "저장했습니다 — 바로 적용됩니다";
        onSaved();
    }
}

/// 숫자 칸: 글자 입력 + [−][+] (맥 판의 Stepper 자리)
sealed class NumberBox
{
    public readonly TextBox Box = new() { Width = 64, TextAlignment = TextAlignment.Right, VerticalContentAlignment = VerticalAlignment.Center };
    public readonly Button Minus = new() { Content = "−", Width = 32, Margin = new Thickness(0, 0, 4, 0) };
    public readonly Button Plus = new() { Content = "+", Width = 32 };
    readonly double min, max, step;

    public NumberBox(double min, double max, double step)
    {
        (this.min, this.max, this.step) = (min, max, step);
        Minus.Click += (_, _) => { if (Valid) Value -= step; };
        Plus.Click += (_, _) => { if (Valid) Value += step; };
    }

    bool TryParse(out double v) => double.TryParse(Box.Text.Trim(), NumberStyles.Float, CultureInfo.InvariantCulture, out v);

    public bool Valid => TryParse(out _);

    /// 읽을 때 범위 안으로 맞추고 걸음 단위로 반올림한다
    public double Value
    {
        get
        {
            TryParse(out var v);
            v = Math.Clamp(v, min, max);
            return Math.Round(Math.Round(v / step) * step, step < 1 ? 1 : 0);
        }
        set
        {
            var v = Math.Clamp(Math.Round(Math.Round(value / step) * step, step < 1 ? 1 : 0), min, max);
            Box.Text = v.ToString(step < 1 ? "0.0" : "0", CultureInfo.InvariantCulture);
        }
    }
}
