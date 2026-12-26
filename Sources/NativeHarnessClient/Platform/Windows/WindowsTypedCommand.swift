import Foundation

enum WindowsTypedCommand {
    private static let delay = 1500
    private static let patience = 120_000
    private static let typing = """
        using System; using System.Runtime.InteropServices; using System.Threading;
        public static class YardletTyping {
        [StructLayout(LayoutKind.Explicit, Size = 20)] struct Key { [FieldOffset(0)] public ushort Kind;
        [FieldOffset(4)] public int Down; [FieldOffset(8)] public ushort Count; [FieldOffset(10)] public ushort Code;
        [FieldOffset(14)] public ushort Letter; }
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern IntPtr CreateFileW(string name, uint access,
        uint share, IntPtr security, uint mode, uint flags, IntPtr template);
        [DllImport("kernel32.dll")] static extern bool WriteConsoleInputW(IntPtr input, Key[] keys, uint count, out uint written);
        [DllImport("kernel32.dll")] static extern bool GetConsoleScreenBufferInfo(IntPtr output, [Out] short[] info);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern bool ReadConsoleOutputCharacterW(IntPtr output,
        [Out] char[] text, uint count, int from, out uint read);
        [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr handle);
        static bool Shows(string words) { IntPtr output = CreateFileW("CONOUT$", 0xC0000000, 3, IntPtr.Zero, 3, 0, IntPtr.Zero);
        short[] info = new short[11]; uint read = 0; char[] text = new char[0];
        if (GetConsoleScreenBufferInfo(output, info)) { text = new char[info[0] * (info[8] - info[6] + 1)];
        ReadConsoleOutputCharacterW(output, text, (uint)text.Length, info[6] << 16, out read); }
        CloseHandle(output); return new string(text, 0, (int)read).Contains(words); }
        public static void Later(string text, int delay, string words, int patience) { Thread thread = new Thread(() => {
        for (int waited = 0; words.Length > 0 && !Shows(words); waited += 200) { if (waited > patience) return; Thread.Sleep(200); }
        Thread.Sleep(words.Length > 0 ? 200 : delay);
        IntPtr input = CreateFileW("CONIN$", 0xC0000000, 3, IntPtr.Zero, 3, 0, IntPtr.Zero); uint written;
        foreach (char letter in text) foreach (int down in new[] { 1, 0 }) { Key key = new Key { Kind = 1, Down = down,
        Count = 1, Code = (ushort)(letter == 13 ? 13 : 0), Letter = letter };
        WriteConsoleInputW(input, new[] { key }, 1, out written); } }); thread.IsBackground = true; thread.Start(); } }
        """

    static func launch(_ program: URL, arguments: [String], typing input: String, after words: String? = nil,
                       lookup: ExecutableLookup = .current) -> (executable: URL, arguments: [String])? {
        CLIInstallCatalog.localTool(named: "powershell").map { shell in
            (shell, CLIInstallRecipe.powerShellArguments(
                script([lookup.nativePath(program)] + arguments, typing: input, after: words)))
        }
    }

    static func script(_ command: [String], typing input: String, after words: String? = nil) -> String {
        let quoted = WindowsInstallConsole.quoted
        return [
            "try { Add-Type -TypeDefinition \(quoted(typing)); [YardletTyping]::Later(\(quoted(input)), \(delay), \(quoted(words ?? "")), \(patience)) } catch { }",
            "& " + command.map(quoted).joined(separator: " "),
            WindowsInstallConsole.waitingAfterFailure([
                "Start-Sleep -Milliseconds \(delay + 500)", "try { $Host.UI.RawUI.FlushInputBuffer() } catch { }"
            ])
        ].joined(separator: "; ")
    }
}
