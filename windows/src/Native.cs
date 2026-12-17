// Win32 호출 모음 — 창 찾기·앞으로 가져오기·모니터·SQLite(Windows 내장 winsqlite3.dll)

using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;

namespace ChatAlert;

[StructLayout(LayoutKind.Sequential)]
struct RECT
{
    public int Left, Top, Right, Bottom;
    public int Width => Right - Left;
    public int Height => Bottom - Top;
    public double CenterX => (Left + Right) / 2.0;
    public double CenterY => (Top + Bottom) / 2.0;
    public bool Contains(double x, double y) => x >= Left && x < Right && y >= Top && y < Bottom;
    public override string ToString() => $"({Left},{Top} {Width}x{Height})";
}

static class Native
{
    public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
    public delegate bool MonitorEnumProc(IntPtr hMonitor, IntPtr hdc, ref RECT rect, IntPtr data);

    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc f, IntPtr l);
    [DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr parent, EnumWindowsProc f, IntPtr l);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] public static extern IntPtr GetWindow(IntPtr h, uint cmd);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr h);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
    [DllImport("user32.dll")] public static extern bool AllowSetForegroundWindow(int pid);
    [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32.dll")] public static extern bool AttachThreadInput(uint a, uint b, bool attach);
    [DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr h, int idx);
    [DllImport("user32.dll")] public static extern int SetWindowLong(IntPtr h, int idx, int v);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll")] public static extern bool EnumDisplayMonitors(IntPtr hdc, IntPtr clip, MonitorEnumProc f, IntPtr data);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern bool GetMonitorInfo(IntPtr hMonitor, ref MONITORINFOEX info);
    [DllImport("shcore.dll")] public static extern int GetDpiForMonitor(IntPtr hMonitor, int type, out uint dpiX, out uint dpiY);
    [DllImport("dwmapi.dll")] public static extern int DwmGetWindowAttribute(IntPtr h, int attr, out RECT r, int size);
    [DllImport("dwmapi.dll")] public static extern int DwmGetWindowAttribute(IntPtr h, int attr, out int v, int size);
    [DllImport("kernel32.dll")] public static extern IntPtr OpenProcess(uint access, bool inherit, uint pid);
    [DllImport("kernel32.dll")] public static extern bool CloseHandle(IntPtr h);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] public static extern bool QueryFullProcessImageName(IntPtr h, int flags, StringBuilder s, ref int size);

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct MONITORINFOEX
    {
        public int cbSize;
        public RECT rcMonitor;
        public RECT rcWork;
        public uint dwFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string szDevice;
    }

    public const int GWL_EXSTYLE = -20;
    public const int WS_EX_TRANSPARENT = 0x20, WS_EX_TOOLWINDOW = 0x80, WS_EX_LAYERED = 0x80000, WS_EX_NOACTIVATE = 0x8000000, WS_EX_TOPMOST = 0x8;
    public static readonly IntPtr HWND_TOPMOST = new(-1);
    public const uint SWP_NOSIZE = 0x1, SWP_NOMOVE = 0x2, SWP_NOZORDER = 0x4, SWP_NOACTIVATE = 0x10, SWP_SHOWWINDOW = 0x40;
    public const int SW_RESTORE = 9, SW_SHOW = 5;
    const uint GW_OWNER = 4;
    const int DWMWA_EXTENDED_FRAME_BOUNDS = 9, DWMWA_CLOAKED = 14;

    [StructLayout(LayoutKind.Sequential)]
    struct PROCESS_POWER_THROTTLING_STATE { public uint Version, ControlMask, StateMask; }
    [DllImport("kernel32.dll")] static extern bool SetProcessInformation(IntPtr process, int infoClass, ref PROCESS_POWER_THROTTLING_STATE info, int size);
    [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();

    /// Windows 11 은 앞에 있지 않은 프로세스를 전원 절약(EcoQoS)으로 느리게 돌릴 수 있다.
    /// 이 프로그램은 늘 뒤에서 돌다가 효과를 보여 주므로 그 절약을 끈다.
    public static void DisablePowerThrottling()
    {
        var st = new PROCESS_POWER_THROTTLING_STATE { Version = 1, ControlMask = 0x1 | 0x4, StateMask = 0 };
        SetProcessInformation(GetCurrentProcess(), 4 /* ProcessPowerThrottling */, ref st, Marshal.SizeOf<PROCESS_POWER_THROTTLING_STATE>());
    }

    public static string Text(IntPtr h) { var s = new StringBuilder(512); GetWindowText(h, s, 512); return s.ToString(); }
    public static string Class(IntPtr h) { var s = new StringBuilder(256); GetClassName(h, s, 256); return s.ToString(); }
    public static IntPtr Owner(IntPtr h) => GetWindow(h, GW_OWNER);

    /// 그림자를 뺀 실제 창 경계(물리 픽셀). DWM 값을 못 읽으면 GetWindowRect.
    public static RECT Bounds(IntPtr h)
    {
        if (DwmGetWindowAttribute(h, DWMWA_EXTENDED_FRAME_BOUNDS, out RECT r, Marshal.SizeOf<RECT>()) == 0) return r;
        GetWindowRect(h, out r);
        return r;
    }

    /// 가상 데스크톱의 다른 데스크톱에 있거나 UWP 가 숨겨 둔(cloaked) 창인지
    public static bool IsCloaked(IntPtr h) => DwmGetWindowAttribute(h, DWMWA_CLOAKED, out int v, 4) == 0 && v != 0;

    public static uint Pid(IntPtr h) { GetWindowThreadProcessId(h, out var pid); return pid; }

    public static List<IntPtr> TopWindows(Func<IntPtr, bool> pred)
    {
        var o = new List<IntPtr>();
        EnumWindows((h, _) => { if (pred(h)) o.Add(h); return true; }, IntPtr.Zero);
        return o;
    }

    public static string? ProcessPath(uint pid)
    {
        var h = OpenProcess(0x1000 /* PROCESS_QUERY_LIMITED_INFORMATION */, false, pid);
        if (h == IntPtr.Zero) return null;
        try
        {
            var s = new StringBuilder(1024);
            int n = s.Capacity;
            return QueryFullProcessImageName(h, 0, s, ref n) ? s.ToString() : null;
        }
        finally { CloseHandle(h); }
    }

    public static HashSet<uint> Pids(IEnumerable<string> processNames)
    {
        var set = new HashSet<uint>();
        foreach (var n in processNames)
            foreach (var p in Process.GetProcessesByName(n))
            {
                set.Add((uint)p.Id);
                p.Dispose();
            }
        return set;
    }

    /// 백그라운드 프로그램이 다른 창을 맨 앞으로 가져온다.
    /// Windows 는 입력을 마지막으로 받은 프로세스만 포커스를 옮길 수 있게 막으므로(포그라운드 잠금)
    /// Alt 키를 한 번 눌렀다 떼서 잠금을 푼 뒤 올린다.
    public static void ForceForeground(IntPtr h)
    {
        if (IsIconic(h)) ShowWindow(h, SW_RESTORE);
        else ShowWindow(h, SW_SHOW);
        if (SetForegroundWindow(h)) { BringWindowToTop(h); return; }
        const byte VK_MENU = 0x12;
        const uint KEYUP = 0x2;
        keybd_event(VK_MENU, 0, 0, UIntPtr.Zero);
        keybd_event(VK_MENU, 0, KEYUP, UIntPtr.Zero);
        if (!SetForegroundWindow(h))
        {
            // 그래도 안 되면 지금 앞에 있는 창의 입력 스레드에 잠깐 붙어서 올린다
            var fg = GetForegroundWindow();
            uint fgThread = GetWindowThreadProcessId(fg, out _);
            uint me = GetCurrentThreadId();
            AttachThreadInput(me, fgThread, true);
            SetForegroundWindow(h);
            AttachThreadInput(me, fgThread, false);
        }
        BringWindowToTop(h);
    }
}

