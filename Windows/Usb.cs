using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using Microsoft.Win32.SafeHandles;

namespace TP85;

// Enumerate only active Windows USB printer interfaces. Never open a generic USB
// device or a print queue during detection, and never take a path from WebView2.
internal static class Usb
{
    private static readonly Guid UsbPrint = new("28d78fad-5a12-11d1-ae5b-0000f803a8c2");
    private static readonly Property BusDescription = new("540b947e-8b40-45bc-a8a2-6a0b894cbda2", 4);
    private static readonly Property Arrival = new("83da6326-97a6-4088-9453-a1923f573b29", 102);

    [StructLayout(LayoutKind.Sequential)]
    private readonly struct Property(string guid, uint key)
    {
        public readonly Guid Guid = new(guid);
        public readonly uint Key = key;
    }

    // SP_DEVINFO_DATA and SP_DEVICE_INTERFACE_DATA use the same field layout.
    [StructLayout(LayoutKind.Sequential)]
    private struct DeviceData
    {
        public uint Size;
        public Guid Class;
        public uint Value;
        public IntPtr Reserved;
        public static DeviceData Empty => new() { Size = (uint)Marshal.SizeOf<DeviceData>() };
    }

    [DllImport("setupapi.dll", SetLastError = true)]
    private static extern IntPtr SetupDiGetClassDevsW(in Guid guid, IntPtr enumerator, IntPtr parent, uint flags);
    [DllImport("setupapi.dll", SetLastError = true)]
    private static extern bool SetupDiEnumDeviceInterfaces(IntPtr set, IntPtr device, in Guid guid, uint index, ref DeviceData entry);
    [DllImport("setupapi.dll", SetLastError = true)]
    private static extern bool SetupDiGetDeviceInterfaceDetailW(IntPtr set, ref DeviceData entry, [In, Out] byte[]? detail,
        uint size, out uint needed, ref DeviceData device);
    [DllImport("setupapi.dll")]
    private static extern bool SetupDiDestroyDeviceInfoList(IntPtr set);
    [DllImport("cfgmgr32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern uint CM_Get_Device_IDW(uint device, StringBuilder id, uint length, uint flags);
    [DllImport("cfgmgr32.dll", ExactSpelling = true)]
    private static extern uint CM_Get_DevNode_PropertyW(uint device, in Property key, out uint type, [Out] byte[] data, ref uint length, uint flags);
    [DllImport("cfgmgr32.dll")]
    private static extern uint CM_Get_Parent(out uint parent, uint device, uint flags);

    private static byte[] PropertyBytes(uint device, in Property key, out uint type)
    {
        byte[] bytes = new byte[2048];
        uint size = (uint)bytes.Length;
        return CM_Get_DevNode_PropertyW(device, key, out type, bytes, ref size, 0) == 0 ? bytes[..(int)size] : [];
    }

    private static UsbDevice? Identify(uint device, string path)
    {
        string model = "";
        for (int level = 0; level < 3; level++)
        {
            var id = new StringBuilder(512);
            if (CM_Get_Device_IDW(device, id, (uint)id.Capacity, 0) != 0) return null;
            var instance = id.ToString();
            string reported = Encoding.Unicode.GetString(PropertyBytes(device, BusDescription, out _)).TrimEnd('\0').Trim();
            if (reported != "") model = reported;
            var match = Regex.Match(instance, @"^USB\\VID_([0-9A-F]{4})&PID_([0-9A-F]{4})(?:&[^\\]+)?\\(.+)$",
                                    RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);
            if (match.Success)
            {
                string pair = $"{match.Groups[1].Value}:{match.Groups[2].Value}".ToLowerInvariant();
                string normalized = new(model.ToUpperInvariant().Where(char.IsAsciiLetterOrDigit).ToArray());
                if (pair != "20d1:7009" && !normalized.Contains("TP85") && !normalized.Contains("TP90")) return null;
                string serial = match.Groups[3].Value;
                if (serial.Contains('&')) serial = ""; // Windows-generated port identifier.
                var arrival = PropertyBytes(device, Arrival, out uint type);
                string session = Session(type, arrival);
                return new UsbDevice($"{pair}@{instance}", pair, model == "" ? "TP85 / TP90" : model, serial, session, path);
            }
            if (CM_Get_Parent(out uint parent, device, 0) != 0) return null;
            device = parent;
        }
        return null;
    }

    // DEVINST identifies a node, not an attachment. An empty session keeps
    // manual operations available but disables sharing the computer's Wi-Fi.
    internal static string Session(uint type, byte[] arrival)
    {
        const uint fileTime = 0x10; // DEVPROP_TYPE_FILETIME
        if (type != fileTime || arrival.Length != sizeof(long)) return "";
        long timestamp = BitConverter.ToInt64(arrival);
        return timestamp > 0 && timestamp <= DateTime.MaxValue.ToFileTimeUtc() ? timestamp.ToString() : "";
    }

    internal static string ReadPath(Func<byte[]?, (bool Success, int Error, uint Size)> query)
    {
        var probe = query(null);
        static Issue DetectionFailed() => new("Impossible de lire le chemin de l’imprimante USB. Réessayez.", "usb");
        const int insufficientBuffer = 122;
        if (probe.Success || probe.Error != insufficientBuffer || probe.Size is < 8 or > 65536 || probe.Size % 2 != 0)
            throw DetectionFailed();
        byte[] detail = new byte[probe.Size];
        // SP_DEVICE_INTERFACE_DETAIL_DATA_W has cbSize 8 on x64, DevicePath at offset 4.
        BitConverter.GetBytes(8).CopyTo(detail, 0);
        var result = query(detail);
        if (!result.Success || result.Size != probe.Size) throw DetectionFailed();
        string path = Encoding.Unicode.GetString(detail, 4, detail.Length - 4).TrimEnd('\0');
        if (path.Length == 0 || path.Contains('\0')) throw DetectionFailed();
        return path;
    }

    public static IReadOnlyList<UsbDevice> Devices()
    {
        const uint PresentAndInterface = 0x02 | 0x10;
        var set = SetupDiGetClassDevsW(UsbPrint, IntPtr.Zero, IntPtr.Zero, PresentAndInterface);
        if (set == new IntPtr(-1)) throw new Issue("Impossible de consulter les imprimantes USB de Windows.", "usb");
        try
        {
            List<UsbDevice> result = [];
            for (uint index = 0; ; index++)
            {
                var entry = DeviceData.Empty;
                if (!SetupDiEnumDeviceInterfaces(set, IntPtr.Zero, UsbPrint, index, ref entry))
                {
                    if (Marshal.GetLastWin32Error() == 259) break; // ERROR_NO_MORE_ITEMS
                    throw new Issue("Détection USB interrompue. Réessayez.", "usb");
                }
                var device = DeviceData.Empty;
                string path = ReadPath(detail =>
                {
                    bool ok = SetupDiGetDeviceInterfaceDetailW(set, ref entry, detail, (uint)(detail?.Length ?? 0), out uint size, ref device);
                    return (ok, Marshal.GetLastWin32Error(), size);
                });
                if (Identify(device.Value, path) is { } printer) result.Add(printer);
            }
            return result.OrderBy(p => p.Id, StringComparer.Ordinal).ToList();
        }
        finally { SetupDiDestroyDeviceInfoList(set); }
    }
}

internal sealed class UsbTransport : ITransport
{
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, ExactSpelling = true, SetLastError = true)]
    private static extern SafeFileHandle CreateFileW(string path, uint access, uint share, IntPtr security,
                                                      uint creation, uint flags, IntPtr template);
    private readonly FileStream stream;
    public string Description { get; }

