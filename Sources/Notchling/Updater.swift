import Foundation
#if canImport(AppKit)
import AppKit
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct UpdateError: Error, Sendable {
    var message: String
    init(_ message: String) { self.message = message }
}

struct UpdateRelease: Equatable, Sendable {
    var build: Int
    var title: String
    var download: URL
}

/// Keeps Notchling up to date from the repo's GitHub Releases. Every push to
/// `main` publishes a release called `build-N` with Notchling.zip attached.
/// The app compares N with its own CFBundleVersion, and when you click Update
/// it swaps itself out and relaunches.
@MainActor
final class Updater: ObservableObject {
    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(UpdateRelease)
        case installing(String)
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var lastCheck: Date?

    let currentBuild: Int
    let repo: String?
    weak var alerts: AlertCenter?

    private var loop: Task<Void, Never>?
    private var announcedBuild = 0

    init(bundle: Bundle = .main) {
        let info = bundle.infoDictionary ?? [:]
        currentBuild = Int((info["CFBundleVersion"] as? String) ?? "") ?? 0
        let configured = (info["NotchlingUpdateRepo"] as? String) ?? ""
        repo = configured.isEmpty ? nil : configured
    }

    var versionText: String {
        currentBuild > 0 ? "build \(currentBuild)" : "a development build"
    }

    var availableRelease: UpdateRelease? {
        if case .available(let release) = state { return release }
        return nil
    }

    /// Why this copy can't update itself, if it can't.
    var blocker: String? {
        let app = Bundle.main.bundleURL
        if app.pathExtension != "app" || repo == nil {
            return "Updates work in Notchling.app, not when running with swift run."
        }
        if app.path.contains("/AppTranslocation/") {
            return "Move Notchling.app into your Applications folder, then open it from there to enable updates."
        }
        let folder = app.deletingLastPathComponent().path
        if !FileManager.default.isWritableFile(atPath: folder) {
            return "Notchling can't write to \(folder), so it can't replace itself."
        }
        return nil
    }

    /// Checks shortly after launch and then every six hours.
    func start() {
        guard repo != nil, Bundle.main.bundleURL.pathExtension == "app" else { return }
        loop = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            while !Task.isCancelled {
                guard let self else { return }
                await self.check()
                try? await Task.sleep(nanoseconds: 6 * 3600 * 1_000_000_000)
            }
        }
    }

    func check() async {
        guard let repo else {
            state = .failed(blocker ?? "No update source is set.")
            return
        }
        if case .installing = state { return }
        state = .checking

        let result = await UpdateFeed.latest(repo: repo)
        lastCheck = Date()
        switch result {
        case .failure(let error):
            state = .failed(error.message)
        case .success(let release) where release.build > currentBuild:
            state = .available(release)
            // Only nag for real releases; a local development build (0) just shows it in Settings.
            if currentBuild > 0 && release.build != announcedBuild {
                announcedBuild = release.build
                alerts?.post(NotchAlert(
                    id: "update",
                    kind: .update,
                    title: "Update ready · build \(release.build)",
                    subtitle: release.title.isEmpty ? "Click to install" : "Click to install · \(release.title)",
                    symbol: "arrow.down.circle.fill"
                ))
            }
        case .success:
            state = .upToDate
        }
    }

    func install() {
        guard let release = availableRelease else { return }
        if let blocker {
            state = .failed(blocker)
            return
        }
        alerts?.resolve("update")
        state = .installing("Downloading build \(release.build)…")
        let app = Bundle.main.bundleURL

        Task {
            switch await UpdateInstaller.prepare(release: release, replacing: app) {
            case .failure(let error):
                state = .failed(error.message)
            case .success(let staged):
                state = .installing("Restarting…")
                if UpdateInstaller.launchSwap(newApp: staged, oldApp: app) {
                    #if canImport(AppKit)
                    NSApp.terminate(nil)
                    #endif
                } else {
                    state = .failed("Couldn't start the installer.")
                }
            }
        }
    }
}

// MARK: - Reading the latest release

