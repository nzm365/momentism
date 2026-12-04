using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading;
using Windows.Devices.Bluetooth.Advertisement;
using Windows.Storage.Streams;
public static class BleScan {
    class Dev { public string Name = ""; public int Rssi = -999; public HashSet<string> Info = new HashSet<string>(); public HashSet<string> Types = new HashSet<string>(); }
    static byte[] Bytes(IBuffer b) { var r = DataReader.FromBuffer(b); var a = new byte[b.Length]; r.ReadBytes(a); return a; }
    public static void Run(int seconds) {
        var seen = new Dictionary<ulong, Dev>();
        var w = new BluetoothLEAdvertisementWatcher();
        w.ScanningMode = BluetoothLEScanningMode.Active;
        w.Received += (s, a) => {
            lock (seen) {
                Dev d; if (!seen.TryGetValue(a.BluetoothAddress, out d)) { d = new Dev(); seen[a.BluetoothAddress] = d; }
                if (!String.IsNullOrEmpty(a.Advertisement.LocalName)) d.Name = a.Advertisement.LocalName;
                if (a.RawSignalStrengthInDBm > d.Rssi) d.Rssi = a.RawSignalStrengthInDBm;
                d.Types.Add(a.AdvertisementType.ToString());
                foreach (var u in a.Advertisement.ServiceUuids) d.Info.Add("uuid:" + u);
                foreach (var m in a.Advertisement.ManufacturerData) d.Info.Add(String.Format("mfg:0x{0:X4}:{1}", m.CompanyId, BitConverter.ToString(Bytes(m.Data))));
                foreach (var sec in a.Advertisement.DataSections)
                    if (sec.DataType == 0x16 || sec.DataType == 0x20 || sec.DataType == 0x21)
                        d.Info.Add(String.Format("svcdata{0:X2}:{1}", sec.DataType, BitConverter.ToString(Bytes(sec.Data))));
            }
        };
        w.Stopped += (s, a) => Console.WriteLine("watcher stopped: " + a.Error);
        w.Start();
        Thread.Sleep(seconds * 1000);
        Console.WriteLine("status before stop: " + w.Status);
        w.Stop();
        lock (seen) {
            Console.WriteLine("devices seen: " + seen.Count);
            foreach (var kv in seen.OrderByDescending(k => k.Value.Rssi))
                Console.WriteLine("{0:X12} rssi={1,4} name=\"{2}\" types={3} {4}", kv.Key, kv.Value.Rssi, kv.Value.Name,
                    String.Join(",", kv.Value.Types.OrderBy(x => x)), String.Join(" ", kv.Value.Info.OrderBy(x => x)));
        }
    }
}
public static class Program { public static void Main(string[] a) { BleScan.Run(a.Length > 0 ? int.Parse(a[0]) : 20); } }
