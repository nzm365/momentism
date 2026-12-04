using System;
using System.Linq;
using System.Threading;
using Windows.Devices.Bluetooth;
using Windows.Devices.Bluetooth.Advertisement;
using Windows.Devices.Bluetooth.GenericAttributeProfile;
using Windows.Devices.Enumeration;
using Windows.Storage.Streams;

// Repeatedly looks for the headphone's BLE advertisement and tries to pair, for up to N seconds.
// On success, subscribes to the response characteristic and sends read-only GAIA queries.
public static class Program {
    static readonly Guid Fcfe = new Guid("0000fcfe-0000-1000-8000-00805f9b34fb");
    static T W<T>(Windows.Foundation.IAsyncOperation<T> op) { while (op.Status == Windows.Foundation.AsyncStatus.Started) Thread.Sleep(20); return op.GetResults(); }
    static byte[] Bytes(IBuffer b) { var r = DataReader.FromBuffer(b); var a = new byte[b.Length]; r.ReadBytes(a); return a; }
    static string Hex(byte[] b) { return BitConverter.ToString(b).Replace("-", " "); }

    static ulong Find(int ms) {
        ulong addr = 0; var found = new ManualResetEvent(false);
        var w = new BluetoothLEAdvertisementWatcher();
        w.ScanningMode = BluetoothLEScanningMode.Active;
        w.Received += (s, a) => {
            string n = a.Advertisement.LocalName ?? "";
            if (addr == 0 && (a.Advertisement.ServiceUuids.Contains(Fcfe) || n.Contains("My Headphones") || n.ToUpper().Contains("MOMENTUM"))) { addr = a.BluetoothAddress; found.Set(); }
        };
        w.Start(); found.WaitOne(ms); w.Stop();
        return addr;
    }

    public static void Main(string[] args) {
        int seconds = args.Length > 0 ? int.Parse(args[0]) : 180;
        DateTime end = DateTime.UtcNow.AddSeconds(seconds);
        BluetoothLEDevice dev = null; int attempt = 0;
        while (DateTime.UtcNow < end) {
            ulong addr = Find(8000);
            if (addr == 0) { Console.WriteLine("{0:HH:mm:ss} not advertising", DateTime.Now); continue; }
            dev = W(BluetoothLEDevice.FromBluetoothAddressAsync(addr));
            if (dev == null) continue;
            if (dev.DeviceInformation.Pairing.IsPaired) { Console.WriteLine("already paired"); break; }
            var cp = dev.DeviceInformation.Pairing.Custom;
            cp.PairingRequested += (s, a) => { Console.WriteLine("   pairing requested: kind={0} pin={1}", a.PairingKind, a.Pin); a.Accept(); };
            var pr = W(cp.PairAsync(DevicePairingKinds.ConfirmOnly | DevicePairingKinds.ConfirmPinMatch, DevicePairingProtectionLevel.Default));
            Console.WriteLine("{0:HH:mm:ss} attempt {1} addr={2:X12}: {3} protection={4}", DateTime.Now, ++attempt, addr, pr.Status, pr.ProtectionLevelUsed);
            if (pr.Status == DevicePairingResultStatus.Paired || pr.Status == DevicePairingResultStatus.AlreadyPaired) break;
            dev.Dispose(); dev = null;
            Thread.Sleep(3000);
        }
        if (dev == null) { Console.WriteLine("gave up: not paired"); return; }
        Thread.Sleep(2000);
        var sr = W(dev.GetGattServicesForUuidAsync(Fcfe, BluetoothCacheMode.Uncached));
        if (sr.Status != GattCommunicationStatus.Success || sr.Services.Count == 0) { Console.WriteLine("service: " + sr.Status); return; }
        var svc = sr.Services[0];
        var chars = W(svc.GetCharacteristicsAsync(BluetoothCacheMode.Uncached)).Characteristics;
        GattCharacteristic cmd = null, rsp = null;
        foreach (var c in chars) { string u = c.Uuid.ToString(); if (u.StartsWith("6333133b")) cmd = c; if (u.StartsWith("6333133c")) rsp = c; }
        rsp.ValueChanged += (s, a) => Console.WriteLine("   << " + Hex(Bytes(a.CharacteristicValue)));
        Console.WriteLine("subscribe: " + W(rsp.WriteClientCharacteristicConfigurationDescriptorAsync(GattClientCharacteristicConfigurationDescriptorValue.Notify)));
        foreach (string f in new string[] { "04 95 06 03", "04 95 08 00", "04 95 1A 01", "04 95 12 01" }) {
            byte[] b = f.Split(' ').Select(x => Convert.ToByte(x, 16)).ToArray();
            var dw = new DataWriter(); dw.WriteBytes(b);
            Console.WriteLine(">> " + Hex(b));
            try { var ws = W(cmd.WriteValueWithResultAsync(dw.DetachBuffer(), GattWriteOption.WriteWithResponse)); Console.WriteLine("   write: {0} err={1}", ws.Status, ws.ProtocolError); }
            catch (Exception e) { Console.WriteLine("   write failed: " + (e.InnerException ?? e).Message.Trim()); }
            Thread.Sleep(1200);
        }
        svc.Dispose(); dev.Dispose();
        Console.WriteLine("disconnected");
    }
}
