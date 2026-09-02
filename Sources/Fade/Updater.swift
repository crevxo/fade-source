import Foundation
import Observation
import AppKit

/// Checks GitHub Releases once per launch and, only if asked, swaps the app on
/// disk for a newer one. Nothing is downloaded until the user presses Update,
/// and any failure along the way is silent — an update check is a courtesy, not
/// something the app depends on to run.
@MainActor
@Observable
final class Updater {
    static let shared = Updater()

    struct Release: Sendable {
        let version: String
        let downloadURL: URL
    }

    private(set) var available: Release?
    private(set) var isInstalling = false
    private(set) var failureMessage: String?
    private var hasChecked = false

    private static let repository = "crevxo/fade"

    private init() {
        let marker = Self.failureMarkerURL
        if FileManager.default.fileExists(atPath: marker.path) {
            failureMessage = "The update couldn't be installed. Fade kept the previous version."
            try? FileManager.default.removeItem(at: marker)
        }
    }

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    // MARK: - Checking

    /// Safe to call more than once; only the first call does anything.
    func checkOnce() {
        guard !hasChecked else { return }
        hasChecked = true
        Task { await check() }
    }

    private func check() async {
        guard let endpoint = URL(string: "https://api.github.com/repos/\(Self.repository)/releases/latest") else {
            return
        }
        var request = URLRequest(url: endpoint, timeoutInterval: 10)
        // GitHub rejects API calls with no User-Agent. It identifies the app, not you.
        request.setValue("Fade", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              let payload = try? JSONDecoder().decode(GitHubRelease.self, from: data) else { return }

        let version = payload.tagName.hasPrefix("v")
            ? String(payload.tagName.dropFirst())
            : payload.tagName
        let expectedNames = ["fade-\(version).zip", "fade.zip"]
        guard Self.isNewer(version, than: currentVersion),
              let asset = payload.assets.first(where: { expectedNames.contains($0.name.lowercased()) }),
              let downloadURL = URL(string: asset.browserDownloadURL) else { return }
        available = Release(version: version, downloadURL: downloadURL)
    }

    func dismiss() {
        available = nil
    }

    func dismissFailure() {
        failureMessage = nil
    }

    /// Numeric component-wise compare, so 1.10 correctly beats 1.9.
    static func isNewer(_ candidate: String, than current: String) -> Bool {
        let new = candidate.split(separator: ".").map { Int($0) ?? 0 }
        let old = current.split(separator: ".").map { Int($0) ?? 0 }
        for index in 0..<max(new.count, old.count) {
            let a = index < new.count ? new[index] : 0
            let b = index < old.count ? old[index] : 0
            if a != b { return a > b }
        }
        return false
    }

    // MARK: - Installing

    func install() {
        guard let release = available, !isInstalling else { return }
        isInstalling = true
        Task { await performInstall(release) }
    }

    private func performInstall(_ release: Release) async {
        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("Fade-update-\(UUID().uuidString)", isDirectory: true)

        func abandon() {
            try? FileManager.default.removeItem(at: staging)
            isInstalling = false
        }

        guard let (downloaded, response) = try? await URLSession.shared.download(from: release.downloadURL),
              let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            return abandon()
        }

        let bundleID = Bundle.main.bundleIdentifier ?? ""
        let unpacked = await Task.detached(priority: .userInitiated) {
            Self.prepare(downloaded: downloaded,
                         staging: staging,
                         expectedVersion: release.version,
                         bundleIdentifier: bundleID)
        }.value
        guard let unpacked else {
            return abandon()
        }

        // The running binary can't overwrite itself, so hand the swap to a script
        // that waits for this process to exit first.
        guard let script = writeSwapScript(staging: staging,
                                           source: unpacked,
                                           destination: Bundle.main.bundleURL,
                                           failureMarker: Self.failureMarkerURL) else {
            return abandon()
        }

        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/bash")
        helper.arguments = [script.path, String(ProcessInfo.processInfo.processIdentifier)]
        guard (try? helper.run()) != nil else { return abandon() }

        NSApp.terminate(nil)
    }

