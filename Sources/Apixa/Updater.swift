import AppKit
import CryptoKit
import Security

/// Checks GitHub for a newer Apixa release and installs it in place.
///
/// Releases are signed with Apixa's self-signed certificate. A download must match the zip's
/// published SHA-256 and be signed by that certificate (pinned below) before it replaces the
/// running app, so a tampered download is refused and macOS keeps the app's permissions.
@MainActor
@Observable
final class Updater {
    static let shared = Updater()
    static let repo = "ankitsny/apixa"
    /// Bundle ID plus the SHA-1 of the release certificate (signing-keys repo, apixa/cert.pem).
    nonisolated static let requirement = #"identifier "com.bismita.apixa" and certificate leaf = H"9f1290ff9c5ca34f28c1bd8a0be6a34b3d5c42a6""#

    struct Release {
        let version: String
        let notes: String
        let page: URL
        let zip: URL
        let sha256: URL?
    }

    private(set) var busy = false

    /// Settings ▸ General ▸ Updates.
    var autoCheck: Bool { UserDefaults.standard.object(forKey: "autoCheckUpdates") as? Bool ?? true }

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    /// True for release builds (signed with the release certificate). Local ad-hoc builds never auto-check.
    static var isReleaseBuild: Bool {
        (try? verify(Bundle.main.bundleURL)) != nil
    }

    /// Background check at most once a day; only says something if there is an update.
    func checkIfDue() {
        let last = UserDefaults.standard.object(forKey: "lastUpdateCheck") as? Date ?? .distantPast
        guard autoCheck, Self.isReleaseBuild, Date().timeIntervalSince(last) > 86_400 else { return }
        UserDefaults.standard.set(Date(), forKey: "lastUpdateCheck")
        Task { await check(manual: false) }
    }

    func check(manual: Bool) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let release = try await Self.latest()
            if Self.isNewer(release.version, than: Self.currentVersion) {
                offer(release)
            } else if manual {
                alert("Apixa is up to date", "You have the latest version, \(Self.currentVersion).")
            }
        } catch {
            if manual { alert("Couldn't check for updates", error.localizedDescription) }
        }
    }

    static func latest() async throws -> Release {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, let release = parse(data) else {
            throw UpdateError("GitHub didn't return a usable release.")
        }
        return release
    }

    static func parse(_ data: Data) -> Release? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String,
              let page = (json["html_url"] as? String).flatMap(URL.init(string:)),
              let assets = json["assets"] as? [[String: Any]] else { return nil }
        func url(_ match: (String) -> Bool) -> URL? {
            assets.first { match($0["name"] as? String ?? "") }
                .flatMap { $0["browser_download_url"] as? String }
                .flatMap(URL.init(string:))
                .flatMap { $0.scheme == "https" && $0.host == "github.com" ? $0 : nil }
        }
        guard let zip = url({ $0.hasPrefix("Apixa-") && $0.hasSuffix(".zip") }) else { return nil }
        let sha = url { $0 == zip.lastPathComponent + ".sha256" }
        return Release(version: tag.hasPrefix("v") ? String(tag.dropFirst()) : tag,
                       notes: json["body"] as? String ?? "", page: page, zip: zip, sha256: sha)
    }

    /// Numeric comparison of dotted versions: 1.0.10 is newer than 1.0.9.
    static func isNewer(_ a: String, than b: String) -> Bool {
        let parse = { (v: String) in v.split(separator: "-")[0].split(separator: ".").map { Int($0) ?? 0 } }
        let x = parse(a), y = parse(b)
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }

    private func offer(_ release: Release) {
        let a = NSAlert()
        a.messageText = "Apixa \(release.version) is available"
        a.informativeText = "You have \(Self.currentVersion). Apixa will download the update, check its signature, and relaunch. Your ratings and edits are kept."
        a.addButton(withTitle: "Install and Relaunch")
        a.addButton(withTitle: "Release Notes")
        a.addButton(withTitle: "Later")
        switch a.runModal() {
        case .alertFirstButtonReturn: Task { await install(release) }
        case .alertSecondButtonReturn: NSWorkspace.shared.open(release.page)
        default: break
        }
    }

    /// Downloads, verifies and swaps in the new version, then relaunches. The old copy goes to the Trash.
    func install(_ release: Release) async {
        let current = Bundle.main.bundleURL
        guard current.pathExtension == "app" else {
            return alert("Can't update this copy", "Updates install into Apixa.app; this copy isn't one.")
        }
        busy = true
        defer { busy = false }
        do {
            let (file, _) = try await URLSession.shared.download(from: release.zip)
            if let shaURL = release.sha256 {
                let (shaData, _) = try await URLSession.shared.data(from: shaURL)
                let expected = String(decoding: shaData, as: UTF8.self).split(separator: " ").first.map(String.init) ?? ""
                let actual = SHA256.hash(data: try Data(contentsOf: file)).map { String(format: "%02x", $0) }.joined()
                guard expected.lowercased() == actual else { throw UpdateError("The download is damaged (checksum mismatch).") }
            }
            let staging = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                      appropriateFor: current, create: true)
            try await Self.run("/usr/bin/ditto", ["-x", "-k", file.path, staging.path])
            let downloaded = staging.appendingPathComponent("Apixa.app")
            try Self.verify(downloaded)
            // Never delete: the running copy goes to the Trash, then the new one takes its place.
            try FileManager.default.trashItem(at: current, resultingItemURL: nil)
            try FileManager.default.moveItem(at: downloaded, to: current)
            relaunch(current)
        } catch {
            alert("Update failed", error.localizedDescription)
        }
    }

    /// Throws unless `app` is validly signed by Apixa's release certificate.
    nonisolated static func verify(_ app: URL) throws {
        var code: SecStaticCode?, req: SecRequirement?
        guard SecRequirementCreateWithString(requirement as CFString, [], &req) == errSecSuccess, let req,
              SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code
        else { throw UpdateError("Couldn't read the code signature.") }
        let status = SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate), req)
        guard status == errSecSuccess else { throw UpdateError("The download isn't signed by Apixa's certificate (\(status)).") }
    }

    private nonisolated static func run(_ tool: String, _ arguments: [String]) async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            process.terminationHandler = { p in
                p.terminationStatus == 0 ? c.resume() : c.resume(throwing: UpdateError("\(tool) failed (\(p.terminationStatus))."))
            }
            do { try process.run() } catch { c.resume(throwing: error) }
        }
    }

    /// Quits (which saves the library), then a detached shell reopens the new copy once this process is gone.
    private func relaunch(_ app: URL) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$2\"", "sh",
                       String(ProcessInfo.processInfo.processIdentifier), app.path]
        try? p.run()
        NSApp.terminate(nil)
    }

    private func alert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.runModal()
    }
}

struct UpdateError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
