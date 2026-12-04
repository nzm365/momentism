using System;
using System.Linq;
using System.Threading;
using Windows.Devices.Bluetooth;
using Windows.Devices.Bluetooth.Advertisement;
using Windows.Devices.Bluetooth.GenericAttributeProfile;

// Finds the first advertiser exposing service 0xFCFE, connects without pairing,
// and lists its GATT services and characteristics. Reads/writes nothing.
public static class Program {
    static readonly Guid Fcfe = new Guid("0000fcfe-0000-1000-8000-00805f9b34fb");
    static T W<T>(Windows.Foundation.IAsyncOperation<T> op) { while (op.Status == Windows.Foundation.AsyncStatus.Started) Thread.Sleep(50); return op.GetResults(); }
    public static void Main(string[] args) {
        ulong addr = 0; string name = ""; var found = new ManualResetEvent(false);
        var w = new BluetoothLEAdvertisementWatcher();
        w.ScanningMode = BluetoothLEScanningMode.Active;
        w.Received += (s, a) => {
            if (addr == 0 && a.Advertisement.ServiceUuids.Contains(Fcfe)) {
                addr = a.BluetoothAddress; name = a.Advertisement.LocalName; found.Set();
            }
        };
        w.Start();
        bool ok = found.WaitOne(20000);
        w.Stop();
        if (!ok) { Console.WriteLine("no FCFE advertiser seen in 20 s"); return; }
        Console.WriteLine("target {0:X12} name=\"{1}\"", addr, name);

        var dev = W(BluetoothLEDevice.FromBluetoothAddressAsync(addr));
        if (dev == null) { Console.WriteLine("FromBluetoothAddressAsync returned null"); return; }
        Console.WriteLine("device name=\"{0}\" paired={1} status={2}", dev.Name, dev.DeviceInformation.Pairing.IsPaired, dev.ConnectionStatus);
        var sr = W(dev.GetGattServicesAsync(BluetoothCacheMode.Uncached));
        Console.WriteLine("services: status={0} count={1} status-after={2}", sr.Status, sr.Services.Count, dev.ConnectionStatus);
        foreach (var svc in sr.Services) {
            Console.WriteLine("service {0}", svc.Uuid);
            try {
                var cr = W(svc.GetCharacteristicsAsync(BluetoothCacheMode.Uncached));
                if (cr.Status != GattCommunicationStatus.Success) { Console.WriteLine("   characteristics: {0} (protocolError={1})", cr.Status, cr.ProtocolError); continue; }
                foreach (var c in cr.Characteristics)
                    Console.WriteLine("   char {0} props={1} protection={2}", c.Uuid, c.CharacteristicProperties, c.ProtectionLevel);
            } catch (Exception e) { Console.WriteLine("   error: " + (e.InnerException ?? e).Message); }
        }
        foreach (var svc in sr.Services) svc.Dispose();
        dev.Dispose();
        Console.WriteLine("disconnected");
    }
}
