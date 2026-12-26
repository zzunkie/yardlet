Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class YardletTray {
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string className, string title);
    [DllImport("user32.dll")]
    static extern uint GetWindowThreadProcessId(IntPtr window, out uint process);
    [DllImport("user32.dll")]
    static extern bool PostMessage(IntPtr window, uint message, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll")]
    public static extern bool IsWindowVisible(IntPtr window);
    [StructLayout(LayoutKind.Sequential)]
    struct Identifier { public uint size; public IntPtr window; public uint id; public Guid item; }
    [StructLayout(LayoutKind.Sequential)]
    struct Rect { public int left; public int top; public int right; public int bottom; }
    [DllImport("shell32.dll")]
    static extern int Shell_NotifyIconGetRect(ref Identifier identifier, out Rect place);

    public static IntPtr Window(int processId) {
        IntPtr found = IntPtr.Zero;
        while ((found = FindWindowEx(IntPtr.Zero, found, "YardletTrayWindow", null)) != IntPtr.Zero) {
            uint owner;
            GetWindowThreadProcessId(found, out owner);
            if (owner == processId) return found;
        }
        return IntPtr.Zero;
    }

    public static bool HasIcon(IntPtr window) {
        Identifier identifier = new Identifier();
        identifier.size = (uint)Marshal.SizeOf(typeof(Identifier));
        identifier.window = window;
        identifier.id = 1;
        Rect place;
        return Shell_NotifyIconGetRect(ref identifier, out place) == 0;
    }

    public static bool Click(IntPtr window) { return PostMessage(window, 0x8001, IntPtr.Zero, new IntPtr(0x400 | (1 << 16))); }

    public static bool Quit(IntPtr window) { return PostMessage(window, 0x0111, new IntPtr(3), IntPtr.Zero); }
}
'@

function Close-Yardlet([System.Diagnostics.Process] $Process, [int] $Seconds = 30) {
    $Process.Refresh()
    $window = $Process.MainWindowHandle
    [void]$Process.CloseMainWindow()
    $deadline = (Get-Date).AddSeconds($Seconds)
    while ((Get-Date) -lt $deadline) {
        if ($Process.HasExited) { return 'quit when its window closed' }
        if ($window -ne [IntPtr]::Zero -and -not [YardletTray]::IsWindowVisible($window)) { break }
        Start-Sleep -Milliseconds 250
    }
    if ($Process.HasExited) { return 'quit when its window closed' }
    if ($window -eq [IntPtr]::Zero -or [YardletTray]::IsWindowVisible($window)) { return 'the window stayed open' }
    $tray = [YardletTray]::Window($Process.Id)
    if ($tray -eq [IntPtr]::Zero) {
        # Without an icon, closing the window quits: the app hides it first, then ends its tasks for up to five seconds.
        if ($Process.WaitForExit($Seconds * 1000)) { return 'quit when its window closed' }
        return 'kept running without a tray icon'
    }
    [void][YardletTray]::Quit($tray)
    if (-not $Process.WaitForExit($Seconds * 1000)) { return 'did not quit from the tray' }
    return 'quit from the tray'
}
