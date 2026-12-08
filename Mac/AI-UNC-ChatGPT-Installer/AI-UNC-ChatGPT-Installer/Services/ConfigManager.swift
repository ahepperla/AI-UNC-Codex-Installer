import Foundation

struct CodexHomeLocation: Equatable, Sendable {
    static let environmentVariableName = "CODEX_HOME"

    var directoryURL: URL
    var source: String

    var usesEnvironmentVariable: Bool { source == Self.environmentVariableName }

    var description: String {
        usesEnvironmentVariable ? "\(Self.environmentVariableName): \(directoryURL.path)" : "Default: \(directoryURL.path)"
    }

    static func resolve(
        fileManager: FileManager = .default,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> CodexHomeLocation {
        if let rawPath = environment[environmentVariableName]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawPath.isEmpty {
            let expanded = NSString(string: rawPath).expandingTildeInPath
            let url = expanded.hasPrefix("/")
                ? URL(fileURLWithPath: expanded, isDirectory: true)
                : fileManager.homeDirectoryForCurrentUser.appendingPathComponent(expanded, isDirectory: true)
            return CodexHomeLocation(directoryURL: url.standardizedFileURL, source: environmentVariableName)
        }

        return CodexHomeLocation(
            directoryURL: fileManager.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true),
            source: "default"
        )
    }
}

struct ConfigBackupResult: Sendable {
    var backupURL: URL?
    var message: String
}

final class ConfigManager: @unchecked Sendable {
    let codexHome: CodexHomeLocation
    let configDirectory: URL
    let configURL: URL
    let supportDirectory: URL
    let modelCatalogURL: URL

    private let fileManager: FileManager
    private let runner: ProcessRunner

    init(
        fileManager: FileManager = .default,
        runner: ProcessRunner = ProcessRunner(),
        codexHome: CodexHomeLocation? = nil
    ) {
        self.fileManager = fileManager
        self.runner = runner
        let resolved = codexHome ?? CodexHomeLocation.resolve(fileManager: fileManager)
        self.codexHome = resolved
        self.configDirectory = resolved.directoryURL
        self.configURL = configDirectory.appendingPathComponent("config.toml")
        self.supportDirectory = configDirectory.appendingPathComponent("unc", isDirectory: true)
        self.modelCatalogURL = supportDirectory.appendingPathComponent("model-catalog.json")
    }

    var configExists: Bool {
        fileManager.fileExists(atPath: configURL.path)
    }

