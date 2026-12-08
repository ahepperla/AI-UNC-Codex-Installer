import Foundation

struct CodexInstallation: Equatable, Sendable {
    var cliPath: String?
    var desktopAppPath: String?
    var version: String?

    var isCLIInstalled: Bool {
        cliPath != nil
    }

    var canLaunchCLI: Bool {
        isCLIInstalled
    }

    var isDesktopInstalled: Bool {
        desktopAppPath != nil
    }

    var isInstalled: Bool {
        isCLIInstalled || isDesktopInstalled
    }

    var executablePathsForCatalog: [String] {
        var paths: [String] = []
        if let cliPath {
            paths.append(cliPath)
        }
        if let desktopAppPath {
            paths.append(
                URL(fileURLWithPath: desktopAppPath, isDirectory: true)
                    .appendingPathComponent("Contents/Resources/codex")
                    .path
            )
        }
        return paths
    }
}

final class CodexLocator: @unchecked Sendable {
    static let desktopAppBundleNames = ["ChatGPT.app", "Codex.app"]

    static func commonCLIPaths(home: String = NSHomeDirectory()) -> [String] {
        [
            "/usr/local/bin/codex",
            "/opt/homebrew/bin/codex",
            "\(home)/.local/bin/codex"
        ]
    }

    private let runner: ProcessRunner
    private let fileManager: FileManager

    init(runner: ProcessRunner = ProcessRunner(), fileManager: FileManager = .default) {
        self.runner = runner
        self.fileManager = fileManager
    }

    func detectInstallation() async -> CodexInstallation {
        async let cliPath = findCLIPath()
        async let appPath = findDesktopAppPath()
        let detectedCLI = await cliPath
        let detectedApp = await appPath
        let version = await findVersion(cliPath: detectedCLI, desktopAppPath: detectedApp)

        return CodexInstallation(
            cliPath: detectedCLI,
            desktopAppPath: detectedApp,
            version: version
        )
    }

    private func findCLIPath() async -> String? {
        let home = fileManager.homeDirectoryForCurrentUser.path
        if let path = Self.commonCLIPaths(home: home).first(where: { isUsableCLIPath($0) }) {
            return path
        }

        if let path = await findCLIPathFromLoginShell() {
            return path
        }

        guard fileManager.isExecutableFile(atPath: "/usr/bin/which"),
              let result = try? await runner.run(executable: "/usr/bin/which", arguments: ["codex"]),
              result.succeeded else {
            return nil
        }

        let path = result.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        return isUsableCLIPath(path) ? path : nil
    }

    private func findCLIPathFromLoginShell() async -> String? {
        guard fileManager.isExecutableFile(atPath: "/bin/zsh"),
              let result = try? await runner.run(executable: "/bin/zsh", arguments: ["-lc", "command -v codex"]),
              result.succeeded else {
            return nil
        }

        // Scan from the last line in case shell startup scripts printed banners to stdout.
        let candidates = result.standardOutput
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.hasPrefix("/") }
            .reversed()

        return candidates.first(where: { isUsableCLIPath($0) })
    }

    private func isUsableCLIPath(_ path: String) -> Bool {
        guard !path.isEmpty, fileManager.isExecutableFile(atPath: path) else {
            return false
        }

        return !isDesktopBundledCLIPath(path)
    }

    private func isDesktopBundledCLIPath(_ path: String) -> Bool {
        let rawPath = path.lowercased()
        let resolvedPath = URL(fileURLWithPath: path).resolvingSymlinksInPath().path.lowercased()
        return [rawPath, resolvedPath].contains { candidate in
            candidate.contains(".app/contents/resources/codex")
        }
    }

    private func findDesktopAppPath() async -> String? {
        let applicationDirectories = [
            "/Applications",
            fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path
        ]

        for directory in applicationDirectories {
            for appBundleName in Self.desktopAppBundleNames {
                let canonicalPath = "\(directory)/\(appBundleName)"
                if isUsableDesktopAppPath(canonicalPath) {
                    return canonicalPath
                }
            }

            guard let applications = try? fileManager.contentsOfDirectory(atPath: directory) else {
                continue
            }

            if let appPath = applications
                .filter({ appName in
                    Self.desktopAppBundleNames.contains {
                        appName.localizedCaseInsensitiveCompare($0) == .orderedSame
                    }
                })
                .map({ "\(directory)/\($0)" })
                .first(where: { isUsableDesktopAppPath($0) }) {
                return appPath
            }
        }

        guard fileManager.isExecutableFile(atPath: "/usr/bin/mdfind") else {
            return nil
        }

        for appBundleName in Self.desktopAppBundleNames {
            guard let result = try? await runner.run(
                executable: "/usr/bin/mdfind",
                arguments: ["kMDItemFSName == '\(appBundleName)'c"]
            ), result.succeeded else {
                continue
            }

            if let path = result.standardOutput
                .components(separatedBy: .newlines)
                .map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) })
                .first(where: { isUsableDesktopAppPath($0) }) {
                return path
            }
        }

        return nil
    }

    private func isUsableDesktopAppPath(_ path: String) -> Bool {
        guard !path.isEmpty else { return false }

        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        let lowercased = standardized.lowercased()
        if lowercased.contains("/.trash/") ||
            lowercased.hasPrefix("/volumes/") ||
            lowercased.contains(".previous-") ||
            lowercased.contains(".installing-") {
            return false
        }

        let infoPlistPath = URL(fileURLWithPath: standardized, isDirectory: true)
            .appendingPathComponent("Contents/Info.plist")
            .path
        return fileManager.fileExists(atPath: infoPlistPath)
    }

    private func findVersion(cliPath: String?, desktopAppPath: String?) async -> String? {
        if let cliPath {
            for arguments in [["--version"], ["version"], ["-V"]] {
                guard let result = try? await runner.run(executable: cliPath, arguments: arguments),
                      result.succeeded else {
                    continue
                }
                if let text = result.combinedOutput
                    .split(separator: "\n")
                    .map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) })
                    .first(where: { !$0.isEmpty }) {
                    return text
                }
            }
        }

        if let desktopAppPath {
            let appURL = URL(fileURLWithPath: desktopAppPath)
            let infoURL = appURL.appendingPathComponent("Contents/Info.plist")
            if let version = Bundle(url: appURL)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                return "\(desktopDisplayName(for: desktopAppPath)) \(version)"
            }
            if let dictionary = NSDictionary(contentsOf: infoURL),
               let version = dictionary["CFBundleShortVersionString"] as? String {
                return "\(desktopDisplayName(for: desktopAppPath)) \(version)"
            }
        }

        return nil
    }

    private func desktopDisplayName(for path: String) -> String {
        let appName = URL(fileURLWithPath: path)
            .deletingPathExtension()
            .lastPathComponent
        return appName.isEmpty ? "Desktop app" : "\(appName) Desktop"
    }
}