enum UpdateFeed {
    static func latest(repo: String) async -> Result<UpdateRelease, UpdateError> {
        guard let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else {
            return .failure(UpdateError("The update source looks wrong: \(repo)"))
        }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Notchling", forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 404 { return .failure(UpdateError("No releases have been published yet.")) }
            guard status == 200, let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                return .failure(UpdateError("GitHub answered with error \(status)."))
            }
            guard let release = parse(json) else {
                return .failure(UpdateError("The latest release has no Notchling.zip attached."))
            }
            return .success(release)
        } catch {
            return .failure(UpdateError("Couldn't reach GitHub."))
        }
    }

    /// Releases are tagged "build-N" and carry Notchling.zip.
    static func parse(_ json: [String: Any]) -> UpdateRelease? {
        guard let tag = json["tag_name"] as? String, tag.hasPrefix("build-"),
              let build = Int(tag.dropFirst("build-".count)) else { return nil }
        let assets = (json["assets"] as? [[String: Any]]) ?? []
        guard let asset = assets.first(where: { ($0["name"] as? String) == "Notchling.zip" }),
              let link = asset["browser_download_url"] as? String,
              let download = URL(string: link) else { return nil }
        return UpdateRelease(build: build, title: (json["name"] as? String) ?? "", download: download)
    }
}

// MARK: - Installing

enum UpdateInstaller {
    /// Downloads and unpacks the new app next to the current one, and checks it.
    static func prepare(release: UpdateRelease, replacing app: URL) async -> Result<URL, UpdateError> {
        let fm = FileManager.default
        let staging = app.deletingLastPathComponent().appendingPathComponent(".Notchling-update-\(release.build)")
        try? fm.removeItem(at: staging)
        do {
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        } catch {
            return .failure(UpdateError("Couldn't make a folder for the update."))
        }

        let zip = staging.appendingPathComponent("Notchling.zip")
        do {
            let (temporary, response) = try await URLSession.shared.download(from: release.download)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                return .failure(UpdateError("The download failed."))
            }
            try fm.moveItem(at: temporary, to: zip)
        } catch {
            return .failure(UpdateError("The download failed."))
        }

        // ditto keeps the app's permissions and signature intact.
        let unzip = await Task.detached { Shell.run("/usr/bin/ditto", ["-x", "-k", zip.path, staging.path]) }.value
        let newApp = staging.appendingPathComponent("Notchling.app")
        guard unzip.status == 0, fm.fileExists(atPath: newApp.path) else {
            return .failure(UpdateError("Couldn't unpack the update."))
        }

        let expectedID = Bundle.main.bundleIdentifier ?? "dev.notchling.app"
        guard Bundle(url: newApp)?.bundleIdentifier == expectedID else {
            return .failure(UpdateError("The download doesn't look like Notchling."))
        }
        let verify = await Task.detached { Shell.run("/usr/bin/codesign", ["--verify", "--deep", newApp.path]) }.value
        guard verify.status == 0 else {
            return .failure(UpdateError("The update's signature didn't check out, so it wasn't installed."))
        }
        _ = await Task.detached { Shell.run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", newApp.path]) }.value
        return .success(newApp)
    }

    /// Starts a tiny script that waits for Notchling to quit, swaps the app
    /// (putting the old one back if anything fails) and opens the new one.
    static func launchSwap(newApp: URL, oldApp: URL) -> Bool {
        let staging = newApp.deletingLastPathComponent()
        let script = staging.appendingPathComponent("swap.sh")
        let body = """
        #!/bin/sh
        pid="$1"; old="$2"; new="$3"; staging="$4"
        i=0
        while kill -0 "$pid" 2>/dev/null && [ "$i" -lt 150 ]; do sleep 0.2; i=$((i+1)); done
        backup="$old.previous"
        rm -rf "$backup"
        if mv "$old" "$backup"; then
          if mv "$new" "$old"; then
            rm -rf "$backup"
          else
            mv "$backup" "$old"
          fi
        fi
        rm -rf "$staging"
        open "$old"
        """
        do {
            try body.write(to: script, atomically: true, encoding: .utf8)
        } catch {
            return false
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            script.path,
            String(ProcessInfo.processInfo.processIdentifier),
            oldApp.path,
            newApp.path,
            staging.path,
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            return true
        } catch {
            return false
        }
    }
}
