using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Xml;
using System.Xml.Linq;

namespace TP85;

// Native Wi-Fi, called only by the foreground local window, never by --request.
internal static class WindowsWifi
{
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct Adapter
    {
        public Guid Id;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)] public string Description;
        public int State;
    }

    // WLAN_CONNECTION_ATTRIBUTES with association and security fields inlined.
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct Connection
    {
        public int State, Mode;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)] public string Profile;
        public uint Length;
        [MarshalAs(UnmanagedType.ByValArray, SizeConst = 32)] public byte[] Ssid;
        public int BssType;
        [MarshalAs(UnmanagedType.ByValArray, SizeConst = 6)] public byte[] Bssid;
        public int Phy, Index, Quality, RxRate, TxRate;
        public int Secure, OneX, Authentication, Cipher;
    }

    // WLAN_AVAILABLE_NETWORK. Ignore profile names and adapter identifiers
    // when building the list for manual entry.
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    internal struct AvailableNetwork
    {
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)] public string Profile;
        public uint Length;
        [MarshalAs(UnmanagedType.ByValArray, SizeConst = 32)] public byte[] Ssid;
        public int BssType, BssidCount, Connectable, Reason, PhyCount;
        [MarshalAs(UnmanagedType.ByValArray, SizeConst = 8)] public int[] PhyTypes;
        public int MorePhyTypes, Quality, Secure, Authentication, Cipher, Flags, Reserved;
    }

    // WLAN_BSS_ENTRY (360 bytes on x64). Never expose Bssid to the page.
    [StructLayout(LayoutKind.Sequential)]
    internal struct BssEntry
    {
        public uint SsidLength;
        [MarshalAs(UnmanagedType.ByValArray, SizeConst = 32)] public byte[] Ssid;
        public uint PhyId;
        [MarshalAs(UnmanagedType.ByValArray, SizeConst = 6)] public byte[] Bssid;
        public int BssType, PhyType, Rssi;
        public uint LinkQuality;
        public byte InRegDomain;
        public ushort BeaconPeriod;
        public ulong Timestamp, HostTimestamp;
        public ushort CapabilityInformation;
        public uint ChannelCenterFrequency, RateSetLength;
        [MarshalAs(UnmanagedType.ByValArray, SizeConst = 126)] public ushort[] RateSet;
        public uint IeOffset, IeSize;
    }

    internal sealed record RadioSample(byte[] Ssid, int? Rssi, int? Quality, int? Channel, string Band);

    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    [DllImport("wlanapi.dll")] private static extern uint WlanGetNetworkBssList(nint handle, in Guid adapter,
        nint ssid, int bssType, bool securityEnabled, nint reserved, out nint list);
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    [DllImport("wlanapi.dll")] private static extern uint WlanOpenHandle(uint version, nint reserved, out uint negotiated, out nint handle);
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    [DllImport("wlanapi.dll")] private static extern uint WlanCloseHandle(nint handle, nint reserved);
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    [DllImport("wlanapi.dll")] private static extern void WlanFreeMemory(nint address);
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    [DllImport("wlanapi.dll")] private static extern uint WlanEnumInterfaces(nint handle, nint reserved, out nint list);
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    [DllImport("wlanapi.dll")] private static extern uint WlanGetAvailableNetworkList(nint handle, in Guid adapter,
        uint flags, nint reserved, out nint list);
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    [DllImport("wlanapi.dll")] private static extern uint WlanQueryInterface(nint handle, in Guid adapter,
        int opcode, nint reserved, out uint length, out nint data, nint type);
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    [DllImport("wlanapi.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern uint WlanGetProfile(nint handle, in Guid adapter, string profile, nint reserved,
        out nint xml, ref uint flags, nint access);
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    [DllImport("kernel32.dll", ExactSpelling = true)] private static extern int lstrlenW(nint data);

    private static void Check(uint status)
    {
        if (status == 5)
            throw new Issue("Accès Wi-Fi refusé. Vérifiez les autorisations de localisation dans les paramètres de confidentialité Windows.", "computer_wifi");
        if (status != 0) throw new Issue("Le service Wi-Fi de Windows est indisponible.", "computer_wifi");
    }

    // WLAN_CONNECTION_MODE profile (0) and auto (4) both use persistent profiles.
    internal static string PersistentProfile(int mode, string profile) => mode is 0 or 4 ? profile : "";

    private static List<T> Entries<T>(nint list, int countOffset = 0) where T : struct
    {
        if (list == 0) return [];
        try
        {
            int count = Marshal.ReadInt32(list, countOffset);
            if (count < 0 || count > 4096) return [];
            List<T> result = [];
            for (int i = 0; i < count; i++)
                result.Add(Marshal.PtrToStructure<T>(list + 8 + checked(i * Marshal.SizeOf<T>())));
            return result;
        }
        finally { WlanFreeMemory(list); }
    }

    internal static (string Band, int? Channel) FrequencyInfo(uint frequencyKHz)
    {
        if (frequencyKHz is >= 2412000 and <= 2472000) return ("2.4", (int)((frequencyKHz - 2407000) / 5000));
        if (frequencyKHz == 2484000) return ("2.4", 14);
        if (frequencyKHz is >= 5160000 and <= 5885000) return ("5", (int)((frequencyKHz - 5000000) / 5000));
        if (frequencyKHz is >= 5955000 and <= 7115000) return ("6", (int)((frequencyKHz - 5950000) / 5000));
        return ("", null);
    }

    internal static int QualityFromRssi(int rssi) => Math.Clamp(2 * (rssi + 100), 0, 100);
    internal static int RssiFromQuality(int quality) => Math.Clamp(quality, 0, 100) / 2 - 100;

    internal static string Rating(bool found, int? rssi, int quality)
    {
        if (!found) return "absent";
        if (rssi is int dbm)
            return dbm >= -55 ? "excellent" : dbm >= -67 ? "good" : dbm >= -75 ? "fair" : dbm >= -85 ? "weak" : "very_weak";
        return quality >= 90 ? "excellent" : quality >= 66 ? "good" : quality >= 50 ? "fair" : quality >= 30 ? "weak" : "very_weak";
    }

    internal static object SignalSummary(string ssid, IEnumerable<RadioSample> samples, bool connected = false,
                                         int? liveQuality = null, string liveBand = "", int? liveChannel = null)
    {
        byte[] target = Encoding.ASCII.GetBytes(ssid);
        var matching = samples.Where(s => s.Ssid.AsSpan().SequenceEqual(target)).ToList();
        var on2GHz = matching.Where(s => s.Band == "2.4").ToList();
        var others = matching.Where(s => s.Band != "2.4").ToList();
        static int Strength(RadioSample s) => s.Rssi ?? (s.Quality is int q ? RssiFromQuality(q) : int.MinValue);
        var best = (on2GHz.Count > 0 ? on2GHz : others).OrderByDescending(Strength).FirstOrDefault();
        string measuredAt = DateTime.Now.ToString("HH:mm:ss");
        if (best != null)
        {
            bool found2GHz = on2GHz.Count > 0;
            int? rssi = best.Rssi ?? (best.Quality is int q ? RssiFromQuality(q) : connected && liveQuality is int lq ? RssiFromQuality(lq) : null);
            int quality = best.Quality ?? (rssi is int dbm ? QualityFromRssi(dbm) : 0);
            var other = found2GHz ? others.Where(o => o.Band != "").OrderByDescending(Strength).FirstOrDefault() : null;
            int? otherRssi = other == null ? null : other.Rssi ?? (other.Quality is int oq ? RssiFromQuality(oq) : null);
            return new Dictionary<string, object?>
            {
                ["ssid"] = ssid,
                ["found"] = true,
                ["found_2ghz"] = found2GHz,
                ["connected"] = connected,
                ["rssi"] = rssi,
                ["quality"] = quality,
                ["rating"] = Rating(true, rssi, quality),
                ["band"] = best.Band,
                ["channel"] = best.Channel,
                ["ap_count"] = matching.Count,
                ["ap_count_2ghz"] = on2GHz.Count,
                ["best_other_band"] = other?.Band,
                ["best_other_rssi"] = otherRssi,
                ["best_other_quality"] = otherRssi is int odbm ? QualityFromRssi(odbm) : null,
                ["measured_at"] = measuredAt
            };
        }
        if (connected && liveQuality is int connQuality)
        {
            int rssi = RssiFromQuality(connQuality);
            bool is2GHz = liveBand == "2.4";
            return new Dictionary<string, object?>
            {
                ["ssid"] = ssid,
                ["found"] = true,
                ["found_2ghz"] = is2GHz,
                ["connected"] = true,
                ["rssi"] = rssi,
                ["quality"] = Math.Clamp(connQuality, 0, 100),
                ["rating"] = Rating(true, rssi, connQuality),
                ["band"] = liveBand,
                ["channel"] = liveChannel,
                ["ap_count"] = 1,
                ["ap_count_2ghz"] = is2GHz ? 1 : 0,
                ["measured_at"] = measuredAt
            };
        }
        return new Dictionary<string, object?>
        {
            ["ssid"] = ssid,
            ["found"] = false,
            ["found_2ghz"] = false,
            ["connected"] = connected,
            ["quality"] = 0,
            ["rating"] = "absent",
            ["band"] = "",
            ["ap_count"] = 0,
            ["ap_count_2ghz"] = 0,
            ["measured_at"] = measuredAt
        };
    }

    internal static object Signal(string ssid)
    {
        var handle = Open();
        try
        {
            Check(WlanEnumInterfaces(handle, 0, out var list));
            List<RadioSample> samples = [];
            bool connected = false;
            int? liveQuality = null;
            byte[] target = Encoding.ASCII.GetBytes(ssid);
            foreach (var adapter in Entries<Adapter>(list))
            {
                if (adapter.State == 1)
                {
                    const int currentConnection = 7;
                    if (WlanQueryInterface(handle, adapter.Id, currentConnection, 0, out uint size, out var connData, 0) == 0 && connData != 0)
                    {
                        try
                        {
                            if (size >= Marshal.SizeOf<Connection>())
                            {
                                var current = Marshal.PtrToStructure<Connection>(connData);
                                if (current.State == 1 && current.BssType == 1 && current.Length <= 32 &&
                                    current.Ssid.AsSpan(0, (int)current.Length).SequenceEqual(target))
                                {
                                    connected = true;
                                    liveQuality = current.Quality;
                                }
                            }
                        }
                        finally { WlanFreeMemory(connData); }
                    }
                }
                uint bssStatus = WlanGetNetworkBssList(handle, adapter.Id, 0, 1, false, 0, out var bssList);
                if (bssStatus == 5) Check(bssStatus);
                if (bssStatus == 0)
                {
                    foreach (var entry in Entries<BssEntry>(bssList, countOffset: 4))
                    {
                        if (entry.BssType != 1 || entry.SsidLength is < 1 or > 32) continue;
                        var (band, channel) = FrequencyInfo(entry.ChannelCenterFrequency);
                        int? rssi = entry.Rssi is < 0 and >= -120 ? entry.Rssi : null;
                        int? quality = entry.LinkQuality <= 100 ? (int)entry.LinkQuality : null;
                        samples.Add(new RadioSample(entry.Ssid[..(int)entry.SsidLength], rssi, quality, channel, band));
                    }
                }
                else
                {
                    uint status = WlanGetAvailableNetworkList(handle, adapter.Id, 0, 0, out var results);
                    if (status == 5) Check(status);
                    if (status == 0)
                    {
                        foreach (var net in Entries<AvailableNetwork>(results))
                        {
                            if (net.BssType != 1 || net.BssidCount < 1 || net.Length is < 1 or > 32) continue;
                            int? quality = net.Quality is >= 0 and <= 100 ? net.Quality : null;
                            samples.Add(new RadioSample(net.Ssid[..(int)net.Length], null, quality, null, ""));
                        }
                    }
                }
            }
            return SignalSummary(ssid, samples, connected, liveQuality);
        }
        finally { WlanCloseHandle(handle, 0); }
    }

    internal static object Suggestions(IEnumerable<AvailableNetwork> available)
    {
        HashSet<(string, string)> seen = [];
        List<object> networks = [];
        foreach (var item in available.OrderByDescending(n => n.Quality))
        {
            if (item.BssType != 1 || item.BssidCount < 1 || item.Length is < 1 or > 32) continue;
            try
            {
                var wifi = ActiveWifi.FromConnection(Guid.Empty, "", item.Ssid.AsSpan(0, (int)item.Length),
                    item.Secure != 0, false, item.Authentication, item.Cipher);
                if (seen.Add((wifi.Ssid, wifi.Auth)))
                    networks.Add(new { ssid = wifi.Ssid, security = wifi.Auth, extra = wifi.Cipher });
            }
            catch (Issue) { /* Hidden, unsupported or incompatible with the printer. */ }
        }
        return new { networks };
    }

    internal static object Nearby()
    {
        var handle = Open();
        try
        {
            Check(WlanEnumInterfaces(handle, 0, out var list));
            List<AvailableNetwork> available = [];
            foreach (var adapter in Entries<Adapter>(list))
            {
                uint status = WlanGetAvailableNetworkList(handle, adapter.Id, 0, 0, out var results);
                if (status == 5) Check(status);
                if (status == 0) available.AddRange(Entries<AvailableNetwork>(results));
            }
            return Suggestions(available);
        }
        finally { WlanCloseHandle(handle, 0); }
    }

    private static ActiveWifi Current(nint handle)
    {
        Check(WlanEnumInterfaces(handle, 0, out var list));
        Guid? id = null;
        foreach (var adapter in Entries<Adapter>(list))
        {
            if (adapter.State != 1) continue; // wlan_interface_state_connected
            if (id != null) throw new Issue("Plusieurs connexions Wi-Fi sont actives. Utilisez la saisie manuelle.", "computer_wifi");
            id = adapter.Id;
        }
        if (id is not Guid guid) throw new Issue("Connectez cet ordinateur au réseau Wi-Fi à utiliser.", "computer_wifi");

        const int currentConnection = 7;
        Check(WlanQueryInterface(handle, guid, currentConnection, 0, out uint size, out var data, 0));
        try
        {
            if (size < Marshal.SizeOf<Connection>()) throw new Issue("Connexion Wi-Fi illisible.", "computer_wifi");
            var current = Marshal.PtrToStructure<Connection>(data);
            if (current.State != 1 || current.BssType != 1 || current.Length > 32)
                throw new Issue("Connexion Wi-Fi incompatible.", "computer_wifi");
            return ActiveWifi.FromConnection(guid, PersistentProfile(current.Mode, current.Profile),
                current.Ssid.AsSpan(0, (int)current.Length), current.Secure != 0, current.OneX != 0,
                current.Authentication, current.Cipher, network =>
                {
                    // A WPA3 association alone says nothing about WPA2 support.
                    // Only inspect the protected profile at this stage.
                    try { ReadProfile(handle, network, withKey: false); return true; }
                    catch (Issue) { return false; }
                });
        }
        finally { WlanFreeMemory(data); }
    }

    private static nint Open()
    {
        Check(WlanOpenHandle(2, 0, out _, out var handle));
        if (handle == 0) throw new Issue("Le service Wi-Fi de Windows est indisponible.", "computer_wifi");
        return handle;
    }

    internal static ActiveWifi Current()
    {
        var handle = Open();
        try { return Current(handle); }
        finally { WlanCloseHandle(handle, 0); }
    }

    internal static string ReadKey(ActiveWifi network)
    {
        RequirePersonalProfile(network);
        var handle = Open();
        try
        {
            var connected = Current(handle);
            if (connected != network) throw ComputerWifi.KeyUnavailable();
            return ReadProfile(handle, connected, withKey: true);
        }
        finally { WlanCloseHandle(handle, 0); }
    }

    private static string ReadProfile(nint handle, ActiveWifi network, bool withKey)
    {
        uint flags = withKey ? 4u : 0u; // WLAN_PROFILE_GET_PLAINTEXT_KEY only after native consent.
        if (WlanGetProfile(handle, network.Adapter, network.Profile, 0, out var xml, ref flags, 0) != 0 || xml == 0)
            throw ComputerWifi.KeyUnavailable();
        byte[]? bytes = null;
        try
        {
            bytes = new byte[checked(lstrlenW(xml) * 2)];
            Marshal.Copy(xml, bytes, 0, bytes.Length);
            return ParseKey(bytes, network, withKey);
        }
        finally
        {
            if (bytes != null)
            {
                CryptographicOperations.ZeroMemory(bytes);
                Marshal.Copy(bytes, 0, xml, bytes.Length);
            }
            WlanFreeMemory(xml);
        }
    }

    private static void RequirePersonalProfile(ActiveWifi network)
    {
        if (network.Auth is not ("WPAPSK" or "WPA2PSK") || string.IsNullOrEmpty(network.Profile) ||
            network.Ssid.Length is < 1 or > 32 || network.Ssid.Any(c => c is < ' ' or > '~' or '"') ||
            string.IsNullOrWhiteSpace(network.Ssid)) throw ComputerWifi.KeyUnavailable();
    }

    internal static string ParseKey(byte[] bytes, ActiveWifi network, bool withKey = true)
    {
        RequirePersonalProfile(network);
        XNamespace ns = "http://www.microsoft.com/networking/WLAN/profile/v1";
        XElement root;
        try
        {
            using var input = new StreamReader(new MemoryStream(bytes), Encoding.Unicode);
            using var reader = XmlReader.Create(input, new XmlReaderSettings { DtdProcessing = DtdProcessing.Prohibit,
                XmlResolver = null, MaxCharactersInDocument = 262144 });
            root = XElement.Load(reader, LoadOptions.PreserveWhitespace);
        }
        catch (XmlException) { throw ComputerWifi.KeyUnavailable(); }
        // A profile may omit useOneX for a personal connection. Duplicates or
        // foreign namespaces must never turn an ambiguous flag into an omission.
        XElement? Field(XElement? parent, string name, XNamespace? schema = null)
        {
            if (parent == null) return null;
            var fields = parent.Elements().Where(e => e.Name.LocalName == name).Take(2).ToArray();
            if (fields.Length == 0) return null;
            if (fields.Length != 1 || fields[0].Name != (schema ?? ns) + name) throw ComputerWifi.KeyUnavailable();
            return fields[0];
        }
        string? Leaf(XElement? parent, string name, XNamespace? schema = null)
        {
            var field = Field(parent, name, schema);
            if (field is { HasElements: true }) throw ComputerWifi.KeyUnavailable();
            return field?.Value;
        }
        var ssid = Field(Field(root, "SSIDConfig"), "SSID");
        var security = Field(Field(root, "MSM"), "security");
        var auth = Field(security, "authEncryption");
        var shared = Field(security, "sharedKey");
        string? hex = Leaf(ssid, "hex"), name = Leaf(ssid, "name");
        string? authentication = Leaf(auth, "authentication");
        bool transition = network.Auth == "WPA2PSK" && network.Cipher == "AES" && authentication == "WPA3SAE" &&
            Leaf(auth, "transitionMode", "http://www.microsoft.com/networking/WLAN/profile/v4") is "true" or "1";
        if (root.Name != ns + "WLANProfile" || Leaf(root, "name") != network.Profile ||
            (hex == null && name == null) || (name != null && name != network.Ssid) ||
            (hex != null && !hex.Equals(Convert.ToHexString(Encoding.UTF8.GetBytes(network.Ssid)), StringComparison.OrdinalIgnoreCase)) ||
            (!transition && (network.Transition || authentication != network.Auth)) ||
            Leaf(auth, "encryption") != network.Cipher ||
            Leaf(auth, "useOneX") is not (null or "false" or "0"))
            throw ComputerWifi.KeyUnavailable();
        if (!withKey) return "";
        if (Leaf(shared, "protected") is not ("false" or "0") ||
            Leaf(shared, "keyType") is not ("passPhrase" or "networkKey") ||
            Leaf(shared, "keyMaterial") is not { Length: > 0 } material)
            throw ComputerWifi.KeyUnavailable();
        return material;
    }
}