    internal static Issue Failure(int code) => code switch
    {
        5 => new Issue("Accès USB refusé. Vérifiez le pilote d’impression USB et fermez les autres utilitaires.", "access"),
        32 or 33 or 170 => new Issue("L’imprimante est occupée. Terminez les impressions et fermez les autres utilitaires.", "busy"),
        2 or 3 or 433 or 1167 => new Issue("L’imprimante est débranchée. Vérifiez le câble USB.", "absent"),
        121 or 1460 => new Issue("L’imprimante USB n’a pas répondu à temps.", "timeout"),
        _ => new Issue($"Erreur USB Windows {code}. Vérifiez la liaison bidirectionnelle et le pilote d’impression.", "usb")
    };

    internal static void VerifyOpened(UsbDevice device, IReadOnlyList<UsbDevice> current)
    {
        var selected = UsbDevice.Select(current, device.Id, device.Session);
        if (selected.Session != device.Session || !string.Equals(selected.Path, device.Path, StringComparison.OrdinalIgnoreCase))
            throw new Issue("L’interface USB a changé. Relisez son état.", "changed");
    }

    public UsbTransport(UsbDevice device)
    {
        Description = $"USB · {device.Name}";
        // Read/write, shared with the spooler, OPEN_EXISTING, FILE_FLAG_OVERLAPPED.
        var handle = CreateFileW(device.Path, 0xc0000000, 3, IntPtr.Zero, 3, 0x40000000, IntPtr.Zero);
        if (handle.IsInvalid)
        {
            int code = Marshal.GetLastWin32Error();
            handle.Dispose();
            throw Failure(code);
        }
        try
        {
            // Catch a disconnect/reconnect race before the first command.
            VerifyOpened(device, Usb.Devices());
            stream = new FileStream(handle, FileAccess.ReadWrite, bufferSize: 1, isAsync: true);
        }
        catch { handle.Dispose(); throw; }
    }

    public void Write(byte[] bytes)
    {
        using var limit = new CancellationTokenSource(3000);
        try { stream.WriteAsync(bytes.AsMemory(), limit.Token).GetAwaiter().GetResult(); }
        catch (OperationCanceledException) { throw Failure(1460); }
        catch (IOException e) { throw Failure(e.HResult & 0xffff); }
    }

    public byte[] Read(int milliseconds)
    {
        using var limit = new CancellationTokenSource(milliseconds);
        var bytes = new byte[4096];
        try
        {
            int read = stream.ReadAsync(bytes.AsMemory(), limit.Token).GetAwaiter().GetResult();
            return bytes[..read];
        }
        catch (OperationCanceledException) { return []; }
        catch (IOException e) when ((e.HResult & 0xffff) is 121 or 1460) { return []; }
        catch (IOException e) { throw Failure(e.HResult & 0xffff); }
    }

    public void Dispose() => stream.Dispose();
}
