import AppKit
import Security

/// Asks GitHub whether a newer release exists. This is SoundPath's only network request: it runs when
/// the user presses "Check Now", or once a day at launch if they turned the daily check on. Nothing
/// is sent except the request itself. A newer release is downloaded and installed only when the user
/// asks for it, and only if it is signed by the same developer as the running app.
@MainActor @Observable
final class UpdateChecker {
    enum State: Equatable { case idle, checking, upToDate, available(version: String, page: URL, dmg: URL?), installing, failed }

    static let shared = UpdateChecker()
    private(set) var state: State = .idle

    private static let endpoint = URL(string: "https://api.github.com/repos/ismail61300/soundpath/releases?per_page=5")!
    private static let releasePrefix = "https://github.com/ismail61300/soundpath/releases/"

    private struct Release: Decodable {
        let tag_name: String
        let html_url: String
        let draft: Bool
        let assets: [Asset]
        struct Asset: Decodable {
            let name: String
            let browser_download_url: String
        }
    }

    nonisolated static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    /// Dotted numeric versions ("0.2.0", "v1.10"); anything else is never "newer".
    nonisolated static func isNewer(_ remote: String, than local: String) -> Bool {
        func parts(_ text: String) -> [Int]? {
            let trimmed = text.hasPrefix("v") ? String(text.dropFirst()) : text
            let numbers = trimmed.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
            guard (1...4).contains(numbers.count), numbers.allSatisfy({ $0 != nil }) else { return nil }
            return numbers.compactMap { $0 }
        }
        guard let r = parts(remote), let l = parts(local) else { return false }
        for index in 0..<max(r.count, l.count) {
            let a = index < r.count ? r[index] : 0
            let b = index < l.count ? l[index] : 0
            if a != b { return a > b }
        }
        return false
    }

    /// Daily check for users who opted in; `lastCheck` keeps it to once per 24 hours.
    func checkIfDue() async {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: PrefKey.updateAuto) else { return }
        let last = defaults.double(forKey: PrefKey.updateLastCheck)
        guard Date().timeIntervalSince1970 - last > 24 * 3600 else { return }
        await check()
    }

    func check() async {
        guard state != .checking, state != .installing else { return }
        state = .checking
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: PrefKey.updateLastCheck)

        let config = URLSessionConfiguration.ephemeral // no cookies, no cache on disk
        config.timeoutIntervalForRequest = 10
        var request = URLRequest(url: Self.endpoint)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await URLSession(configuration: config).data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200, data.count < 512 * 1024,
                  let releases = try? JSONDecoder().decode([Release].self, from: data) else { state = .failed; return }
            guard let latest = releases.first(where: { !$0.draft }) else { state = .upToDate; return }
            let version = latest.tag_name.hasPrefix("v") ? String(latest.tag_name.dropFirst()) : latest.tag_name
            // Only ever open a page of our own releases, whatever the response says.
            guard latest.html_url.hasPrefix(Self.releasePrefix), let url = URL(string: latest.html_url) else {
                state = .failed; return
            }
            let dmg = latest.assets.first { $0.name == "SoundPath.dmg" && $0.browser_download_url.hasPrefix(Self.releasePrefix) }
            state = Self.isNewer(version, than: Self.currentVersion)
                ? .available(version: version, page: url, dmg: dmg.flatMap { URL(string: $0.browser_download_url) })
                : .upToDate
        } catch {
            state = .failed
        }
    }

    /// Downloads the release, swaps it in place of the running app and restarts. Whenever that is not
    /// possible (read-only location, bad signature, network error) the release page opens instead.
    func install() async {
        guard case .available(_, let page, let dmg) = state else { return }
        let available = state
        state = .installing
        do {
            guard let dmg else { throw CocoaError(.fileNoSuchFile) }
            let app = Bundle.main.bundleURL
            try await Self.replace(app, withReleaseAt: dmg)
            // A helper outlives us and opens the new copy once this process has exited.
            try Process.run(URL(fileURLWithPath: "/bin/sh"), arguments: [
                "-c", "while kill -0 \"$0\" 2>/dev/null; do sleep 0.2; done; open -n \"$1\"",
                String(ProcessInfo.processInfo.processIdentifier), app.path,
            ])
            NSApp.terminate(nil)
        } catch {
            state = available
            NSWorkspace.shared.open(page)
        }
    }

    private nonisolated static func replace(_ app: URL, withReleaseAt dmg: URL) async throws {
        let files = FileManager.default
        guard !app.path.contains("/AppTranslocation/"),
              files.isWritableFile(atPath: app.deletingLastPathComponent().path) else { throw CocoaError(.fileWriteNoPermission) }
        let work = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        defer { try? files.removeItem(at: work) }

        let (download, response) = try await URLSession(configuration: .ephemeral).download(from: dmg)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw CocoaError(.fileReadUnknown) }
        let image = work.appending(path: "update.dmg"), mount = work.appending(path: "volume")
        try files.moveItem(at: download, to: image)
        try run("/usr/bin/hdiutil", "attach", "-nobrowse", "-readonly", "-mountpoint", mount.path, image.path)
        defer { try? run("/usr/bin/hdiutil", "detach", mount.path, "-force") }

        // Copy first, then verify the copy that will actually be installed.
        let staged = work.appending(path: "SoundPath.app")
        try files.copyItem(at: mount.appending(path: "SoundPath.app"), to: staged)
        let info = NSDictionary(contentsOf: staged.appending(path: "Contents/Info.plist"))
        guard let version = info?["CFBundleShortVersionString"] as? String, isNewer(version, than: currentVersion),
              satisfies(staged, ownRequirement()) else { throw CocoaError(.fileReadCorruptFile) }
        _ = try files.replaceItemAt(app, withItemAt: staged)
    }

    /// The running app's designated requirement: same bundle id, same Developer ID team.
    private nonisolated static func ownRequirement() -> SecRequirement? {
        var code: SecCode?, staticCode: SecStaticCode?, requirement: SecRequirement?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopyDesignatedRequirement(staticCode, [], &requirement) == errSecSuccess else { return nil }
        return requirement
    }

    nonisolated static func satisfies(_ app: URL, _ requirement: SecRequirement?) -> Bool {
        var code: SecStaticCode?
        guard let requirement, SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess,
              let code else { return false }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }

    private nonisolated static func run(_ tool: String, _ arguments: String...) throws {
        let process = try Process.run(URL(fileURLWithPath: tool), arguments: arguments)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CocoaError(.executableLoad) }
    }
}