/// 모니터 한 대(좌표는 모두 물리 픽셀, 가상 데스크톱 기준)
sealed class Monitor
{
    public IntPtr Handle;
    public RECT Bounds;
    public RECT Work;
    public bool Primary;
    public double Scale = 1;   // 배율(100% = 1)
    public string Name = "";

    public static List<Monitor> All()
    {
        var list = new List<Monitor>();
        Native.EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, (IntPtr hm, IntPtr hdc, ref RECT rc, IntPtr data) =>
        {
            var mi = new Native.MONITORINFOEX { cbSize = Marshal.SizeOf<Native.MONITORINFOEX>() };
            if (Native.GetMonitorInfo(hm, ref mi))
            {
                double scale = 1;
                if (Native.GetDpiForMonitor(hm, 0, out var dx, out uint dy) == 0) scale = dx / 96.0;
                list.Add(new Monitor { Handle = hm, Bounds = mi.rcMonitor, Work = mi.rcWork, Primary = (mi.dwFlags & 1) != 0, Scale = scale, Name = mi.szDevice });
            }
            return true;
        }, IntPtr.Zero);
        return list.OrderBy(m => m.Bounds.Left).ToList();
    }

    public static Monitor? At(List<Monitor> all, double x, double y) => all.FirstOrDefault(m => m.Bounds.Contains(x, y));
    public override string ToString() => $"{Name}{(Primary ? "*" : "")} {Bounds} x{Scale:0.##}";
}

