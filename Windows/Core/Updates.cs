using System.Diagnostics;
using System.IO.Compression;
using System.Reflection;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace TP85;

internal static class Updates
{
    internal static readonly object InstallGate = new();
    const string Releases = "https://api.github.com/repos/snaycodex6/tp85-tool/releases?per_page=20";
    const string Download = "https://github.com/snaycodex6/tp85-tool/releases/download/";
    internal static Version? Latest(JsonElement releases, Version installed)
    {
        Version? best = null;
        foreach (var release in releases.EnumerateArray())
        {
            if (release.GetProperty("draft").GetBoolean() || release.GetProperty("prerelease").GetBoolean()) continue;
            var tag = release.GetProperty("tag_name").GetString() ?? "";
            if (!tag.StartsWith('v') || !tag.EndsWith("-windows", StringComparison.Ordinal) ||
                !Version.TryParse(tag[1..^8], out var version) || version.Build < 0 || version.Revision >= 0 ||
                tag != $"v{version}-windows" || version <= installed) continue;
            if (best == null || version > best) best = version;
        }
        return best;
    }

    internal static string Verify(string manifest, string name, RSA key)
    {
        var lines = manifest.Split('\n');
        const string prefix = "# RSA-SHA256 ";
        if (lines.Length != 3 || lines[2] != "" || !lines[1].StartsWith(prefix, StringComparison.Ordinal) ||
            lines[0].Length < 64 || lines[0][64..] != "  " + name ||
            !Regex.IsMatch(lines[0][..64], @"\A[0-9a-f]{64}\z") ||
            !key.VerifyData(Encoding.UTF8.GetBytes(lines[0] + "\n"), Convert.FromBase64String(lines[1][prefix.Length..]),
                            HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1))
            throw new InvalidDataException();
        return lines[0][..64];
    }

    private static Version Installed(string path)
    {
        var info = FileVersionInfo.GetVersionInfo(path);
        return new Version(info.FileMajorPart, info.FileMinorPart, info.FileBuildPart);
    }

    private static Version Running => Version.Parse(Assembly.GetExecutingAssembly().GetName().Version!.ToString(3));

    private static RSA PublicKey()
    {
        using var reader = new StreamReader(Assembly.GetExecutingAssembly().GetManifestResourceStream("updates.txt")!);
        var key = RSA.Create();
        key.ImportRSAPublicKey(Convert.FromBase64String(reader.ReadToEnd()), out _);
        return key;
    }

    internal static void CheckPackage()
    {
        using var key = PublicKey();
        if (key.KeySize != 3072 || Installed(Environment.ProcessPath!) != Running) throw new InvalidDataException();
    }

    internal static async Task<bool> InstallAsync(CancellationToken token)
    {
        var path = Environment.ProcessPath!;
        var installed = Running;
        using var http = new HttpClient { Timeout = TimeSpan.FromMinutes(3), MaxResponseContentBufferSize = 128 << 20 };
        http.DefaultRequestHeaders.UserAgent.ParseAdd("TP85Tool/" + installed);
        using var list = JsonDocument.Parse(await http.GetByteArrayAsync(Releases, token));
        var version = Latest(list.RootElement, installed);
        if (version == null) return false;
        string root = $"{Download}v{version}-windows/";
        string name = $"TP85-Tool-{version}-Windows-x64.zip";
        using var key = PublicKey();
        string digest = Verify(await http.GetStringAsync(root + "SHA256SUMS.txt", token), name, key);
        var bytes = await http.GetByteArrayAsync(root + name, token);
        if (Convert.ToHexStringLower(SHA256.HashData(bytes)) != digest) throw new InvalidDataException();
        using var archive = new ZipArchive(new MemoryStream(bytes));
        var exe = archive.GetEntry("TP85Tool.exe") ?? throw new InvalidDataException();
        string staged = path + "." + Guid.NewGuid().ToString("N") + ".new";
        var output = new FileStream(staged, FileMode.CreateNew, FileAccess.Write, FileShare.None);
        try
        {
            using (output)
            using (var input = exe.Open()) input.CopyTo(output);
            if (Installed(staged) != version) throw new InvalidDataException();
            using var gate = new FileStream(path + ".update-lock", FileMode.CreateNew, FileAccess.Write,
                                            FileShare.None, 1, FileOptions.DeleteOnClose);
            if (Installed(path) != installed) return false;
            // The close handler waits for the rename pair if cancellation races it.
            lock (InstallGate)
            {
                token.ThrowIfCancellationRequested();
                Replace(path, staged);
                return true;
            }
        }
        finally { File.Delete(staged); }
    }

    internal static void Replace(string path, string staged)
    {
        // Windows permits a rename of a running image. Keep the last build for recovery.
        string backup = path + ".tp85-previous";
        File.Move(path, backup, true);
        try { File.Move(staged, path); }
        catch { File.Move(backup, path); throw; }
    }
}
