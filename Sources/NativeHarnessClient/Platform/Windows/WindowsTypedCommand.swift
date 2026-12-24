import Foundation

enum WindowsTypedCommand {
    private static let delay = 1500
    private static let typing = """
        using System; using System.Runtime.InteropServices; using System.Threading;
        public static class YardletTyping {
        [StructLayout(LayoutKind.Explicit, Size = 20)] struct Key { [FieldOffset(0)] public ushort Kind;
        [FieldOffset(4)] public int Down; [FieldOffset(8)] public ushort Count; [FieldOffset(10)] public ushort Code;
        [FieldOffset(14)] public ushort Letter; }
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern IntPtr CreateFileW(string name, uint access,
        uint share, IntPtr security, uint mode, uint flags, IntPtr template);
        [DllImport("kernel32.dll")] static extern bool WriteConsoleInputW(IntPtr input, Key[] keys, uint count, out uint written);
        public static void Later(string text, int delay) { Thread thread = new Thread(() => { Thread.Sleep(delay);
        IntPtr input = CreateFileW("CONIN$", 0xC0000000, 3, IntPtr.Zero, 3, 0, IntPtr.Zero); uint written;
        foreach (char letter in text) foreach (int down in new[] { 1, 0 }) { Key key = new Key { Kind = 1, Down = down,
        Count = 1, Code = (ushort)(letter == 13 ? 13 : 0), Letter = letter };
        WriteConsoleInputW(input, new[] { key }, 1, out written); } }); thread.IsBackground = true; thread.Start(); } }
        """

    static func launch(_ program: URL, arguments: [String], typing input: String,
                       lookup: ExecutableLookup = .current) -> (executable: URL, arguments: [String])? {
        CLIInstallCatalog.localTool(named: "powershell").map { shell in
            (shell, CLIInstallRecipe.powerShellArguments(
                script([lookup.nativePath(program)] + arguments, typing: input)))
        }
    }

    static func script(_ command: [String], typing input: String) -> String {
        let quoted = WindowsInstallConsole.quoted
        return [
            "try { Add-Type -TypeDefinition \(quoted(typing)); [YardletTyping]::Later(\(quoted(input)), \(delay)) } catch { }",
            "& " + command.map(quoted).joined(separator: " "),
            "exit $LASTEXITCODE"
        ].joined(separator: "; ")
    }
}