/// Windows 내장 SQLite(winsqlite3.dll) — 따로 깔 것 없이 알림 기록을 읽는다
static class Sqlite
{
    const string Dll = "winsqlite3.dll";
    public const int OK = 0, ROW = 100, DONE = 101, OPEN_READONLY = 1, OPEN_URI = 0x40;

    [DllImport(Dll, EntryPoint = "sqlite3_open_v2")] static extern int open_v2(byte[] filename, out IntPtr db, int flags, IntPtr vfs);
    [DllImport(Dll, EntryPoint = "sqlite3_close")] public static extern int Close(IntPtr db);
    [DllImport(Dll, EntryPoint = "sqlite3_busy_timeout")] public static extern int BusyTimeout(IntPtr db, int ms);
    [DllImport(Dll, EntryPoint = "sqlite3_prepare_v2")] static extern int prepare_v2(IntPtr db, byte[] sql, int n, out IntPtr st, IntPtr tail);
    [DllImport(Dll, EntryPoint = "sqlite3_step")] public static extern int Step(IntPtr st);
    [DllImport(Dll, EntryPoint = "sqlite3_finalize")] public static extern int Finalize(IntPtr st);
    [DllImport(Dll, EntryPoint = "sqlite3_bind_int64")] public static extern int BindInt64(IntPtr st, int i, long v);
    [DllImport(Dll, EntryPoint = "sqlite3_column_int64")] public static extern long ColumnInt64(IntPtr st, int i);
    [DllImport(Dll, EntryPoint = "sqlite3_column_bytes")] static extern int column_bytes(IntPtr st, int i);
    [DllImport(Dll, EntryPoint = "sqlite3_column_blob")] static extern IntPtr column_blob(IntPtr st, int i);
    [DllImport(Dll, EntryPoint = "sqlite3_column_text")] static extern IntPtr column_text(IntPtr st, int i);
    [DllImport(Dll, EntryPoint = "sqlite3_errmsg")] static extern IntPtr errmsg(IntPtr db);

    static byte[] Z(string s) => Encoding.UTF8.GetBytes(s + "\0");

    public static int Open(string path, out IntPtr db) =>
        // 읽기 전용으로 연다. 알림 서비스가 WAL 모드로 쓰고 있어도 읽기는 막히지 않는다
        open_v2(Z("file:///" + Uri.EscapeDataString(path).Replace("%5C", "/").Replace("%3A", ":") + "?mode=ro"), out db, OPEN_READONLY | OPEN_URI, IntPtr.Zero);

    public static int Prepare(IntPtr db, string sql, out IntPtr st) => prepare_v2(db, Z(sql), -1, out st, IntPtr.Zero);

    public static string Error(IntPtr db) => Marshal.PtrToStringUTF8(errmsg(db)) ?? "?";

    public static byte[] Blob(IntPtr st, int i)
    {
        int n = column_bytes(st, i);
        var p = column_blob(st, i);
        if (n <= 0 || p == IntPtr.Zero) return Array.Empty<byte>();
        var b = new byte[n];
        Marshal.Copy(p, b, 0, n);
        return b;
    }

    public static string Text(IntPtr st, int i)
    {
        var p = column_text(st, i);
        return p == IntPtr.Zero ? "" : Marshal.PtrToStringUTF8(p) ?? "";
    }
}
