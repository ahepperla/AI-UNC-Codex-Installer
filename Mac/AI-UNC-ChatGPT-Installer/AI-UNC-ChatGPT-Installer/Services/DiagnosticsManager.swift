import Foundation

final class DiagnosticsManager: @unchecked Sendable {
    private let codexLocator: CodexLocator
    private let configManager: ConfigManager
    private let keychainManager: KeychainManager
    private let launchAgentManager: LaunchAgentManager
    private let endpointTester: EndpointTester
    private let recommendedConfigManager: RecommendedConfigManager

    init(
        codexLocator: CodexLocator = CodexLocator(),
        configManager: ConfigManager = ConfigManager(),
        keychainManager: KeychainManager = KeychainManager(),
        launchAgentManager: LaunchAgentManager = LaunchAgentManager(),
        endpointTester: EndpointTester = EndpointTester(),
        recommendedConfigManager: RecommendedConfigManager = RecommendedConfigManager()
    ) {
        self.codexLocator = codexLocator
        self.configManager = configManager
        self.keychainManager = keychainManager
        self.launchAgentManager = launchAgentManager
        self.endpointTester = endpointTester
        self.recommendedConfigManager = recommendedConfigManager
    }

    func runDiagnostics() async -> [DiagnosticResult] {
        var results: [DiagnosticResult] = []
        let recommended = recommendedConfigManager.recommended

        let installation = await codexLocator.detectInstallation()
        results.append(result(
            name: "Codex CLI path",
            passed: installation.isCLIInstalled,
            passDetail: installation.cliPath ?? "Codex CLI found.",
            failDetail: "Codex CLI was not found in common terminal locations."
        ))
        results.append(result(
            name: "Codex desktop app path",
            passed: installation.isDesktopInstalled,
            passDetail: installation.desktopAppPath ?? "Codex desktop app found.",
            failDetail: "ChatGPT.app or Codex.app was not found in /Applications or ~/Applications."
        ))
        results.append(DiagnosticResult(
            name: "Codex version",
            severity: installation.version == nil ? .warning : .pass,
            detail: installation.version ?? "Version could not be determined."
        ))

        let summary = configManager.readSummary()
        results.append(DiagnosticResult(
            name: "Codex home",
            severity: .pass,
            detail: configManager.codexHome.description
        ))
        results.append(result(
            name: "Codex config exists",
            passed: summary.exists,
            passDetail: summary.path,
            failDetail: "No config exists at \(summary.path)."
        ))
        results.append(result(
            name: "Config contains expected provider",
            passed: summary.provider == recommended.recommendedProvider,
            passDetail: "Provider is \(summary.provider ?? "missing").",
            failDetail: "Provider is \(summary.provider ?? "missing"); expected \(recommended.recommendedProvider)."
        ))
        results.append(result(
            name: "Config contains approved model",
            passed: CodexModel.approvedModel(id: summary.model) != nil,
            passDetail: "Model is \(summary.model ?? "missing").",
            failDetail: "Model is \(summary.model ?? "missing"); expected an approved UNC Codex model."
        ))
        results.append(result(
            name: "Config contains valid reasoning setting",
            passed: summary.hasValidReasoningEffort,
            passDetail: "Reasoning effort is \(summary.reasoningEffort ?? "model default").",
            failDetail: "Reasoning effort is \(summary.reasoningEffort ?? "missing"); expected a supported value or model default."
        ))
        results.append(result(
            name: "Config uses UNC model catalog",
            passed: summary.modelCatalogPath != nil && summary.modelCatalogExists,
            passDetail: "Model catalog is \(summary.modelCatalogPath ?? "missing").",
            failDetail: "Run Update Configuration to write the UNC-approved model catalog."
        ))
        results.append(result(
            name: "Config contains expected endpoint",
            passed: summary.endpoint == recommended.endpoint,
            passDetail: "Endpoint is \(summary.endpoint ?? "missing").",
            failDetail: "Endpoint is \(summary.endpoint ?? "missing"); expected \(recommended.endpoint)."
        ))
        results.append(result(
            name: "Config contains expected wire API",
            passed: summary.wireAPI == recommended.wireAPI,
            passDetail: "Wire API is \(summary.wireAPI ?? "missing").",
            failDetail: "Wire API is \(summary.wireAPI ?? "missing"); expected \(recommended.wireAPI)."
        ))

        let apiKey: String?
        switch (summary.usesEnvironmentKey, summary.usesPlaintextBearerToken) {
        case (true, false):
            results.append(DiagnosticResult(
                name: "Authentication mode",
                severity: .pass,
                detail: "Config uses \(KeychainManager.serviceName) from the GUI environment."
            ))

            let keyExists = keychainManager.apiKeyExists()
            let keychainKey = keyExists ? (try? keychainManager.readAPIKey()) : nil
            apiKey = keychainKey

            results.append(result(
                name: "Keychain key exists",
                passed: keyExists,
                passDetail: "Keychain contains service \(KeychainManager.serviceName).",
                failDetail: "Keychain does not contain service \(KeychainManager.serviceName)."
            ))

            let launchStatus = await launchAgentManager.status()
            let liveEnvironmentValue = await launchAgentManager.currentEnvironmentValue()
            results.append(result(
                name: "LaunchAgent plist exists",
                passed: launchStatus.plistExists,
                passDetail: launchAgentManager.plistURL.path,
                failDetail: "LaunchAgent plist is missing at \(launchAgentManager.plistURL.path)."
            ))
            results.append(result(
                name: "LaunchAgent is loaded",
                passed: launchStatus.loaded,
                passDetail: "launchctl reports \(launchAgentManager.label) as loaded.",
                failDetail: "launchctl does not report \(launchAgentManager.label) as loaded."
            ))

            let environmentMatches: Bool
            let environmentFailDetail: String
            if let liveEnvironmentValue {
                if let keychainKey, liveEnvironmentValue != keychainKey {
                    environmentMatches = false
                    environmentFailDetail = "\(KeychainManager.serviceName) in launchctl getenv does not match the Keychain key. Use Reload LaunchAgent or Reconfigure API Key."
                } else {
                    environmentMatches = true
                    environmentFailDetail = ""
                }
            } else {
                environmentMatches = false
                environmentFailDetail = "\(KeychainManager.serviceName) is not visible through launchctl getenv."
            }
            results.append(result(
                name: "GUI environment variable is set",
                passed: environmentMatches,
                passDetail: "\(KeychainManager.serviceName) is visible through launchctl getenv.",
                failDetail: environmentFailDetail
            ))
        case (false, true):
            apiKey = configManager.readPlaintextBearerToken()
            results.append(DiagnosticResult(
                name: "Authentication mode",
                severity: .warning,
                detail: "Config uses the plaintext bearer-token fallback. Keychain and LaunchAgent checks do not apply."
            ))
        case (false, false):
            apiKey = nil
            results.append(DiagnosticResult(
                name: "Authentication mode",
                severity: .fail,
                detail: "Config does not contain environment-key or plaintext bearer-token authentication."
            ))
        case (true, true):
            apiKey = nil
            results.append(DiagnosticResult(
                name: "Authentication mode",
                severity: .fail,
                detail: "Config contains both environment-key and plaintext bearer-token authentication."
            ))
        }

        let endpointResult = await endpointTester.test(apiKey: apiKey, model: summary.model ?? recommended.recommendedModel)
        results.append(DiagnosticResult(
            name: "Endpoint reachable",
            severity: endpointResult.httpStatus == nil ? .fail : .pass,
            detail: endpointResult.httpStatus.map { "HTTP \($0)" } ?? endpointResult.message
        ))
        results.append(DiagnosticResult(
            name: "Model responds",
            severity: endpointResult.success ? .pass : .fail,
            detail: endpointResult.message
        ))

        results.append(DiagnosticResult(
            name: "Current macOS version",
            severity: .pass,
            detail: ProcessInfo.processInfo.operatingSystemVersionString
        ))
        results.append(DiagnosticResult(
            name: "App version",
            severity: .pass,
            detail: Self.appVersion
        ))

        return results
    }

    private func result(name: String, passed: Bool, passDetail: String, failDetail: String) -> DiagnosticResult {
        DiagnosticResult(name: name, severity: passed ? .pass : .fail, detail: passed ? passDetail : failDetail)
    }

    private static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let shortVersion = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "\(shortVersion) (\(build))"
    }
}
