using System;
using System.Linq;
using System.Threading;
using Windows.Devices.Bluetooth;
using Windows.Devices.Bluetooth.Advertisement;
using Windows.Devices.Bluetooth.GenericAttributeProfile;
using Windows.Storage.Streams;

// Connects (no pairing) to the FCFE advertiser, subscribes to the response
// characteristic and sends the GAIA frames given as hex arguments to the command characteristic.
public static class Program {
    static readonly Guid Fcfe = new Guid("0000fcfe-0000-1000-8000-00805f9b34fb");
    static T W<T>(Windows.Foundation.IAsyncOperation<T> op) { while (op.Status == Windows.Foundation.AsyncStatus.Started) Thread.Sleep(20); return op.GetResults(); }
    static byte[] Bytes(IBuffer b) { var r = DataReader.FromBuffer(b); var a = new byte[b.Length]; r.ReadBytes(a); return a; }
    static string Hex(byte[] b) { return BitConverter.ToString(b).Replace("-", " "); }
    public static void Main(string[] args) {
        ulong addr = 0; var found = new ManualResetEvent(false);
        var w = new BluetoothLEAdvertisementWatcher();
        w.ScanningMode = BluetoothLEScanningMode.Active;
        w.Received += (s, a) => { if (addr == 0 && a.Advertisement.ServiceUuids.Contains(Fcfe)) { addr = a.BluetoothAddress; found.Set(); } };
        w.Start(); bool ok = found.WaitOne(20000); w.Stop();
        if (!ok) { Console.WriteLine("no FCFE advertiser seen"); return; }
        var dev = W(BluetoothLEDevice.FromBluetoothAddressAsync(addr));
        var sr = W(dev.GetGattServicesForUuidAsync(Fcfe, BluetoothCacheMode.Uncached));
        if (sr.Status != GattCommunicationStatus.Success || sr.Services.Count == 0) { Console.WriteLine("service: " + sr.Status); return; }
        var svc = sr.Services[0];
        var chars = W(svc.GetCharacteristicsAsync(BluetoothCacheMode.Uncached)).Characteristics;
        GattCharacteristic cmd = null, rsp = null;
        foreach (var c in chars) { string u = c.Uuid.ToString(); if (u.StartsWith("6333133b")) cmd = c; if (u.StartsWith("6333133c")) rsp = c; }
        rsp.ValueChanged += (s, a) => Console.WriteLine("   << " + Hex(Bytes(a.CharacteristicValue)));
        var st = W(rsp.WriteClientCharacteristicConfigurationDescriptorAsync(GattClientCharacteristicConfigurationDescriptorValue.Notify));
        Console.WriteLine("subscribe: " + st);
        foreach (string f in args) {
            byte[] b = f.Split(new char[] { ' ' }, StringSplitOptions.RemoveEmptyEntries).Select(x => Convert.ToByte(x, 16)).ToArray();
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
