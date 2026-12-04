using System;
using System.Linq;
using System.Threading;
using Windows.Devices.Bluetooth;
using Windows.Devices.Bluetooth.Rfcomm;
using Windows.Devices.Enumeration;
using Windows.Networking.Sockets;
using Windows.Storage.Streams;

// Lists the RFCOMM services of the paired headphone. If hex frames are given as arguments,
// opens the GAIA service (never any other channel) and sends them, printing replies.
public static class Program {
    static readonly Guid Gaia = new Guid("a2129ff3-081b-4c45-8afe-469d9c4842ec");
    static T W<T>(Windows.Foundation.IAsyncOperation<T> op) { while (op.Status == Windows.Foundation.AsyncStatus.Started) Thread.Sleep(20); return op.GetResults(); }
    static void WA(Windows.Foundation.IAsyncAction op) { while (op.Status == Windows.Foundation.AsyncStatus.Started) Thread.Sleep(20); op.GetResults(); }
    static string Hex(byte[] b) { return BitConverter.ToString(b).Replace("-", " "); }
    public static void Main(string[] args) {
        var list = W(DeviceInformation.FindAllAsync(BluetoothDevice.GetDeviceSelectorFromPairingState(true)));
        BluetoothDevice dev = null;
        foreach (var di in list) if (di.Name.Contains("My Headphones") || di.Name.ToUpper().Contains("MOMENTUM")) dev = W(BluetoothDevice.FromIdAsync(di.Id));
        if (dev == null) { Console.WriteLine("no paired classic device"); return; }
        Console.WriteLine("classic device \"{0}\" status={1}", dev.Name, dev.ConnectionStatus);
        var sr = W(dev.GetRfcommServicesAsync(BluetoothCacheMode.Uncached));
        Console.WriteLine("rfcomm services: error={0} count={1}", sr.Error, sr.Services.Count);
        RfcommDeviceService gaia = null;
        foreach (var s in sr.Services) {
            Console.WriteLine("   {0}  channel={1}", s.ServiceId.Uuid, s.ConnectionServiceName.Split('#').Last());
            if (s.ServiceId.Uuid == Gaia) gaia = s;
        }
        if (args.Length == 0) return;
        if (gaia == null) { Console.WriteLine("GAIA service not found"); return; }
        var sock = new StreamSocket();
        try { WA(sock.ConnectAsync(gaia.ConnectionHostName, gaia.ConnectionServiceName, SocketProtectionLevel.BluetoothEncryptionAllowNullAuthentication)); }
        catch (Exception e) { Console.WriteLine("connect failed: " + e.Message.Trim()); return; }
        Console.WriteLine("connected to GAIA channel");
        var reader = new DataReader(sock.InputStream); reader.InputStreamOptions = InputStreamOptions.Partial;
        var writer = new DataWriter(sock.OutputStream);
        var stop = false;
        var t = new Thread(() => {
            try { while (!stop) { uint n = W(reader.LoadAsync(512)); if (n == 0) break; var b = new byte[n]; reader.ReadBytes(b); Console.WriteLine("   << " + Hex(b)); } }
            catch (Exception) { }
        });
        t.IsBackground = true; t.Start();
        foreach (string f in args) {
            byte[] b = f.Split(new char[] { ' ' }, StringSplitOptions.RemoveEmptyEntries).Select(x => Convert.ToByte(x, 16)).ToArray();
            Console.WriteLine(">> " + Hex(b));
            writer.WriteBytes(b); W(writer.StoreAsync());
            Thread.Sleep(1000);
        }
        stop = true; sock.Dispose();
        Console.WriteLine("closed");
    }
}
