import Darwin
import Foundation

struct LaunchAgentStatus: Sendable {
    var plistExists: Bool
    var helperScriptExists: Bool
    var loaded: Bool
    var environmentVariableSet: Bool
}

struct LaunchAgentOperationResult: Sendable {
    var succeeded: Bool
    var message: String
}

final class LaunchAgentManager: @unchecked Sendable {
    let label = "edu.unc.codex.env"
    let environmentKey = KeychainManager.serviceName

    private let codexHome: CodexHomeLocation
    private let fileManager: FileManager
    private let runner: ProcessRunner

    init(
        fileManager: FileManager = .default,
        runner: ProcessRunner = ProcessRunner(),
        codexHome: CodexHomeLocation? = nil
    ) {
        self.codexHome = codexHome ?? CodexHomeLocation.resolve(fileManager: fileManager)
        self.fileManager = fileManager
        self.runner = runner
    }

    var supportDirectory: URL {
        codexHome.directoryURL.appendingPathComponent("unc", isDirectory: true)
    }

    var helperScriptURL: URL {
        supportDirectory.appendingPathComponent("load_unc_codex_env.sh")
    }

    var launchAgentsDirectory: URL {
        fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
    }

    var plistURL: URL {
        launchAgentsDirectory.appendingPathComponent("\(label).plist")
    }

    @discardableResult
    func installFiles() throws -> Bool {
        try fileManager.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: launchAgentsDirectory, withIntermediateDirectories: true)

        try writeIfChanged(Data(helperScriptContents.utf8), to: helperScriptURL, permissions: 0o700)