    /// A bundle we're about to install over the live app is worth looking at
    /// first. This catches a truncated or mis-packaged zip — it is not a
    /// security check, and it can't be: the download is unsigned.
    nonisolated private static func prepare(downloaded: URL,
                                            staging: URL,
                                            expectedVersion: String,
                                            bundleIdentifier: String) -> URL? {
        let files = FileManager.default
        guard (try? files.createDirectory(at: staging, withIntermediateDirectories: true)) != nil else {
            return nil
        }
        let archive = staging.appendingPathComponent("update.zip")
        guard (try? files.moveItem(at: downloaded, to: archive)) != nil,
              run("/usr/bin/ditto", ["-x", "-k", archive.path, staging.path]),
              let unpacked = firstApp(in: staging),
              isWellFormed(unpacked,
                           expectedVersion: expectedVersion,
                           bundleIdentifier: bundleIdentifier) else { return nil }
        return unpacked
    }

    nonisolated private static func isWellFormed(_ app: URL,
                                                  expectedVersion: String,
                                                  bundleIdentifier: String) -> Bool {
        let plistURL = app.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil)
                as? [String: Any],
              let identifier = plist["CFBundleIdentifier"] as? String,
              identifier == bundleIdentifier,
              let version = plist["CFBundleShortVersionString"] as? String,
              version == expectedVersion,
              let executable = plist["CFBundleExecutable"] as? String else { return false }
        let binary = app.appendingPathComponent("Contents/MacOS/\(executable)")
        return FileManager.default.isExecutableFile(atPath: binary.path)
    }

    nonisolated private static func firstApp(in directory: URL) -> URL? {
        guard let walker = FileManager.default.enumerator(at: directory,
                                                          includingPropertiesForKeys: nil) else { return nil }
        for case let url as URL in walker where url.pathExtension == "app" { return url }
        return nil
    }

    @discardableResult
    nonisolated private static func run(_ launchPath: String, _ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = arguments
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    /// Moves the old app aside rather than deleting it, so a failed copy leaves
    /// the user with a working app instead of none at all.
    private func writeSwapScript(staging: URL,
                                 source: URL,
                                 destination: URL,
                                 failureMarker: URL) -> URL? {
        let script = """
        #!/bin/bash
        pid="$1"
        staging=\(shellQuoted(staging.path))
        source=\(shellQuoted(source.path))
        destination=\(shellQuoted(destination.path))
        failure_marker=\(shellQuoted(failureMarker.path))
        backup="$staging/previous.app"

        fail() {
            mkdir -p "$(dirname "$failure_marker")"
            printf 'failed\n' > "$failure_marker"
        }

        # Wait for Fade to actually exit before touching its bundle.
        for _ in $(seq 1 300); do
            kill -0 "$pid" 2>/dev/null || break
            sleep 0.1
        done

        if kill -0 "$pid" 2>/dev/null; then
            fail
            rm -rf "$staging"
            exit 1
        fi

        installed=0
        if mv "$destination" "$backup" 2>/dev/null; then
            if /usr/bin/ditto "$source" "$destination"; then
                installed=1
            else
                rm -rf "$destination"
                mv "$backup" "$destination"
            fi
        fi

        if [ "$installed" -eq 0 ]; then
            fail
        fi

        if [ -d "$destination" ]; then
            /usr/bin/open "$destination"
        fi
        sleep 2
        rm -rf "$staging"
        """
        let url = staging.appendingPathComponent("swap.sh")
        guard (try? script.write(to: url, atomically: true, encoding: .utf8)) != nil else { return nil }
        return url
    }

    private func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    nonisolated private static var failureMarkerURL: URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Fade/update-failed")
    }
}

// MARK: - GitHub payload

private struct GitHubRelease: Decodable {
    let tagName: String
    let assets: [Asset]

    struct Asset: Decodable {
        let name: String
        let browserDownloadURL: String

        enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadURL = "browser_download_url"
        }
    }

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case assets
    }
}
