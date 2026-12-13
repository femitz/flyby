import AppKit
import CryptoKit
import Foundation
import Security

/// Checks GitHub Releases for a newer Flyby, and installs it in place when the user asks.
///
/// - Checks automatically every `checkInterval` (5 h) while the app runs, and on launch when
///   the last check is older than that. It never installs by itself.
/// - Installing downloads the release zip, verifies it against `SHA256SUMS`, then hands over to a
///   small shell helper that waits for Flyby to quit, swaps the bundle and relaunches it.
@MainActor
final class UpdateService: ObservableObject {
    static let shared = UpdateService()

    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(version: String)
        case downloading
        case installing
        case failed(Failure)
    }

    /// Kept as data, not text, so the message follows the language when it changes.
    enum Failure: Equatable {
        case check
        case notInstalled
        case noPermission(folder: String)
        case install(UpdateError)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var lastCheck: Date?
    @Published private(set) var availableNotes: String?
    @Published private(set) var availableReleaseURL: URL?

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }

    var updateAvailable: Bool {
        if case .available = state { return true }
        return false
    }

    var isBusy: Bool {
        switch state {
        case .checking, .downloading, .installing: return true
        default: return false
        }
    }

    private struct Release {
        let version: String
        let zipURL: URL
        let checksumsURL: URL?
        let notes: String?
        let releaseURL: URL?
    }

    private static let repository = "femitz/flyby"
    private static let assetName = "Flyby-macos-arm64.zip"
    private static let checkInterval: TimeInterval = 5 * 60 * 60
    private static let lastCheckKey = "updateLastCheck"

    private var pending: Release?
    private var timer: Timer?

    private init() {
        lastCheck = UserDefaults.standard.object(forKey: Self.lastCheckKey) as? Date
    }

    /// Starts the background schedule. The timer ticks often and compares against the stored
    /// timestamp, so the 5 h cadence survives sleep and relaunches.
    func startAutomaticChecks() {
        guard timer == nil else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: 10 * 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkIfDue() }
        }
        timer.tolerance = 60
        self.timer = timer
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)   // let the app settle first
            self?.checkIfDue()
        }
    }

    private func checkIfDue() {
        guard !isBusy, !updateAvailable else { return }
        if let lastCheck, Date().timeIntervalSince(lastCheck) < Self.checkInterval { return }
        Task { await check() }
    }

    // MARK: - Check

    func check() async {
        guard !isBusy else { return }
        state = .checking
        do {
            let release = try await fetchLatestRelease()
            lastCheck = Date()
            UserDefaults.standard.set(lastCheck, forKey: Self.lastCheckKey)
            if Self.isNewer(release.version, than: currentVersion) {
                pending = release
                availableNotes = release.notes
                availableReleaseURL = release.releaseURL
                state = .available(version: release.version)
            } else {
                pending = nil
                availableNotes = nil
                availableReleaseURL = nil
                state = .upToDate
            }
        } catch {
            availableNotes = nil
            availableReleaseURL = nil
            state = .failed(.check)
        }
    }

    private func fetchLatestRelease() async throws -> Release {
        let url = URL(string: "https://api.github.com/repos/\(Self.repository)/releases/latest")!
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Flyby/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        request.cachePolicy = .reloadIgnoringLocalCacheData

        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateError.badResponse }

        struct Payload: Decodable {
            struct Asset: Decodable { let name: String; let browser_download_url: URL }
            let tag_name: String
            let body: String?
            let html_url: URL?
            let assets: [Asset]
        }
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        guard let zip = payload.assets.first(where: { $0.name == Self.assetName }) else {
            throw UpdateError.missingAsset
        }
        let sums = payload.assets.first(where: { $0.name == "SHA256SUMS" })
        return Release(
            version: Self.version(fromTag: payload.tag_name),
            zipURL: zip.browser_download_url,
            checksumsURL: sums?.browser_download_url,
            notes: Self.formatReleaseNotes(payload.body),
            releaseURL: payload.html_url
        )
    }

    /// "v1.2.3" -> "1.2.3". Release tags are `vX.Y.Z`; a tag without the prefix is kept as is.
    nonisolated static func version(fromTag tag: String) -> String {
        tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
    }

    /// Compares dotted versions numerically ("1.10" > "1.9"); missing parts count as 0 and
    /// suffixes after the digits ("2-beta") are ignored.
    nonisolated static func isNewer(_ candidate: String, than current: String) -> Bool {
        func parts(_ s: String) -> [Int] { s.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 } }
        let a = parts(candidate), b = parts(current)
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    // MARK: - Install

    func install() async {
        guard case .available = state, let release = pending else { return }

        let appURL = Bundle.main.bundleURL
        guard appURL.pathExtension == "app" else {
            state = .failed(.notInstalled)
            return
        }
        guard FileManager.default.isWritableFile(atPath: appURL.deletingLastPathComponent().path) else {
            state = .failed(.noPermission(folder: appURL.deletingLastPathComponent().path))
            return
        }

        state = .downloading
        let workDir = FileManager.default.temporaryDirectory.appendingPathComponent("flyby-update-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)

            let (zipTemp, zipResponse) = try await URLSession.shared.download(from: release.zipURL)
            guard (zipResponse as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateError.badResponse }
            let zipFile = workDir.appendingPathComponent(Self.assetName)
            try FileManager.default.moveItem(at: zipTemp, to: zipFile)

            try await verifyChecksum(of: zipFile, release: release)

            state = .installing
            let extractDir = workDir.appendingPathComponent("extracted")
            try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)
            try Self.run("/usr/bin/ditto", ["-x", "-k", zipFile.path, extractDir.path])

            let newApp = extractDir.appendingPathComponent("Flyby.app")
            guard FileManager.default.fileExists(atPath: newApp.path) else { throw UpdateError.badArchive }
            try Self.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", newApp.path])

            let currentCert = Self.leafCertificateData(for: appURL)
            let candidateCert = Self.leafCertificateData(for: newApp)
            guard Self.signingIdentityMatches(currentCert: currentCert, candidateCert: candidateCert) else {
                throw UpdateError.signatureMismatch
            }

            try launchReplacement(newApp: newApp, target: appURL, workDir: workDir)
            NSApp.terminate(nil)
        } catch {
            try? FileManager.default.removeItem(at: workDir)
            state = .failed(.install((error as? UpdateError) ?? .other(error.localizedDescription)))
        }
    }

    private func verifyChecksum(of file: URL, release: Release) async throws {
        guard let sumsURL = release.checksumsURL else { throw UpdateError.missingChecksums }
        let (data, response) = try await URLSession.shared.data(from: sumsURL)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateError.badResponse }
        guard let expected = Self.expectedChecksum(of: Self.assetName, in: String(decoding: data, as: UTF8.self))
        else { throw UpdateError.checksumMismatch }

        let actual = Self.sha256Hex(try Data(contentsOf: file, options: .mappedIfSafe))
        guard actual == expected else { throw UpdateError.checksumMismatch }
    }

    /// Cleans GitHub's generated release notes for display inside the Preferences panel.
    nonisolated static func formatReleaseNotes(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let lines = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.hasPrefix("**Full Changelog**:") }

        var cleaned: [String] = []
        for line in lines {
            if line.isEmpty {
                if !cleaned.isEmpty, cleaned.last != "" { cleaned.append("") }
            } else {
                cleaned.append(line)
            }
        }
        while cleaned.last == "" { cleaned.removeLast() }
        let result = cleaned.joined(separator: "\n")
        return result.isEmpty ? nil : result
    }

    /// Returns the DER-encoded leaf signing certificate of `appURL`, or nil for ad-hoc / unsigned apps.
    nonisolated private static func leafCertificateData(for appURL: URL) -> Data? {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(appURL as CFURL, [], &staticCode) == errSecSuccess,
              let staticCode else { return nil }
        var infoCF: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(staticCode, flags, &infoCF) == errSecSuccess,
              let info = infoCF as? [String: Any],
              let certs = info[kSecCodeInfoCertificates as String] as? [SecCertificate],
              let leaf = certs.first else { return nil }
        return SecCertificateCopyData(leaf) as Data
    }

    /// Ensures a certificate-signed installation only accepts updates signed by the same certificate.
    /// Ad-hoc builds carry no certificate (`currentCert == nil`), so any valid bundle passes there.
    nonisolated static func signingIdentityMatches(currentCert: Data?, candidateCert: Data?) -> Bool {
        guard let currentCert else { return true }
        return candidateCert == currentCert
    }

    /// The lowercased hash listed for `asset` in a `shasum -a 256` file ("<hash>  <name>" per line).
    nonisolated static func expectedChecksum(of asset: String, in sums: String) -> String? {
        sums.split(whereSeparator: \.isNewline)
            .first { $0.hasSuffix(asset) }?
            .split(separator: " ").first
            .map { $0.lowercased() }
    }

    nonisolated static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Detached helper: wait for this process to exit, swap the bundle, relaunch, clean up.
    private func launchReplacement(newApp: URL, target: URL, workDir: URL) throws {
        let script = workDir.appendingPathComponent("replace.sh")
        let contents = """
        #!/bin/bash
        while kill -0 "$1" 2>/dev/null; do sleep 0.2; done
        rm -rf "$3.old"
        mv "$3" "$3.old" || exit 1
        if ditto "$2" "$3"; then
          rm -rf "$3.old"
        else
          rm -rf "$3"; mv "$3.old" "$3"
        fi
        xattr -dr com.apple.quarantine "$3" 2>/dev/null
        open "$3"
        rm -rf "$4"
        """
        try contents.write(to: script, atomically: true, encoding: .utf8)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [script.path, String(ProcessInfo.processInfo.processIdentifier), newApp.path, target.path, workDir.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    @discardableResult
    private static func run(_ path: String, _ arguments: [String]) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw UpdateError.commandFailed(tool: URL(fileURLWithPath: path).lastPathComponent) }
        return process.terminationStatus
    }

    /// Why an install failed. Worded by `L10n`; `other` carries the system's own message.
    enum UpdateError: Error, Equatable {
        case badResponse, missingAsset, missingChecksums, badArchive, checksumMismatch, signatureMismatch, commandFailed(tool: String), other(String)
    }
}
