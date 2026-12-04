param([string[]]$Frames = @(), [int]$ListenMs = 1200, [int]$PassiveMs = 1500, [int]$Offset = 0)
Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using Microsoft.Win32.SafeHandles;
public static class HidProbe {
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern SafeFileHandle CreateFile(string name, uint access, uint share, IntPtr sa, uint disp, uint flags, IntPtr tmpl);
    [DllImport("hid.dll")] static extern bool HidD_GetPreparsedData(SafeFileHandle h, out IntPtr data);
    [DllImport("hid.dll")] static extern bool HidD_FreePreparsedData(IntPtr data);
    [DllImport("hid.dll")] static extern int HidP_GetValueCaps(int type, IntPtr caps, ref ushort len, IntPtr pp);

    static void DumpCaps(IntPtr pp, int type, string label, out byte reportId) {
        reportId = 0;
        ushort n = 8; IntPtr buf = Marshal.AllocHGlobal(72 * n);
        int st = HidP_GetValueCaps(type, buf, ref n, pp);
        for (int i = 0; i < n; i++) {
            IntPtr p = IntPtr.Add(buf, 72 * i);
            byte id = Marshal.ReadByte(p, 2);
            Console.WriteLine("{0} cap{1}: usagePage=0x{2:X4} reportId=0x{3:X2} bitSize={4} count={5}",
                label, i, (ushort)Marshal.ReadInt16(p, 0), id, Marshal.ReadInt16(p, 18), Marshal.ReadInt16(p, 20));
            if (i == 0) reportId = id;
        }
        Marshal.FreeHGlobal(buf);
    }
    static string Hex(byte[] b, int n) { return BitConverter.ToString(b, 0, n).Replace("-", " "); }

    static Task<int> pending; static byte[] rbuf;
    static int Listen(FileStream fs, int ms) {
        int got = 0; DateTime end = DateTime.UtcNow.AddMilliseconds(ms);
        while (true) {
            if (pending == null) { rbuf = new byte[64]; pending = fs.ReadAsync(rbuf, 0, rbuf.Length); }
            int left = (int)(end - DateTime.UtcNow).TotalMilliseconds;
            if (left <= 0 || !pending.Wait(left)) break;
            Console.WriteLine("   << " + Hex(rbuf, pending.Result)); got++; pending = null;
        }
        return got;
    }
    public static void Run(string path, string[] frames, int listenMs, int passiveMs, int offset) {
        using (var h = CreateFile(path, 0xC0000000, 3, IntPtr.Zero, 3, 0x40000000, IntPtr.Zero)) {
            if (h.IsInvalid) { Console.WriteLine("open failed: " + Marshal.GetLastWin32Error()); return; }
            IntPtr pp; HidD_GetPreparsedData(h, out pp);
            byte inId, outId; DumpCaps(pp, 0, "input ", out inId); DumpCaps(pp, 1, "output", out outId);
            HidD_FreePreparsedData(pp);
            using (var fs = new FileStream(h, FileAccess.ReadWrite, 33, true)) {
                Console.WriteLine("passive listen {0} ms", passiveMs);
                Listen(fs, passiveMs);
                foreach (string f in frames) {
                    string[] parts = f.Split(new char[] { ' ' }, StringSplitOptions.RemoveEmptyEntries);
                    byte[] rep = new byte[33]; rep[0] = outId;
                    for (int i = 0; i < parts.Length; i++) rep[1 + offset + i] = Convert.ToByte(parts[i], 16);
                    Console.WriteLine(">> " + Hex(rep, 1 + offset + parts.Length));
                    try { fs.Write(rep, 0, rep.Length); fs.Flush(); }
                    catch (Exception e) { Console.WriteLine("   write failed: " + e.Message); continue; }
                    if (Listen(fs, listenMs) == 0) Console.WriteLine("   (no response)");
                }
            }
        }
    }
}
'@
$dev = Get-PnpDevice -PresentOnly | Where-Object { $_.InstanceId -match '^HID\\VID_3542&PID_1004&MI_00' } | Select-Object -First 1
if (-not $dev) { 'device not found'; exit 1 }
$path = '\\?\' + ($dev.InstanceId -replace '\\', '#') + '#{4d1e55b2-f16f-11cf-88cb-001111000030}'
[HidProbe]::Run($path, $Frames, $ListenMs, $PassiveMs, $Offset)
