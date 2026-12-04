using System;
using System.Linq;
using System.Threading;
using Windows.Devices.Bluetooth;
using Windows.Devices.Bluetooth.Advertisement;
using Windows.Devices.Bluetooth.GenericAttributeProfile;
using Windows.Storage.Streams;

// Finds the first advertiser exposing service 0xFCFE, connects without pairing,
// lists GATT services/characteristics and reads the readable ones. Writes nothing.
public static class Program {
    static readonly Guid Fcfe = new Guid("0000fcfe-0000-1000-8000-00805f9b34fb");
    static T W<T>(Windows.Foundation.IAsyncOperation<T> op) { while (op.Status == Windows.Foundation.AsyncStatus.Started) Thread.Sleep(50); return op.GetResults(); }
    public static void Main(string[] args) {
        var ad = W(BluetoothAdapter.GetDefaultAsync()); Console.WriteLine("adapter: le={0} central={1} secureConn={2} classicSecureConn={3}", ad.IsLowEnergySupported, ad.IsCentralRoleSupported, ad.AreLowEnergySecureConnectionsSupported, ad.AreClassicSecureConnectionsSupported);
        ulong addr = 0; var found = new ManualResetEvent(false);
        var w = new BluetoothLEAdvertisementWatcher();
        w.ScanningMode = BluetoothLEScanningMode.Active;
        w.Received += (s, a) => { if (addr == 0 && a.Advertisement.ServiceUuids.Contains(Fcfe)) { addr = a.BluetoothAddress; found.Set(); } };
        w.Start();
        bool ok = found.WaitOne(20000);
        w.Stop();
        if (!ok) { Console.WriteLine("no FCFE advertiser seen in 20 s"); return; }

        var dev = W(BluetoothLEDevice.FromBluetoothAddressAsync(addr));
        if (dev == null) { Console.WriteLine("device null"); return; }
        Console.WriteLine("device {0:X12} name=\"{1}\" paired={2}", addr, dev.Name, dev.DeviceInformation.Pairing.IsPaired);
        if (!dev.DeviceInformation.Pairing.IsPaired) {
            var cp = dev.DeviceInformation.Pairing.Custom;
            cp.PairingRequested += (s, a) => { Console.WriteLine("pairing requested: kind={0} pin={1}", a.PairingKind, a.Pin); a.Accept(); };
            var pr = W(cp.PairAsync(Windows.Devices.Enumeration.DevicePairingKinds.ConfirmOnly | Windows.Devices.Enumeration.DevicePairingKinds.ConfirmPinMatch | Windows.Devices.Enumeration.DevicePairingKinds.DisplayPin | Windows.Devices.Enumeration.DevicePairingKinds.ProvidePin,
                                    Windows.Devices.Enumeration.DevicePairingProtectionLevel.Default));
            Console.WriteLine("pair result: status={0} protection={1}", pr.Status, pr.ProtectionLevelUsed);
            Thread.Sleep(2000);
        }
        var sr = W(dev.GetGattServicesAsync(BluetoothCacheMode.Uncached));
        Console.WriteLine("services: status={0} count={1}", sr.Status, sr.Services.Count);
        foreach (var svc in sr.Services) {
            string su = svc.Uuid.ToString();
            if (su.StartsWith("00001801") || su.StartsWith("0000fe2c")) continue;
            Console.WriteLine("service {0}", su);
            try {
                var cr = W(svc.GetCharacteristicsAsync(BluetoothCacheMode.Uncached));
                if (cr.Status != GattCommunicationStatus.Success) { Console.WriteLine("   characteristics: {0}", cr.Status); continue; }
                foreach (var c in cr.Characteristics) {
                    string val = "";
                    if ((c.CharacteristicProperties & GattCharacteristicProperties.Read) != 0) {
                        try {
                            var rr = W(c.ReadValueAsync(BluetoothCacheMode.Uncached));
                            if (rr.Status == GattCommunicationStatus.Success) {
                                var rd = DataReader.FromBuffer(rr.Value); var b = new byte[rr.Value.Length]; rd.ReadBytes(b);
                                val = " = " + BitConverter.ToString(b) + "  \"" + new string(b.Select(x => x >= 32 && x < 127 ? (char)x : '.').ToArray()) + "\"";
                            } else val = " = <" + rr.Status + " err=" + rr.ProtocolError + ">";
                        } catch (Exception e) { val = " = <" + (e.InnerException ?? e).Message.Trim() + ">"; }
                    }
                    Console.WriteLine("   char {0} props={1}{2}", c.Uuid.ToString().Substring(0, 8), c.CharacteristicProperties, val);
                }
            } catch (Exception e) { Console.WriteLine("   error: " + (e.InnerException ?? e).Message); }
        }
        foreach (var svc in sr.Services) svc.Dispose();
        dev.Dispose();
        Console.WriteLine("disconnected");
    }
}
