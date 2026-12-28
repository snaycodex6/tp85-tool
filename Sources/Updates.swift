import Foundation
import Security
import CryptoKit

enum Updates {
    private static let releases = "https://api.github.com/repos/snaycodex6/tp85-tool/releases?per_page=20"
    private static let download = "https://github.com/snaycodex6/tp85-tool/releases/download/"
    struct Release: Decodable {
        let tag_name: String
        let draft, prerelease: Bool
    }

    static func latest(_ list: [Release], installed: String) -> String? {
        var best = installed
        for item in list where !item.draft && !item.prerelease {
            let tag = item.tag_name
            guard tag.hasPrefix("v"), tag.hasSuffix("-macos") else { continue }
            let version = String(tag.dropFirst().dropLast(6))
            let parts = version.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count == 3, parts.allSatisfy({ part in
                guard let n = UInt32(part) else { return false }
                return String(n) == part
            }) else { continue }
            if version.compare(best, options: .numeric) == .orderedDescending { best = version }
        }
        return best == installed ? nil : best
    }

    static func verify(_ manifest: String, name: String, key: SecKey) throws -> String {
        let lines = manifest.components(separatedBy: "\n")
        let prefix = "# RSA-SHA256 "
        let hash = String(lines[0].prefix(64))
        guard lines.count == 3, lines[2].isEmpty, lines[1].hasPrefix(prefix),
              hash.count == 64, hash.allSatisfy({ $0.isASCII && $0.isHexDigit }),
              lines[0] == hash + "  " + name,
              let signature = Data(base64Encoded: String(lines[1].dropFirst(prefix.count))),
              SecKeyVerifySignature(key, .rsaSignatureMessagePKCS1v15SHA256,
                                    Data((lines[0] + "\n").utf8) as CFData, signature as CFData, nil)
        else { throw Issue("Signature de mise à jour incorrecte.") }
        return hash
    }

    private static func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Issue("Mise à jour impossible.") }
    }

    static func swap(_ app: URL, _ staged: URL) throws {
        guard renamex_np(app.path, staged.path, UInt32(RENAME_SWAP)) == 0 else {
            throw Issue("Le dossier de l’application doit être accessible en écriture.")
        }
    }

    static func install() async throws -> Bool {
        let fm = FileManager.default
        let app = Bundle.main.bundleURL
        guard let installed = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
              let resource = Bundle.main.url(forResource: "updates", withExtension: "txt")
        else { return false }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        func fetch(_ url: String, limit: Int) async throws -> Data {
            var request = URLRequest(url: URL(string: url)!, timeoutInterval: 90)
            request.setValue("TP85Tool/" + installed, forHTTPHeaderField: "User-Agent")
            let (temp, response) = try await session.download(for: request)
            defer { try? fm.removeItem(at: temp) }
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  response.url?.scheme == "https",
                  let size = try temp.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= limit
            else { throw Issue("Téléchargement impossible.") }
            return try Data(contentsOf: temp)
        }
        let list = try await fetch(releases, limit: 4 << 20)
        guard let version = latest(try JSONDecoder().decode([Release].self, from: list), installed: installed)
        else { return false }
        let root = download + "v" + version + "-macos/"
        let name = "TP85-Tool-" + version + "-macOS-universal.zip"
        let attributes = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary
        guard let der = Data(base64Encoded: try Data(contentsOf: resource), options: .ignoreUnknownCharacters),
              let key = SecKeyCreateWithData(der as CFData, attributes, nil)
        else { throw Issue("Clé de mise à jour indisponible.") }
        let manifest = try await fetch(root + "SHA256SUMS.txt", limit: 4096)
        let hash = try verify(String(decoding: manifest, as: UTF8.self), name: name, key: key)
        let bytes = try await fetch(root + name, limit: 128 << 20)
        guard SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == hash
        else { throw Issue("Archive incorrecte.") }
        let folder = app.deletingLastPathComponent().appendingPathComponent(".tp85-" + UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: folder) }
        let archive = folder.appendingPathComponent(name)
        try bytes.write(to: archive)
        try run("/usr/bin/ditto", ["-x", "-k", archive.path, folder.path])
        let staged = folder.appendingPathComponent("TP85 Tool.app")
        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", staged.path])
        func valid(_ bundle: URL, _ version: String) -> Bool {
            let plist = bundle.appendingPathComponent("Contents/Info.plist")
            guard let data = try? Data(contentsOf: plist),
                  let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
            else { return false }
            return info["CFBundleIdentifier"] as? String == "local.tp85tool" &&
                   info["CFBundleShortVersionString"] as? String == version
        }
        guard valid(staged, version), valid(app, installed) else { throw Issue("Version incorrecte.") }
        try Task.checkCancellation()
        try swap(app, staged)
        return true
    }
}