    func availableBackups() -> [URL] {
        guard let contents = try? fileManager.contentsOfDirectory(
            at: configDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        return contents
            .filter { $0.lastPathComponent.hasPrefix("config.toml.backup.") }
            .sorted { lhs, rhs in
                let lhsDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let rhsDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return lhsDate > rhsDate
            }
    }

    func backupExistingConfigIfNeeded() throws -> ConfigBackupResult {
        guard configExists else {
            try fileManager.createDirectory(at: configDirectory, withIntermediateDirectories: true)
            return ConfigBackupResult(backupURL: nil, message: "No existing Codex config was found.")
        }

        let backupURL = uniqueArchiveURL(prefix: "config.toml.backup")
        try fileManager.copyItem(at: configURL, to: backupURL)
        return ConfigBackupResult(backupURL: backupURL, message: "Backed up existing config to \(backupURL.path).")
    }

    func writeFreshConfig(
        storageMode: APIKeyStorageMode,
        plaintextAPIKey: String? = nil,
        model: String = RecommendedConfig.uncCodex.recommendedModel,
        reasoningEffort: CodexReasoningEffort? = RecommendedConfig.uncCodex.reasoningEffort,
        extraCodexPaths: [String] = []
    ) async throws {
        try fileManager.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        let modelCatalogPath = try await writeModelCatalog(extraCodexPaths: extraCodexPaths) ? modelCatalogURL.path : nil
        try renderAndWriteConfig(
            storageMode: storageMode,
            plaintextAPIKey: plaintextAPIKey,
            model: model,
            reasoningEffort: reasoningEffort,
            modelCatalogPath: modelCatalogPath
        )
    }

    @discardableResult
    func refreshModelCatalogIfNeeded(extraCodexPaths: [String] = []) async -> Bool {
        let summary = readSummary()
        guard summary.exists,
              summary.provider == RecommendedConfig.uncCodex.recommendedProvider,
              summary.endpoint == RecommendedConfig.uncCodex.endpoint,
              summary.modelCatalogPath == nil || !summary.modelCatalogExists,
              let activeModel = summary.model else {
            return false
        }

        let mode: APIKeyStorageMode
        let token: String?
        if summary.usesPlaintextBearerToken, let plaintext = readPlaintextBearerToken(), !plaintext.isEmpty {
            mode = .plaintextConfig
            token = plaintext
        } else if summary.usesEnvironmentKey {
            mode = .keychain
            token = nil
        } else {
            return false
        }

        do {
            guard try await writeModelCatalog(extraCodexPaths: extraCodexPaths) else { return false }
            try renderAndWriteConfig(
                storageMode: mode,
                plaintextAPIKey: token,
                model: activeModel,
                reasoningEffort: summary.reasoningEffort.flatMap(CodexReasoningEffort.init(rawValue:)),
                modelCatalogPath: modelCatalogURL.path
            )
            return true
        } catch {
            return false
        }
    }

    func restoreBackup(from backupURL: URL) throws -> ConfigBackupResult {
        try fileManager.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        guard fileManager.fileExists(atPath: backupURL.path) else {
            throw ConfigManagerError.backupMissing(backupURL.path)
        }

        let currentBackup = try backupExistingConfigIfNeeded()
        let data = try Data(contentsOf: backupURL)
        try writeConfigAtomically(data, permissions: nil)
        return currentBackup
    }

    func uninstallUNCConfig() throws -> ConfigBackupResult {
        try fileManager.createDirectory(at: configDirectory, withIntermediateDirectories: true)

        if let originalBackup = availableBackups().last {
            let currentBackup = try backupExistingConfigIfNeeded()
            try writeConfigAtomically(Data(contentsOf: originalBackup), permissions: nil)
            return ConfigBackupResult(backupURL: currentBackup.backupURL, message: "Restored \(originalBackup.lastPathComponent).")
        }

        guard configExists else {
            return ConfigBackupResult(backupURL: nil, message: "No Codex config was present.")
        }

        let removedURL = uniqueArchiveURL(prefix: "config.toml.removed")
        try fileManager.moveItem(at: configURL, to: removedURL)
        return ConfigBackupResult(
            backupURL: removedURL,
            message: "No prior backup was available. Moved current config to \(removedURL.path)."
        )
    }

    func removeInstallerSupportFiles() throws {
        if fileManager.fileExists(atPath: supportDirectory.path) {
            try fileManager.removeItem(at: supportDirectory)
        }
    }

    func readSummary() -> ConfigSummary {
        guard configExists, let contents = try? String(contentsOf: configURL, encoding: .utf8) else {
            return .missing(path: configURL.path)
        }

        let parsed = Self.parseTOML(contents)
        let provider = parsed.topLevel["model_provider"]
        let providerTable = parsed.providerTable(for: provider)
        let catalogPath = parsed.topLevel["model_catalog_json"]

        return ConfigSummary(
            exists: true,
            path: configURL.path,
            model: parsed.topLevel["model"],
            provider: provider,
            reasoningEffort: parsed.topLevel["model_reasoning_effort"],
            modelCatalogPath: catalogPath,
            modelCatalogExists: catalogPath.map { fileManager.fileExists(atPath: NSString(string: $0).expandingTildeInPath) } ?? false,
            endpoint: providerTable["base_url"],
            wireAPI: providerTable["wire_api"],
            usesEnvironmentKey: providerTable["env_key"] == KeychainManager.serviceName,
            usesPlaintextBearerToken: providerTable["experimental_bearer_token"]?.isEmpty == false
        )
    }

    func readPlaintextBearerToken() -> String? {
        guard configExists, let contents = try? String(contentsOf: configURL, encoding: .utf8) else {
            return nil
        }
        let parsed = Self.parseTOML(contents)
        return parsed.providerTable(for: parsed.topLevel["model_provider"])["experimental_bearer_token"]
    }

    private func renderAndWriteConfig(
        storageMode: APIKeyStorageMode,
        plaintextAPIKey: String?,
        model: String,
        reasoningEffort: CodexReasoningEffort?,
        modelCatalogPath: String?
    ) throws {
        let contents: String
        switch storageMode {
        case .keychain:
            contents = Self.keychainConfig(model: model, reasoningEffort: reasoningEffort, modelCatalogPath: modelCatalogPath)
        case .plaintextConfig:
            guard let plaintextAPIKey, !plaintextAPIKey.isEmpty else {
                throw ConfigManagerError.missingPlaintextAPIKey
            }
            contents = Self.plaintextConfig(apiKey: plaintextAPIKey, model: model, reasoningEffort: reasoningEffort, modelCatalogPath: modelCatalogPath)
        }
        try writeConfigAtomically(Data(contents.utf8), permissions: storageMode == .plaintextConfig ? 0o600 : nil)
    }

    private func writeConfigAtomically(_ data: Data, permissions: Int?) throws {
        let tempURL = configDirectory.appendingPathComponent(".config.toml.tmp.\(UUID().uuidString)")
        defer { try? fileManager.removeItem(at: tempURL) }

        let attributes: [FileAttributeKey: Any]? = permissions.map { [.posixPermissions: $0] }
        if !fileManager.createFile(atPath: tempURL.path, contents: data, attributes: attributes) {
            try data.write(to: tempURL, options: .atomic)
        }

        if fileManager.fileExists(atPath: configURL.path) {
            _ = try fileManager.replaceItemAt(configURL, withItemAt: tempURL)
        } else {
            try fileManager.moveItem(at: tempURL, to: configURL)
        }
        if let permissions {
            try fileManager.setAttributes([.posixPermissions: permissions], ofItemAtPath: configURL.path)
        }
    }

    private func writeModelCatalog(extraCodexPaths: [String]) async throws -> Bool {
        try fileManager.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
        guard let rawCatalogData = try? await readCurrentCodexCatalog(extraCodexPaths: extraCodexPaths),
              let data = try? Self.filteredModelCatalog(from: rawCatalogData) else {
            return false
        }
        try data.write(to: modelCatalogURL, options: .atomic)
        return true
    }

    private func readCurrentCodexCatalog(extraCodexPaths: [String]) async throws -> Data? {
        let home = fileManager.homeDirectoryForCurrentUser.path
        let desktopCandidates = CodexLocator.desktopAppBundleNames.flatMap {
            ["/Applications/\($0)/Contents/Resources/codex", "\(home)/Applications/\($0)/Contents/Resources/codex"]
        }
        let candidates = extraCodexPaths + CodexLocator.commonCLIPaths(home: home) + desktopCandidates
        guard let codexPath = candidates.first(where: { fileManager.isExecutableFile(atPath: $0) }) else {
            return nil
        }

        let tempCodexHome = fileManager.temporaryDirectory
            .appendingPathComponent("ai-unc-chatgpt-installer-codex-home-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: tempCodexHome, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: tempCodexHome) }

        var environment = ProcessInfo.processInfo.environment
        environment[CodexHomeLocation.environmentVariableName] = tempCodexHome.path

        let result = try await runner.run(executable: codexPath, arguments: ["debug", "models"], environment: environment)
        guard result.succeeded, !result.standardOutput.isEmpty else { return nil }
        return Data(result.standardOutput.utf8)
    }

    private static func filteredModelCatalog(from data: Data) throws -> Data {
        guard var catalog = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = catalog["models"] as? [[String: Any]] else {
            throw ConfigManagerError.invalidModelCatalog
        }

        var currentModelsByID: [String: [String: Any]] = [:]
        for model in models {
            guard let slug = model["slug"] as? String, currentModelsByID[slug] == nil else { continue }
            currentModelsByID[slug] = model
        }

        var filteredModels: [[String: Any]] = []
        for approvedModel in CodexModel.approvedCodexModels {
            let isSynthesized: Bool
            var model: [String: Any]
            if let currentModel = currentModelsByID[approvedModel.id] {
                model = currentModel
                isSynthesized = false
            } else if let template = catalogTemplate(for: approvedModel.id, currentModelsByID: currentModelsByID, fallback: models.first) {
                model = template
                isSynthesized = true
            } else {
                continue
            }

            model["slug"] = approvedModel.id
            model["display_name"] = approvedModel.label
            model["description"] = approvedModel.modelHelpText
            model["priority"] = filteredModels.count
            if let defaultEffort = approvedModel.defaultReasoningEffort {
                model["default_reasoning_level"] = defaultEffort.rawValue
                if isSynthesized || !(model["supported_reasoning_levels"] is [[String: Any]]) {
                    model["supported_reasoning_levels"] = approvedModel.catalogReasoningLevels
                }
            }
            if isSynthesized {
                model.removeValue(forKey: "availability_nux")
                model.removeValue(forKey: "upgrade")
            }
            filteredModels.append(model)
        }

        let valid = !filteredModels.isEmpty && filteredModels.allSatisfy {
            $0["default_reasoning_level"] is String && $0["supported_reasoning_levels"] is [[String: Any]]
        }
        guard valid else { throw ConfigManagerError.invalidModelCatalog }

        catalog["fetched_at"] = ISO8601DateFormatter().string(from: Date())
        catalog["models"] = filteredModels
        catalog["source"] = "AI @ UNC ChatGPT Installer filtered from Codex catalog"
        return try JSONSerialization.data(withJSONObject: catalog, options: [.prettyPrinted, .sortedKeys])
    }

    private static func catalogTemplate(
        for modelID: String,
        currentModelsByID: [String: [String: Any]],
        fallback: [String: Any]?
    ) -> [String: Any]? {
        let candidateIDs: [String]
        switch modelID {
        case "gpt-6.1-sol": candidateIDs = ["gpt-6-astra", "gpt-5.6-sol", "gpt-5.5"]
        case "gpt-6-luna": candidateIDs = ["gpt-5.6-luna", "gpt-6-astra", "gpt-5.6-sol"]
        default:
            guard modelID.hasPrefix("gpt-5.6-") else { return nil }
            candidateIDs = ["gpt-5.6-sol", "gpt-5.5"]
        }
        return candidateIDs.lazy.compactMap { currentModelsByID[$0] }.first ?? fallback
    }

    private func uniqueArchiveURL(prefix: String) -> URL {
        configDirectory.appendingPathComponent("\(prefix).\(Self.timestamp()).\(UUID().uuidString.lowercased())")
    }

    private struct ParsedTOML {
        var topLevel: [String: String] = [:]
        var sections: [String: [String: String]] = [:]

        func providerTable(for provider: String?) -> [String: String] {
            if let provider, let table = sections["model_providers.\(provider)"] { return table }
            return sections["model_providers.\(RecommendedConfig.uncCodex.recommendedProvider)"] ?? [:]
        }
    }

    private static func parseTOML(_ contents: String) -> ParsedTOML {
        var parsed = ParsedTOML()
        var currentSection: String?

        for rawLine in contents.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }

            if line.hasPrefix("["), let end = line.firstIndex(of: "]") {
                let section = line[line.index(after: line.startIndex)..<end].trimmingCharacters(in: .whitespaces)
                if !section.isEmpty { currentSection = section }
                continue
            }

            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty else { continue }
            let value = parseTOMLValue(line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces))

            if let currentSection {
                parsed.sections[currentSection, default: [:]][key] = value
            } else {
                parsed.topLevel[key] = value
            }
        }
        return parsed
    }

    private static func parseTOMLValue(_ raw: String) -> String {
        if raw.hasPrefix("\"") {
            var out = ""
            var escaped = false
            for ch in raw.dropFirst() {
                if escaped {
                    out.append(ch == "n" ? "\n" : ch == "r" ? "\r" : ch == "t" ? "\t" : ch)
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    return out
                } else {
                    out.append(ch)
                }
            }
            return out
        }
        if raw.hasPrefix("'") {
            let rest = raw.dropFirst()
            return String(rest.prefix(while: { $0 != "'" }))
        }
        return raw.split(separator: "#", maxSplits: 1).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? raw
    }

    private static func quote(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
    }

    private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        return formatter.string(from: Date())
    }

    private static func renderConfig(
        model: String,
        reasoningEffort: CodexReasoningEffort?,
        modelCatalogPath: String?,
        authLine: String
    ) -> String {
        var lines = [
            "model = \"\(quote(model))\"",
            "model_provider = \"\(RecommendedConfig.uncCodex.recommendedProvider)\""
        ]
        if let reasoningEffort { lines.append("model_reasoning_effort = \"\(reasoningEffort.rawValue)\"") }
        if let modelCatalogPath { lines.append("model_catalog_json = \"\(quote(modelCatalogPath))\"") }
        lines += [
            "",
            "[model_providers.\(RecommendedConfig.uncCodex.recommendedProvider)]",
            "name = \"Azure OpenAI\"",
            "base_url = \"\(RecommendedConfig.uncCodex.endpoint)\"",
            authLine,
            "wire_api = \"\(RecommendedConfig.uncCodex.wireAPI)\""
        ]
        return lines.joined(separator: "\n") + "\n"
    }

    static func keychainConfig(
        model: String = RecommendedConfig.uncCodex.recommendedModel,
        reasoningEffort: CodexReasoningEffort? = RecommendedConfig.uncCodex.reasoningEffort,
        modelCatalogPath: String?
    ) -> String {
        renderConfig(model: model, reasoningEffort: reasoningEffort, modelCatalogPath: modelCatalogPath, authLine: "env_key = \"\(KeychainManager.serviceName)\"")
    }

    static func plaintextConfig(
        apiKey: String,
        model: String = RecommendedConfig.uncCodex.recommendedModel,
        reasoningEffort: CodexReasoningEffort? = RecommendedConfig.uncCodex.reasoningEffort,
        modelCatalogPath: String?
    ) -> String {
        renderConfig(model: model, reasoningEffort: reasoningEffort, modelCatalogPath: modelCatalogPath, authLine: "experimental_bearer_token = \"\(quote(apiKey))\"")
    }
}

enum ConfigManagerError: LocalizedError {
    case missingPlaintextAPIKey
    case backupMissing(String)
    case invalidModelCatalog

    var errorDescription: String? {
        switch self {
        case .missingPlaintextAPIKey: return "A plaintext API key is required when writing experimental_bearer_token."
        case .backupMissing(let path): return "The selected backup was not found: \(path)"
        case .invalidModelCatalog: return "Codex did not return a usable model catalog."
        }
    }
}
