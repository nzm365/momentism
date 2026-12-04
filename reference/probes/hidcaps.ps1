Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
public static class HidInfo {
    [StructLayout(LayoutKind.Sequential)]
    public struct HIDP_CAPS {
        public ushort Usage, UsagePage, InputReportByteLength, OutputReportByteLength, FeatureReportByteLength;
        [MarshalAs(UnmanagedType.ByValArray, SizeConst = 17)] public ushort[] Reserved;
        public ushort NumberLinkCollectionNodes, NumberInputButtonCaps, NumberInputValueCaps, NumberInputDataIndices,
                      NumberOutputButtonCaps, NumberOutputValueCaps, NumberOutputDataIndices,
                      NumberFeatureButtonCaps, NumberFeatureValueCaps, NumberFeatureDataIndices;
    }
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern SafeFileHandle CreateFile(string name, uint access, uint share, IntPtr sa, uint disp, uint flags, IntPtr tmpl);
    [DllImport("hid.dll")] static extern bool HidD_GetPreparsedData(SafeFileHandle h, out IntPtr data);
    [DllImport("hid.dll")] static extern bool HidD_FreePreparsedData(IntPtr data);
    [DllImport("hid.dll")] static extern int HidP_GetCaps(IntPtr data, out HIDP_CAPS caps);
    [DllImport("hid.dll", CharSet = CharSet.Unicode)] static extern bool HidD_GetProductString(SafeFileHandle h, System.Text.StringBuilder b, int len);
    public static string Describe(string path) {
        using (var h = CreateFile(path, 0, 3, IntPtr.Zero, 3, 0, IntPtr.Zero)) {
            if (h.IsInvalid) return "open failed: " + Marshal.GetLastWin32Error();
            IntPtr pp; if (!HidD_GetPreparsedData(h, out pp)) return "no preparsed data";
            HIDP_CAPS c; HidP_GetCaps(pp, out c); HidD_FreePreparsedData(pp);
            var sb = new System.Text.StringBuilder(256); HidD_GetProductString(h, sb, 256);
            return String.Format("product='{0}' usagePage=0x{1:X4} usage=0x{2:X4} inLen={3} outLen={4} featLen={5} inVal={6} outVal={7} featVal={8} inBtn={9} outBtn={10} featBtn={11}",
                sb, c.UsagePage, c.Usage, c.InputReportByteLength, c.OutputReportByteLength, c.FeatureReportByteLength,
                c.NumberInputValueCaps, c.NumberOutputValueCaps, c.NumberFeatureValueCaps,
                c.NumberInputButtonCaps, c.NumberOutputButtonCaps, c.NumberFeatureButtonCaps);
        }
    }
}
'@
Get-PnpDevice -PresentOnly | Where-Object { $_.InstanceId -match '^HID\\VID_3542' } | ForEach-Object {
    $path = '\\?\' + ($_.InstanceId -replace '\\', '#') + '#{4d1e55b2-f16f-11cf-88cb-001111000030}'
    $_.InstanceId
    '  ' + [HidInfo]::Describe($path)
}