        let plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": ["/bin/zsh", helperScriptURL.path],
            "RunAtLoad": true,
            "StandardOutPath": supportDirectory.appendingPathComponent("launchagent.out.log").path,
            "StandardErrorPath": supportDirectory.appendingPathComponent("launchagent.err.log").path
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        return try writeIfChanged(plistData, to: plistURL, permissions: 0o644)
    }

    func loadImmediately(apiKey: String? = nil, forceRebootstrap: Bool = false) async -> LaunchAgentOperationResult {
        guard fileManager.fileExists(atPath: plistURL.path) else {
            return LaunchAgentOperationResult(succeeded: false, message: "LaunchAgent plist is not installed.")
        }

        let trimmed = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        let expectedKey = (trimmed?.isEmpty == false) ? trimmed : nil

        do {
            if let expectedKey {
                try await setGUIEnvironment(expectedKey)
            }

            try await loadOrKickstartAgent(forceRebootstrap: forceRebootstrap)

            var ready = await waitForReady(expectedValue: expectedKey)
            if let expectedKey, ready.loaded, !ready.matches {
                try await setGUIEnvironment(expectedKey)
                ready = await waitForReady(expectedValue: expectedKey, timeoutSeconds: 3)
            }

            if ready.loaded && ready.matches {
                if let value = ready.value { syncProcessEnvironment(value) }
                return LaunchAgentOperationResult(
                    succeeded: true,
                    message: "LaunchAgent loaded and GUI environment variable is updated."
                )
            }

            var failures: [String] = []
            if !ready.loaded { failures.append("launchctl does not report \(label) as loaded.") }
            if !ready.matches {
                failures.append(
                    expectedKey != nil
                        ? "launchctl getenv did not match the updated \(environmentKey) value."
                        : "launchctl getenv did not report \(environmentKey)."
                )
            }
            return LaunchAgentOperationResult(succeeded: false, message: failures.joined(separator: "\n"))
        } catch {
            return LaunchAgentOperationResult(succeeded: false, message: error.localizedDescription)
        }
    }

    func reload(apiKey: String? = nil) async -> LaunchAgentOperationResult {
        do {
            let plistChanged = try installFiles()
            try await unsetGUIEnvironment()

            let result = await loadImmediately(apiKey: nil, forceRebootstrap: plistChanged)
            if result.succeeded { return result }

            if let apiKey, !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return await loadImmediately(apiKey: apiKey, forceRebootstrap: false)
            }
            return result
        } catch {
            return LaunchAgentOperationResult(succeeded: false, message: error.localizedDescription)
        }
    }

    func removeInstallation() async throws {
        await unloadIfLoaded()
        _ = try? await unsetGUIEnvironment()
        for url in [plistURL, helperScriptURL] where fileManager.fileExists(atPath: url.path) {
            try fileManager.removeItem(at: url)
        }
    }

    func status() async -> LaunchAgentStatus {
        async let loaded = isLoaded()
        async let envValue = currentEnvironmentValue()
        return LaunchAgentStatus(
            plistExists: fileManager.fileExists(atPath: plistURL.path),
            helperScriptExists: fileManager.fileExists(atPath: helperScriptURL.path),
            loaded: await loaded,
            environmentVariableSet: await envValue != nil
        )
    }

    func currentEnvironmentValue() async -> String? {
        guard let result = try? await launchctl("getenv", environmentKey), result.succeeded else {
            return nil
        }
        let value = result.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private var guiDomain: String { "gui/\(getuid())" }
    private var serviceTarget: String { "\(guiDomain)/\(label)" }

    private var helperScriptContents: String {
        """
        #!/bin/zsh
        set -eu

        KEY="$(/usr/bin/security find-generic-password -s "\(environmentKey)" -a "$(/usr/bin/id -un)" -w 2>/dev/null || true)"
        if [ -z "$KEY" ]; then
          exit 1
        fi

        /bin/launchctl setenv \(environmentKey) "$KEY"
        """
    }

    @discardableResult
    private func writeIfChanged(_ data: Data, to url: URL, permissions: Int) throws -> Bool {
        let changed = (try? Data(contentsOf: url)) != data
        if changed { try data.write(to: url, options: .atomic) }
        try fileManager.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
        return changed
    }

    private func launchctl(_ arguments: String...) async throws -> ProcessResult {
        try await runner.run(executable: "/bin/launchctl", arguments: arguments)
    }

    private func setGUIEnvironment(_ value: String) async throws {
        let result = try await launchctl("setenv", environmentKey, value)
        guard result.succeeded else {
            throw LaunchAgentError.commandFailed("Could not update \(environmentKey) in the GUI environment:\n\(result.combinedOutput)")
        }
        syncProcessEnvironment(value)
    }

    private func unsetGUIEnvironment() async throws {
        let result = try await launchctl("unsetenv", environmentKey)
        syncProcessEnvironment(nil)
        guard result.succeeded else {
            throw LaunchAgentError.commandFailed("Could not clear \(environmentKey) from the GUI environment:\n\(result.combinedOutput)")
        }
    }

    private func syncProcessEnvironment(_ value: String?) {
        if let value, !value.isEmpty {
            Darwin.setenv(environmentKey, value, 1)
        } else {
            Darwin.unsetenv(environmentKey)
        }
    }

    private func loadOrKickstartAgent(forceRebootstrap: Bool) async throws {
        let loaded = await isLoaded()
        if loaded && !forceRebootstrap, (try await launchctl("kickstart", "-k", serviceTarget)).succeeded {
            return
        }

        if loaded { await unloadIfLoaded() }

        _ = try? await launchctl("enable", serviceTarget)
        let bootstrap = try await launchctl("bootstrap", guiDomain, plistURL.path)
        if bootstrap.succeeded { return }

        if await isLoaded(), (try await launchctl("kickstart", "-k", serviceTarget)).succeeded {
            return
        }

        throw LaunchAgentError.commandFailed("LaunchAgent could not be loaded:\n\(bootstrap.combinedOutput)")
    }

    private func unloadIfLoaded() async {
        guard await isLoaded() else { return }
        _ = try? await launchctl("bootout", serviceTarget)
        if await waitUntilUnloaded(timeoutSeconds: 3) { return }
        if fileManager.fileExists(atPath: plistURL.path) {
            _ = try? await launchctl("bootout", guiDomain, plistURL.path)
            _ = await waitUntilUnloaded(timeoutSeconds: 2)
        }
    }

    private func waitUntilUnloaded(timeoutSeconds: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if !(await isLoaded()) { return true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return !(await isLoaded())
    }

    private func isLoaded() async -> Bool {
        (try? await launchctl("print", serviceTarget))?.succeeded == true
    }

    private func waitForReady(
        expectedValue: String?,
        timeoutSeconds: TimeInterval = 10
    ) async -> (loaded: Bool, value: String?, matches: Bool) {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while true {
            async let loaded = isLoaded()
            async let value = currentEnvironmentValue()
            let isLoadedNow = await loaded
            let valueNow = await value
            let matches = expectedValue.map { valueNow == $0 } ?? (valueNow != nil)
            if (isLoadedNow && matches) || Date() >= deadline {
                return (isLoadedNow, valueNow, matches)
            }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
    }
}

private enum LaunchAgentError: LocalizedError {
    case commandFailed(String)
    var errorDescription: String? {
        switch self {
        case .commandFailed(let message): return message
        }
    }
}
