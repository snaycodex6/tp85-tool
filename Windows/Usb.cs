using System.Runtime.InteropServices;
using System.IO.Pipes;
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

    internal static Issue Unexpected(string stage, Exception error) =>
        new($"USB Windows · {stage} ({error.HResult:X8}). Rebranchez l’imprimante et réessayez.", "usb");

    public static IReadOnlyList<UsbDevice> Devices()
    {
        try { return Enumerate(); }
        catch (Issue) { throw; }
        catch (Exception error) { throw Unexpected("détection", error); }
    }

    private static IReadOnlyList<UsbDevice> Enumerate()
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
    private readonly SafeFileHandle handle;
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
        handle = Open(device.Path);
        try { VerifyOpened(device, Usb.Devices()); }
        catch { handle.Dispose(); throw; }
    }

    private static SafeFileHandle Open(string path)
    {
        // Read/write, shared with the spooler, OPEN_EXISTING, FILE_FLAG_OVERLAPPED.
        var file = CreateFileW(path, 0xc0000000, 3, IntPtr.Zero, 3, 0x40000000, IntPtr.Zero);
        if (!file.IsInvalid) return file;
        int code = Marshal.GetLastWin32Error();
        file.Dispose();
        throw Failure(code);
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern unsafe bool ReadFile(SafeFileHandle file, byte* buffer, int size, out int count, NativeOverlapped* op);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern unsafe bool WriteFile(SafeFileHandle file, byte* buffer, int size, out int count, NativeOverlapped* op);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern unsafe bool GetOverlappedResult(SafeFileHandle file, NativeOverlapped* op, out int count, bool wait);
    [DllImport("kernel32.dll")]
    private static extern unsafe bool CancelIoEx(SafeFileHandle file, NativeOverlapped* op);

    internal static int Completed(bool write, int size, int count, int error, bool cancelled)
    {
        if (cancelled && error == 995) error = 1460;
        if (!write && error is 121 or 1460) return 0;
        if (error != 0) throw Failure(error);
        if (count < 0 || count > size || (write && count != size))
            throw new Issue("Transfert USB incomplet. Vérifiez la connexion.", "usb");
        return count;
    }

    // USBPRINT is a device. Avoid FileStream's file metadata and position queries.
    [System.Runtime.Versioning.SupportedOSPlatform("windows")]
    private static unsafe int Transfer(SafeFileHandle file, byte[] bytes, bool write, int timeout)
    {
        using var signal = new ManualResetEvent(false);
        NativeOverlapped op = new() { EventHandle = signal.SafeWaitHandle.DangerousGetHandle() };
        fixed (byte* buffer = bytes)
        {
            int count;
            bool done = write ? WriteFile(file, buffer, bytes.Length, out count, &op)
                              : ReadFile(file, buffer, bytes.Length, out count, &op);
            int error = done ? 0 : Marshal.GetLastWin32Error();
            bool cancelled = false;
            // For overlapped I/O, obtain the final byte count from the operation
            // even if the driver reported synchronous completion.
            if (done)
                error = GetOverlappedResult(file, &op, out count, false) ? 0 : Marshal.GetLastWin32Error();
            else if (error == 997) // ERROR_IO_PENDING
            {
                // Both the buffer and OVERLAPPED must survive cancellation until
                // the driver completes. A racing successful read still counts.
                cancelled = true;
                try { cancelled = !signal.WaitOne(timeout); }
                finally
                {
                    if (cancelled) CancelIoEx(file, &op);
                    error = GetOverlappedResult(file, &op, out count, true) ? 0 : Marshal.GetLastWin32Error();
                }
            }
            return Completed(write, bytes.Length, count, error, cancelled);
        }
    }

    public void Write(byte[] bytes)
    {
        if (!OperatingSystem.IsWindows()) throw new PlatformNotSupportedException();
        Transfer(handle, bytes, true, 3000);
    }

    public byte[] Read(int milliseconds)
    {
        if (!OperatingSystem.IsWindows()) throw new PlatformNotSupportedException();
        var bytes = new byte[4096];
        return bytes[..Transfer(handle, bytes, false, milliseconds)];
    }

    [System.Runtime.Versioning.SupportedOSPlatform("windows")]
    internal static void CheckTransfers()
    {
        // Exercise the Mac-built binary on Windows using a local duplex pipe only.
        string name = $"TP85-{Guid.NewGuid():N}";
        using var server = new NamedPipeServerStream(name, PipeDirection.InOut, 1, PipeTransmissionMode.Byte,
            PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly, 4096, 4096);
        var connected = server.WaitForConnectionAsync();
        using var client = Open(@"\\.\pipe\" + name);
        connected.GetAwaiter().GetResult();
        Console.Error.WriteLine("Canal local connecté.");
        byte[] buffer = new byte[16];
        if (Transfer(client, buffer, false, 25) != 0) throw new IOException("Expiration attendue.");
        Console.Error.WriteLine("Expiration contrôlée.");
        // Service the peer concurrently. A synchronous server write can wait
        // for its reader indefinitely on a pipe with no buffer space.
        async Task Reply()
        {
            byte[] request = new byte[1];
            await server.ReadExactlyAsync(request);
            if (request[0] != 43) throw new IOException("Requête inattendue.");
            await server.WriteAsync(new byte[] { 42 });
        }
        var reply = Reply();
        Transfer(client, [43], true, 3000);
        if (Transfer(client, buffer, false, 3000) != 1 || buffer[0] != 42) throw new IOException("Réponse inattendue.");
        reply.GetAwaiter().GetResult();
    }

    public void Dispose() => handle.Dispose();
}
