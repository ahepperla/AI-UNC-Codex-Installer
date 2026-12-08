import AppKit
import Combine
import Foundation

enum WizardStep: Int, CaseIterable, Identifiable, Sendable {
    case welcome, detectCodex, installCodex, apiKey, backupConfig, writeConfig, testConnection, installDesktopApp, finish

    var id: Int { rawValue }

    static let primarySetupSteps: [WizardStep] = [.welcome, .apiKey, .backupConfig, .writeConfig, .testConnection, .finish]
    static let codexInstallSteps: [WizardStep] = [.welcome, .detectCodex, .installCodex, .apiKey, .backupConfig, .writeConfig, .testConnection, .finish]

    var usesCodexInstallSidebar: Bool { self == .detectCodex || self == .installCodex || self == .installDesktopApp }
    var showsInstallStatusPanel: Bool { self == .installCodex || self == .installDesktopApp || self == .finish }

    var title: String {
        switch self {
        case .welcome: return "Welcome"
        case .detectCodex: return "Detect Codex"
        case .installCodex: return "Install Options"
        case .apiKey: return "API Key"
        case .backupConfig: return "Backup Config"
        case .writeConfig: return "Write Config"
        case .testConnection: return "Test Connection"
        case .installDesktopApp: return "Desktop App"
        case .finish: return "Finish"
        }
    }
}

struct DashboardSnapshot: Sendable {
    var installation: CodexInstallation?
    var configSummary: ConfigSummary
    var keychainKeyExists: Bool
    var launchAgentStatus: LaunchAgentStatus
    var recommendedStatus: RecommendedConfigStatus
    var lastConnectionTest: ConnectionTestResult?

    static func empty(configPath: String) -> DashboardSnapshot {
        DashboardSnapshot(
            installation: nil,
            configSummary: .missing(path: configPath),
            keychainKeyExists: false,
            launchAgentStatus: LaunchAgentStatus(plistExists: false, helperScriptExists: false, loaded: false, environmentVariableSet: false),
            recommendedStatus: .missingConfig,
            lastConnectionTest: nil
        )
    }
}

@MainActor
final class SetupState: ObservableObject {
    @Published var currentStep: WizardStep = .welcome
    @Published var showDashboard = false
    @Published var isBusy = false
    @Published var statusMessage = ""
    @Published var errorMessage: String?
    @Published var detection: CodexInstallation?
    @Published var installLog: [String] = []
    @Published var apiKey = ""
    @Published var usePlaintextFallback = false
    @Published var hasExistingConfig = false
    @Published var backupURL: URL?
    @Published var lastConnectionTest: ConnectionTestResult?
    @Published var dashboardSnapshot: DashboardSnapshot
    @Published var diagnostics: [DiagnosticResult] = []
    @Published var diagnosticReport = DiagnosticReport(generatedAt: Date(), results: [])
    @Published var moveInstallerToTrashOnFinish = true
    @Published var launchCodexAfterSetup = true
    @Published var setupReceipt: SetupReceipt?
    @Published var workspaceDirectoryPath = ""
    @Published var showResetEverythingSheet = false
    @Published var availableBackupURLs: [URL] = []
    @Published var selectedRestoreBackupURL: URL?
    @Published var installStatusTitle = ""
    @Published var installStatusDetail = ""
    @Published var installStatusSeverity: DiagnosticSeverity?
    @Published var selectedModel: CodexModel = .recommended {
        didSet { normalizeReasoningForSelectedModel() }
    }
    @Published var selectedReasoningEffort: CodexReasoningEffort? = RecommendedConfig.uncCodex.reasoningEffort

    private let codexLocator: CodexLocator
    private let codexInstaller: CodexInstaller
    private let configManager: ConfigManager
    private let keychainManager: KeychainManager
    private let launchAgentManager: LaunchAgentManager
    private let endpointTester: EndpointTester
    private let diagnosticsManager: DiagnosticsManager
    private let recommendedConfigManager: RecommendedConfigManager
    private let appCleanupManager: AppCleanupManager
    private let supportReportManager: SupportReportManager
    private let workspaceManager: WorkspaceManager
    private let runner: ProcessRunner

    private var sessionAPIKeyForTesting: String?

    init(
        runner: ProcessRunner = ProcessRunner(),
        codexLocator: CodexLocator? = nil,
        codexInstaller: CodexInstaller? = nil,
        configManager: ConfigManager? = nil,
        keychainManager: KeychainManager = KeychainManager(),
        launchAgentManager: LaunchAgentManager? = nil,
        endpointTester: EndpointTester = EndpointTester(),
        diagnosticsManager: DiagnosticsManager? = nil,
        recommendedConfigManager: RecommendedConfigManager = RecommendedConfigManager(),
        appCleanupManager: AppCleanupManager = AppCleanupManager(),
        supportReportManager: SupportReportManager = SupportReportManager(),
        workspaceManager: WorkspaceManager = WorkspaceManager()
    ) {
        let codexHome = CodexHomeLocation.resolve()
        let locator = codexLocator ?? CodexLocator(runner: runner)
        let installer = codexInstaller ?? CodexInstaller(runner: runner)
        let config = configManager ?? ConfigManager(runner: runner, codexHome: codexHome)
        let launchAgent = launchAgentManager ?? LaunchAgentManager(runner: runner, codexHome: codexHome)

        self.runner = runner
        self.codexLocator = locator
        self.codexInstaller = installer
        self.configManager = config
        self.keychainManager = keychainManager
        self.launchAgentManager = launchAgent
        self.endpointTester = endpointTester
        self.recommendedConfigManager = recommendedConfigManager
        self.diagnosticsManager = diagnosticsManager ?? DiagnosticsManager(
            codexLocator: locator,
            configManager: config,
            keychainManager: keychainManager,
            launchAgentManager: launchAgent,
            endpointTester: endpointTester,
            recommendedConfigManager: recommendedConfigManager
        )
        self.appCleanupManager = appCleanupManager
        self.supportReportManager = supportReportManager
        self.workspaceManager = workspaceManager
        self.dashboardSnapshot = .empty(configPath: config.configURL.path)
        self.workspaceDirectoryPath = workspaceManager.workspaceURL.path
    }

    var selectedStorageMode: APIKeyStorageMode { usePlaintextFallback ? .plaintextConfig : .keychain }
    var codexHomeDescription: String { configManager.codexHome.description }
    var codexConfigDirectoryPath: String { configManager.configDirectory.path }
    var codexConfigPath: String { configManager.configURL.path }
    var modelCatalogPath: String { configManager.modelCatalogURL.path }
    var currentInstallation: CodexInstallation? { detection ?? dashboardSnapshot.installation }
    var codexDesktopAppPath: String? { currentInstallation?.desktopAppPath }
    var codexCLIPath: String? { currentInstallation?.cliPath }
    var codexDesktopAppAvailable: Bool { currentInstallation?.isDesktopInstalled == true }
    var codexCLIAvailable: Bool { currentInstallation?.isCLIInstalled == true }
    var codexCLIInstallButtonTitle: String { codexCLIAvailable ? "Reinstall CLI" : "Install CLI" }
    var codexDesktopInstallButtonTitle: String { codexDesktopAppAvailable ? "Reinstall ChatGPT Desktop" : "Install ChatGPT Desktop" }

    var setupReceiptText: String {
        (setupReceipt ?? makeSetupReceipt(installation: currentInstallation)).plainText
    }

    var workspaceUsesLegacyCodexDirectory: Bool {
        let path = workspaceDirectoryPath.isEmpty ? workspaceManager.workspaceURL.path : workspaceDirectoryPath
        return workspaceManager.isLegacyCodexWorkspace(URL(fileURLWithPath: path, isDirectory: true))
    }

    var canContinueWithAPIKey: Bool {
        if !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        return selectedStorageMode == .keychain
            ? dashboardSnapshot.keychainKeyExists
            : dashboardSnapshot.configSummary.usesPlaintextBearerToken
    }

    var apiKeyFieldHelpText: String {
        if selectedStorageMode == .keychain && dashboardSnapshot.keychainKeyExists {
            return "Existing Keychain key detected. Leave this blank to reuse it, or paste a new key to replace it."
        }
        if selectedStorageMode == .plaintextConfig && dashboardSnapshot.configSummary.usesPlaintextBearerToken {
            return "Existing plaintext key detected. Leave this blank to reuse it, or paste a new key to replace it."
        }
        return "Paste the UNC Azure OpenAI API key."
    }

    // MARK: - Initial Load & Wizard Navigation

    func loadInitialState() async {
        workspaceDirectoryPath = workspaceManager.workspaceURL.path
        await refreshDashboard()
        let summary = dashboardSnapshot.configSummary
        syncSelections(from: summary)
        showDashboard = summary.exists && summary.mismatches(from: RecommendedConfig.uncCodex).isEmpty
        if !showDashboard { currentStep = .welcome }
    }

    func startWizard() {
        showDashboard = false
        currentStep = .welcome
        statusMessage = ""
        errorMessage = nil
        sessionAPIKeyForTesting = nil
        clearInstallStatus()
    }

    func goToDetection() { currentStep = .detectCodex }
    func continueAfterDetection() { currentStep = detection?.isInstalled == true ? .apiKey : .installCodex }
    func skipInstallAndConfigure() { currentStep = .apiKey }

    func detectCodex() async {
        await performBusy("Detecting Codex.") {
            detection = await codexLocator.detectInstallation()
            statusMessage = detection?.isInstalled == true
                ? "Codex was found."
                : "Codex was not found in the common macOS locations."
        }
    }

    func cancelSetup() {
        sessionAPIKeyForTesting = nil
        currentStep = .welcome
        statusMessage = "Setup was cancelled before changing the Codex config."
    }

    // MARK: - Guided & Manual Setup Steps

    func runRecommendedSetup() async {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let setupKey: String
        do {
            setupKey = try apiKeyForSetup(trimmedKey: trimmedKey)
        } catch {
            errorMessage = error.localizedDescription
            return
        }

        isBusy = true
        errorMessage = nil
        statusMessage = "Starting recommended setup."
        showDashboard = false
        backupURL = nil
        lastConnectionTest = nil
        setupReceipt = nil
        clearInstallStatus()
        defer { isBusy = false }

        do {
            statusMessage = "Setting project parent."
            workspaceDirectoryPath = workspaceManager.workspaceURL.path

            currentStep = .apiKey
            statusMessage = "Saving API key."
            _ = try await configureCredentials(trimmedKey: trimmedKey, setupKey: setupKey)
            apiKey = ""

            currentStep = .backupConfig
            statusMessage = "Backing up existing Codex config."
            backupURL = try configManager.backupExistingConfigIfNeeded().backupURL

            currentStep = .writeConfig
            statusMessage = "Writing recommended Codex config."
            try await configManager.writeFreshConfig(
                storageMode: selectedStorageMode,
                plaintextAPIKey: sessionAPIKeyForTesting,
                model: selectedModel.id,
                reasoningEffort: selectedReasoningEffort,
                extraCodexPaths: currentInstallation?.executablePathsForCatalog ?? []
            )

            currentStep = .testConnection
            statusMessage = "Testing UNC endpoint."
            let result = await endpointTester.test(apiKey: currentAPIKeyForTesting(), model: selectedModel.id)
            lastConnectionTest = result
            guard result.success else {
                statusMessage = result.message
                return
            }

            let installation = await codexLocator.detectInstallation()
            detection = installation
            setupReceipt = makeSetupReceipt(installation: installation)
            statusMessage = "Codex is configured for UNC."
            currentStep = .finish
        } catch {
            errorMessage = error.localizedDescription
            statusMessage = "Recommended setup stopped."
        }
    }

    func saveAPIKeyAndPrepareEnvironment() async {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let setupKey: String
        do {
            setupKey = try apiKeyForSetup(trimmedKey: trimmedKey)
        } catch {
            errorMessage = error.localizedDescription
            return
        }

        await performBusy("Saving API key.") {
            workspaceDirectoryPath = workspaceManager.workspaceURL.path
            statusMessage = try await configureCredentials(trimmedKey: trimmedKey, setupKey: setupKey)
            apiKey = ""
            prepareBackupStep()
            currentStep = .backupConfig
        }
    }

    func prepareBackupStep() {
        hasExistingConfig = configManager.configExists
        statusMessage = hasExistingConfig
            ? "This installer will create a fresh Codex configuration. Your existing config will be backed up before changes are made."
            : "No existing Codex config was found."
    }

    func backupAndContinue() async {
        await performBusy("Backing up existing config.") {
            let result = try configManager.backupExistingConfigIfNeeded()
            backupURL = result.backupURL
            statusMessage = result.message
            currentStep = .writeConfig
        }
    }

    func writeFreshConfig() async {
        await performBusy("Writing fresh Codex config.") {
            try await configManager.writeFreshConfig(
                storageMode: selectedStorageMode,
                plaintextAPIKey: sessionAPIKeyForTesting,
                model: selectedModel.id,
                reasoningEffort: selectedReasoningEffort,
                extraCodexPaths: currentInstallation?.executablePathsForCatalog ?? []
            )
            statusMessage = "Wrote fresh Codex config at \(configManager.configURL.path)."
            currentStep = .testConnection
        }
    }

    func testConnection() async {
        await performBusy("Testing UNC endpoint.") {
            let result = await endpointTester.test(apiKey: currentAPIKeyForTesting(), model: selectedModel.id)
            lastConnectionTest = result
            dashboardSnapshot.lastConnectionTest = result
            if result.success {
                let installation = await codexLocator.detectInstallation()
                detection = installation
                setupReceipt = makeSetupReceipt(installation: installation)
                statusMessage = "UNC endpoint test succeeded."
                if !showDashboard { currentStep = .finish }
            } else {
                statusMessage = result.message
            }
        }
    }

    func finishSetup() async {
        guard lastConnectionTest?.success == true else {
            errorMessage = "Setup cannot be marked complete until the connection test succeeds."
            currentStep = .testConnection
            return
        }

        let installation = await codexLocator.detectInstallation()
        detection = installation
        setupReceipt = makeSetupReceipt(installation: installation)
        sessionAPIKeyForTesting = nil
        await refreshDashboard()
        showDashboard = true
    }

    func finishSetupAndCleanupIfNeeded() async {
        guard lastConnectionTest?.success == true else {
            errorMessage = "Setup cannot be marked complete until the connection test succeeds."
            currentStep = .testConnection
            return
        }

        setupReceipt = makeSetupReceipt(installation: currentInstallation)
        promptToSaveSetupReceiptIfWanted()
        await autoLaunchCodexDesktopIfNeeded()

        if moveInstallerToTrashOnFinish {
            await performBusy("Finishing setup.") {
                sessionAPIKeyForTesting = nil
                switch await appCleanupManager.moveCurrentAppToTrashIfPossible() {
                case .movedToTrash:
                    statusMessage = "Setup complete. AI @ UNC ChatGPT Installer was moved to Trash."
                case .notMoved(let reason):
                    statusMessage = "Setup complete. The installer could not be moved to Trash automatically: \(reason)"
                }
                NSApp.terminate(nil)
            }
        } else {
            await finishSetup()
        }
    }

    // MARK: - Codex CLI & ChatGPT Desktop Installers

    func installCodex(openDownloadPageOnFailure: Bool = false) async {
        await performInstall(
            title: "Installing Codex CLI",
            detail: "Downloading and running the standalone CLI installer. This may take a few minutes.",
            busyStatus: "Installing Codex CLI.",
            updatesReceipt: false,
            install: { progress in
                await self.codexInstaller.installCodex(openDownloadPageOnFailure: openDownloadPageOnFailure, progress: progress)
            },
            isAvailable: \.isCLIInstalled,
            onSuccess: { _ in
                ("Codex CLI installation succeeded. Continue to API key setup.",
                 "Codex CLI Installed",
                 "The CLI is available. Continue setup when ready.")
            },
            onManualFallback: {
                ("Opened the official Codex page.",
                 $0.messages.last ?? "The automatic install did not complete, so the official Codex page was opened.")
            },
            onFailure: {
                ("Codex CLI Was Not Installed",
                 $0.messages.last ?? "Codex installation did not complete.")
            }
        )
    }

    func installCodexCLI() async {
        await performInstall(
            title: "Installing Codex CLI",
            detail: "Downloading and running the standalone CLI installer. This may take a few minutes.",
            busyStatus: "Installing Codex CLI.",
            updatesReceipt: true,
            install: { progress in
                await self.codexInstaller.installCodex(openDownloadPageOnFailure: false, progress: progress)
            },
            isAvailable: \.isCLIInstalled,
            onSuccess: { _ in
                ("Codex CLI is installed. You can open Codex CLI from this screen.",
                 "Codex CLI Installed",
                 "Use Open Codex CLI to start it from \(self.workspaceDirectoryPath).")
            },
            onManualFallback: {
                ("Opened the official Codex page.",
                 $0.messages.last ?? "The automatic install did not complete, so the official Codex page was opened.")
            },
            onFailure: {
                ("Codex CLI Was Not Installed",
                 $0.messages.last ?? "Codex CLI installation did not complete.")
            }
        )
    }

    func installCodexDesktopApp() async {
        await performInstall(
            title: "Installing ChatGPT Desktop",
            detail: "Downloading the Apple Silicon disk image. This may take a few minutes.",
            busyStatus: "Installing ChatGPT Desktop.",
            updatesReceipt: true,
            install: { progress in
                await self.codexInstaller.installCodexDesktopApp(progress: progress)
            },
            isAvailable: \.isDesktopInstalled,
            onSuccess: { installation in
                ("ChatGPT Desktop is installed. You can open it from this screen.",
                 "ChatGPT Desktop Installed",
                 installation.desktopAppPath ?? "The ChatGPT desktop app is installed.")
            },
            onManualFallback: {
                ("Opened the official ChatGPT download page.",
                 $0.messages.last ?? "The automatic desktop install did not complete, so the official ChatGPT download page was opened.")
            },
            onFailure: {
                ("ChatGPT Desktop Was Not Installed",
                 $0.messages.last ?? "ChatGPT Desktop installation did not complete.")
            }
        )
    }

    func checkForCodexDesktopApp() async {
        await performBusy("Checking for ChatGPT Desktop.") {
            let installation = await codexLocator.detectInstallation()
            detection = installation
            setupReceipt = makeSetupReceipt(installation: installation)
            statusMessage = installation.isDesktopInstalled
                ? "ChatGPT Desktop was found. Continue to finish setup."
                : "ChatGPT Desktop is not detected yet. Finish installing it, then click Check Again."
        }
    }

    func continueAfterDesktopInstall() async {
        await performBusy("Checking for ChatGPT Desktop.") {
            let installation = await codexLocator.detectInstallation()
            detection = installation
            setupReceipt = makeSetupReceipt(installation: installation)
            guard installation.isDesktopInstalled else {
                currentStep = .installDesktopApp
                statusMessage = "ChatGPT Desktop is not detected yet."
                return
            }
            if lastConnectionTest?.success == true {
                statusMessage = "ChatGPT Desktop is installed. Setup is ready to finish."
                currentStep = .finish
            } else {
                statusMessage = "ChatGPT Desktop is installed. Continue to API key setup."
                currentStep = .apiKey
            }
        }
    }

    func skipDesktopInstallForNow() {
        setupReceipt = makeSetupReceipt(installation: currentInstallation)
        if lastConnectionTest?.success == true {
            statusMessage = "UNC config is ready. ChatGPT Desktop can be installed later from the dashboard."
            currentStep = .finish
        } else {
            statusMessage = "ChatGPT Desktop skipped for now. Continue to API key setup."
            currentStep = .apiKey
        }
    }

    // MARK: - Workspace & Launch Actions

    func chooseWorkspaceDirectory() {
        let panel = NSOpenPanel()
        panel.title = "Choose Project Parent Folder"
        panel.prompt = "Use Folder"
        panel.message = "This folder is used for explicit folder and Codex CLI actions. ChatGPT Desktop opens without automatically creating a project."
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: workspaceDirectoryPath, isDirectory: true)

        if panel.runModal() == .OK, let url = panel.url {
            workspaceManager.setWorkspaceURL(url)
            workspaceDirectoryPath = workspaceManager.workspaceURL.path
            statusMessage = "Project parent set to \(workspaceDirectoryPath)."
        }
    }

    func resetWorkspaceDirectoryToDefault() {
        workspaceManager.resetToDefault()
        workspaceDirectoryPath = workspaceManager.workspaceURL.path
        statusMessage = "Project parent reset to \(workspaceDirectoryPath)."
    }

    func openWorkspaceFolder() {
        do {
            let workspaceURL = try workspaceManager.ensureWorkspaceDirectory()
            workspaceDirectoryPath = workspaceURL.path
            NSWorkspace.shared.open(workspaceURL)
            statusMessage = "Opened project parent folder."
        } catch {
            errorMessage = "Could not open project parent folder: \(error.localizedDescription)"
        }
    }

    func openCodexDesktopApp() async {
        errorMessage = nil
        let installation = await codexLocator.detectInstallation()
        detection = installation
        setupReceipt = makeSetupReceipt(installation: installation)

        guard let appPath = installation.desktopAppPath else {
            errorMessage = "ChatGPT Desktop is not installed."
            return
        }

        do {
            try await openApplication(at: URL(fileURLWithPath: appPath))
            statusMessage = "Opened ChatGPT Desktop."
        } catch {
            errorMessage = "Could not open ChatGPT Desktop: \(error.localizedDescription)"
        }
    }

    func openCodexCLI() async {
        errorMessage = nil
        let installation = await codexLocator.detectInstallation()
        detection = installation
        setupReceipt = makeSetupReceipt(installation: installation)

        guard let cliPath = installation.cliPath else {
            errorMessage = "Codex CLI is not installed."
            return
        }

        do {
            let workspaceURL = try workspaceManager.ensureWorkspaceDirectory()
            workspaceDirectoryPath = workspaceURL.path
            await launchCLIInTerminal(cliPath: cliPath, workspaceURL: workspaceURL)
        } catch {
            errorMessage = "Could not prepare workspace folder: \(error.localizedDescription)"
        }
    }

    func openConfigFolder() { NSWorkspace.shared.open(configManager.configDirectory) }

    func revealBackup() {
        guard let backupURL else {
            errorMessage = "No backup has been created during this run."
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([backupURL])
    }

    // MARK: - Dashboard & Maintenance Actions

    func refreshDashboard() async {
        async let installationTask = codexLocator.detectInstallation()
        async let launchStatusTask = launchAgentManager.status()
        let summary = configManager.readSummary()
        let keyExists = keychainManager.apiKeyExists()
        let installation = await installationTask

        detection = installation
        dashboardSnapshot = DashboardSnapshot(
            installation: installation,
            configSummary: summary,
            keychainKeyExists: keyExists,
            launchAgentStatus: await launchStatusTask,
            recommendedStatus: recommendedConfigManager.status(for: summary),
            lastConnectionTest: lastConnectionTest
        )
    }

    func reloadLaunchAgent() async {
        await performBusy("Reloading LaunchAgent.") {
            let existingKey = try? keychainManager.readAPIKey()
            let result = await launchAgentManager.reload(apiKey: existingKey)
            statusMessage = result.message
            if !result.succeeded { throw SetupError.operationFailed(result.message) }
            await refreshDashboard()
        }
    }

    func reconfigureAPIKey() {
        showDashboard = false
        currentStep = .apiKey
        apiKey = ""
        sessionAPIKeyForTesting = nil
        errorMessage = nil
        statusMessage = "Enter a new UNC Azure OpenAI API key."
    }

    func resetCodexConfigFromDashboard() async {
        await rewriteConfigPreservingStorageMode(busyMessage: "Resetting Codex config.", successPrefix: "Codex config was reset.")
    }

    func updateRecommendedConfiguration() async {
        await rewriteConfigPreservingStorageMode(
            busyMessage: "Updating recommended configuration.",
            successPrefix: "Updated Codex config to the recommended settings."
        )
    }

    func uninstallCodexDesktopApp() async {
        guard confirmDestructiveAction(
            title: "Uninstall ChatGPT Desktop?",
            message: "This moves ChatGPT.app or Codex.app to Trash when it is installed in /Applications or ~/Applications."
        ) else { return }

        await performBusy("Uninstalling ChatGPT Desktop.") {
            statusMessage = try await uninstallDesktopAppIfPresent()
            await refreshDashboard()
        }
    }

    func uninstallCodexCLI() async {
        guard confirmDestructiveAction(
            title: "Uninstall Codex CLI?",
            message: "This removes the standalone codex command only when it is installed in a known user-owned location."
        ) else { return }

        await performBusy("Uninstalling Codex CLI.") {
            statusMessage = try await uninstallCLIIfPresent()
            await refreshDashboard()
        }
    }

    func uninstallAllUNCSetup() async {
        guard confirmDestructiveAction(
            title: "Uninstall all UNC ChatGPT/Codex setup?",
            message: "This removes UNC credentials, LaunchAgent files, installer support files, restores or removes the active Codex config, and removes detected app/CLI installs from safe locations. Project parent folders and user files are not deleted."
        ) else { return }

        await performBusy("Uninstalling UNC setup.") {
            let desktopMsg = (try? await uninstallDesktopAppIfPresent()) ?? "ChatGPT Desktop could not be removed automatically."
            let cliMsg = (try? await uninstallCLIIfPresent()) ?? "Codex CLI could not be removed automatically."
            try keychainManager.deleteAPIKey()
            try await launchAgentManager.removeInstallation()
            let configResult = try configManager.uninstallUNCConfig()
            try configManager.removeInstallerSupportFiles()
            sessionAPIKeyForTesting = nil
            lastConnectionTest = nil
            setupReceipt = nil
            statusMessage = "Uninstall complete. \([desktopMsg, cliMsg, configResult.message].joined(separator: " "))"
            await refreshDashboard()
        }
    }

    func runDiagnostics() async {
        await performBusy("Running diagnostics.") {
            let results = await diagnosticsManager.runDiagnostics()
            diagnostics = results
            diagnosticReport = DiagnosticReport(generatedAt: Date(), results: results)
            statusMessage = "Diagnostics complete."
        }
    }

    func sendSupportReport() async {
        if diagnostics.isEmpty { await runDiagnostics() }
        do {
            try supportReportManager.openMail(report: [setupReceiptText, diagnosticReport.plainText].joined(separator: "\n\n"))
            statusMessage = "Opened a support email with the diagnostic report."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func prepareResetEverything() {
        availableBackupURLs = configManager.availableBackups()
        selectedRestoreBackupURL = availableBackupURLs.first
        showResetEverythingSheet = true
        errorMessage = nil
    }

    func chooseRestoreBackup() {
        let panel = NSOpenPanel()
        panel.title = "Choose Codex Config Backup"
        panel.prompt = "Choose Backup"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.directoryURL = configManager.configDirectory

        if panel.runModal() == .OK, let url = panel.url {
            selectedRestoreBackupURL = url
            if !availableBackupURLs.contains(url) { availableBackupURLs.insert(url, at: 0) }
        }
    }

    func resetEverythingAndRestoreBackup() async {
        guard let selectedRestoreBackupURL else {
            errorMessage = "Choose a Codex config backup before resetting everything."
            return
        }

        await performBusy("Resetting AI @ UNC ChatGPT Installer configuration.") {
            backupURL = try configManager.restoreBackup(from: selectedRestoreBackupURL).backupURL
            try keychainManager.deleteAPIKey()
            try await launchAgentManager.removeInstallation()
            sessionAPIKeyForTesting = nil
            lastConnectionTest = nil
            setupReceipt = nil
            statusMessage = "Reset complete. Restored \(selectedRestoreBackupURL.lastPathComponent)."
            showResetEverythingSheet = false
            await refreshDashboard()
        }
    }

    // MARK: - Private Helpers

    private func configureCredentials(trimmedKey: String, setupKey: String) async throws -> String {
        guard selectedStorageMode == .keychain else {
            sessionAPIKeyForTesting = setupKey
            return "Plaintext fallback selected. The API key will be written to config.toml."
        }

        if !trimmedKey.isEmpty {
            try keychainManager.saveAPIKey(setupKey)
        }
        let plistChanged = try launchAgentManager.installFiles()
        let launchResult = await launchAgentManager.loadImmediately(apiKey: setupKey, forceRebootstrap: plistChanged)
        guard launchResult.succeeded else { throw SetupError.operationFailed(launchResult.message) }
        sessionAPIKeyForTesting = setupKey
        return launchResult.message
    }

    private func performInstall(
        title: String,
        detail: String,
        busyStatus: String,
        updatesReceipt: Bool,
        install: (@escaping @MainActor (String) -> Void) async -> CodexInstallResult,
        isAvailable: KeyPath<CodexInstallation, Bool>,
        onSuccess: (CodexInstallation) -> (status: String, title: String, detail: String),
        onManualFallback: (CodexInstallResult) -> (status: String, detail: String),
        onFailure: (CodexInstallResult) -> (title: String, detail: String)
    ) async {
        beginInstallStatus(title: title, detail: detail)
        errorMessage = nil
        isBusy = true
        statusMessage = busyStatus

        let result = await install { [weak self] message in self?.recordInstallProgress(message) }
        let installation = await codexLocator.detectInstallation()
        detection = installation
        if installation[keyPath: isAvailable] {
            await configManager.refreshModelCatalogIfNeeded(extraCodexPaths: installation.executablePathsForCatalog)
        }
        if updatesReceipt { setupReceipt = makeSetupReceipt(installation: installation) }
        await refreshDashboard()
        isBusy = false

        if installation[keyPath: isAvailable] {
            let outcome = onSuccess(installation)
            statusMessage = outcome.status
            finishInstallStatus(title: outcome.title, detail: outcome.detail, severity: .pass)
        } else if result.openedInstallPage {
            let outcome = onManualFallback(result)
            statusMessage = outcome.status
            finishInstallStatus(title: "Manual Install Needed", detail: outcome.detail, severity: .warning)
        } else {
            let outcome = onFailure(result)
            statusMessage = outcome.detail
            finishInstallStatus(title: outcome.title, detail: outcome.detail, severity: .warning)
        }
    }

    private func rewriteConfigPreservingStorageMode(busyMessage: String, successPrefix: String) async {
        await performBusy(busyMessage) {
            let previousSummary = configManager.readSummary()
            let token = configManager.readPlaintextBearerToken()
            let mode: APIKeyStorageMode = previousSummary.usesPlaintextBearerToken && token != nil ? .plaintextConfig : .keychain
            let result = try configManager.backupExistingConfigIfNeeded()
            backupURL = result.backupURL
            try await configManager.writeFreshConfig(
                storageMode: mode,
                plaintextAPIKey: token,
                model: selectedModel.id,
                reasoningEffort: selectedReasoningEffort,
                extraCodexPaths: currentInstallation?.executablePathsForCatalog ?? []
            )
            statusMessage = "\(successPrefix) \(result.message)"
            await refreshDashboard()
        }
    }

    private func currentAPIKeyForTesting() -> String? {
        if selectedStorageMode == .plaintextConfig {
            return sessionAPIKeyForTesting ?? configManager.readPlaintextBearerToken()
        }
        return sessionAPIKeyForTesting ?? (try? keychainManager.readAPIKey()) ?? configManager.readPlaintextBearerToken()
    }

    private func apiKeyForSetup(trimmedKey: String) throws -> String {
        if !trimmedKey.isEmpty { return trimmedKey }

        if selectedStorageMode == .keychain {
            do {
                return try keychainManager.readAPIKey()
            } catch {
                throw SetupError.operationFailed("Paste the UNC Azure OpenAI API key or reset the Keychain item. The existing Keychain key could not be read: \(error.localizedDescription)")
            }
        }

        if let token = configManager.readPlaintextBearerToken()?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty {
            return token
        }

        throw SetupError.operationFailed("Enter a UNC Azure OpenAI API key before continuing.")
    }

    private func normalizeReasoningForSelectedModel() {
        guard selectedModel.supportsReasoningSelection else {
            selectedReasoningEffort = nil
            return
        }
        if let selectedReasoningEffort, selectedModel.selectableReasoningEfforts.contains(selectedReasoningEffort) {
            return
        }
        selectedReasoningEffort = selectedModel.defaultReasoningEffort ?? selectedModel.selectableReasoningEfforts.first
    }

    private func syncSelections(from summary: ConfigSummary) {
        if let model = CodexModel.approvedModel(id: summary.model) { selectedModel = model }

        if let raw = summary.reasoningEffort,
           let effort = CodexReasoningEffort(rawValue: raw),
           selectedModel.selectableReasoningEfforts.contains(effort) {
            selectedReasoningEffort = effort
        } else {
            normalizeReasoningForSelectedModel()
        }

        if summary.exists {
            usePlaintextFallback = summary.usesPlaintextBearerToken && !summary.usesEnvironmentKey
        }
    }

    private func confirmDestructiveAction(title: String, message: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func uninstallDesktopAppIfPresent() async throws -> String {
        guard let appPath = (await codexLocator.detectInstallation()).desktopAppPath else {
            return "ChatGPT Desktop was not installed."
        }
        let appURL = URL(fileURLWithPath: appPath)
        guard isSafeDesktopAppURL(appURL) else {
            throw SetupError.operationFailed("Refusing to remove app outside /Applications or ~/Applications: \(appPath)")
        }
        switch await appCleanupManager.moveToTrash(appURL) {
        case .movedToTrash: return "\(appURL.lastPathComponent) was moved to Trash."
        case .notMoved(let reason): throw SetupError.operationFailed("Could not move \(appURL.lastPathComponent) to Trash: \(reason)")
        }
    }

    private func uninstallCLIIfPresent() async throws -> String {
        guard let cliPath = (await codexLocator.detectInstallation()).cliPath else {
            return "Codex CLI was not installed."
        }
        guard isSafeCLIPath(cliPath) else {
            throw SetupError.operationFailed("Refusing to remove Codex CLI outside a known standalone install location: \(cliPath)")
        }
        try FileManager.default.removeItem(atPath: cliPath)
        return "Codex CLI was removed from \(cliPath)."
    }

    private func isSafeDesktopAppURL(_ url: URL) -> Bool {
        guard CodexLocator.desktopAppBundleNames.contains(url.lastPathComponent) else { return false }
        let parentPath = url.deletingLastPathComponent().standardizedFileURL.path
        let homeApps = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true).standardizedFileURL.path
        return parentPath == "/Applications" || parentPath == homeApps
    }

    private func isSafeCLIPath(_ path: String) -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        return URL(fileURLWithPath: path).standardizedFileURL.path == "\(home)/.local/bin/codex"
    }

    private func makeSetupReceipt(installation: CodexInstallation?) -> SetupReceipt {
        SetupReceipt(
            generatedAt: Date(),
            codexHomePath: configManager.configDirectory.path,
            codexHomeSource: configManager.codexHome.source,
            configPath: configManager.configURL.path,
            backupPath: backupURL?.path,
            launchAgentPath: launchAgentManager.plistURL.path,
            helperScriptPath: launchAgentManager.helperScriptURL.path,
            endpointTestTime: lastConnectionTest?.testedAt,
            endpointTestStatus: lastConnectionTest?.message ?? "not run",
            workspacePath: workspaceDirectoryPath.isEmpty ? workspaceManager.workspaceURL.path : workspaceDirectoryPath,
            model: selectedModel.id,
            reasoningEffort: selectedReasoningEffort?.rawValue ?? "model default",
            codexDesktopPath: installation?.desktopAppPath,
            codexCLIPath: installation?.cliPath,
            codexVersion: installation?.version,
            storageMode: selectedStorageMode
        )
    }

    private func promptToSaveSetupReceiptIfWanted() {
        let alert = NSAlert()
        alert.messageText = "Save setup receipt?"
        alert.informativeText = "Would you like to save a copy of the setup receipt before finishing?"
        alert.alertStyle = .informational
        alert.addButton(withTitle: "Save Receipt")
        alert.addButton(withTitle: "Not Now")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let panel = NSSavePanel()
        panel.title = "Save Setup Receipt"
        panel.prompt = "Save"
        panel.nameFieldStringValue = defaultSetupReceiptFilename()
        panel.canCreateDirectories = true
        panel.directoryURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            try setupReceiptText.write(to: url, atomically: true, encoding: .utf8)
            statusMessage = "Setup receipt saved to \(url.path)."
        } catch {
            let saveAlert = NSAlert(error: error)
            saveAlert.messageText = "Could not save setup receipt"
            saveAlert.informativeText = error.localizedDescription
            saveAlert.runModal()
        }
    }

    private func defaultSetupReceiptFilename() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmm"
        return "AI-UNC-ChatGPT-Setup-Receipt-\(formatter.string(from: Date())).txt"
    }

    private func autoLaunchCodexDesktopIfNeeded() async {
        guard launchCodexAfterSetup else { return }
        let installation = await codexLocator.detectInstallation()
        detection = installation
        setupReceipt = makeSetupReceipt(installation: installation)
        guard let appPath = installation.desktopAppPath else { return }

        do {
            try await openApplication(at: URL(fileURLWithPath: appPath))
            statusMessage = "Opened ChatGPT Desktop."
        } catch {
            statusMessage = "Setup complete, but ChatGPT Desktop could not be opened automatically."
        }
    }

    private func clearInstallStatus() {
        installLog = []
        installStatusTitle = ""
        installStatusDetail = ""
        installStatusSeverity = nil
    }

    private func beginInstallStatus(title: String, detail: String) {
        installLog = []
        installStatusTitle = title
        installStatusDetail = detail
        installStatusSeverity = nil
    }

    private func recordInstallProgress(_ message: String) {
        installLog.append(message)
        installStatusDetail = message
        installStatusSeverity = nil
    }

    private func finishInstallStatus(title: String, detail: String, severity: DiagnosticSeverity) {
        installStatusTitle = title
        installStatusDetail = detail
        installStatusSeverity = severity
    }

    private func performBusy(_ message: String, operation: () async throws -> Void) async {
        isBusy = true
        statusMessage = message
        errorMessage = nil
        defer { isBusy = false }

        do {
            try await operation()
        } catch {
            errorMessage = error.localizedDescription
            statusMessage = "Action failed."
        }
    }

    private func launchCLIInTerminal(cliPath: String, workspaceURL: URL) async {
        let command = cliLaunchCommand(
            cliPath: cliPath,
            workspacePath: workspaceURL.path,
            shouldLoadKeychainAPIKey: configManager.readSummary().usesEnvironmentKey
        )
        let script = """
        on run argv
            tell application "Terminal"
                activate
                do script (item 1 of argv)
            end tell
        end run
        """

        do {
            let result = try await runner.run(executable: "/usr/bin/osascript", arguments: ["-e", script, "--", command])
            if result.succeeded {
                statusMessage = "Opened Codex CLI in Terminal in \(workspaceURL.path)."
            } else {
                errorMessage = "Terminal could not open Codex CLI: \(result.combinedOutput)"
            }
        } catch {
            errorMessage = "Terminal could not open Codex CLI: \(error.localizedDescription)"
        }
    }

    private func cliLaunchCommand(cliPath: String, workspacePath: String, shouldLoadKeychainAPIKey: Bool) -> String {
        var commands = ["cd \(shellQuoted(workspacePath)) || exit 1"]
        if shouldLoadKeychainAPIKey {
            commands.append("KEY=\"$(/usr/bin/security find-generic-password -s \(shellQuoted(KeychainManager.serviceName)) -a \"$(/usr/bin/id -un)\" -w 2>/dev/null || true)\"")
            commands.append("if [ -z \"$KEY\" ]; then echo \(shellQuoted("\(KeychainManager.serviceName) was not found in Keychain. Re-run setup or use the plaintext fallback.")); exit 1; fi")
            commands.append("export \(KeychainManager.serviceName)=\"$KEY\"")
            commands.append("unset KEY")
        }
        if let codexHomeEnvironmentValue {
            commands.append("export \(CodexHomeLocation.environmentVariableName)=\(shellQuoted(codexHomeEnvironmentValue))")
        }
        commands.append(shellQuoted(cliPath))
        return commands.joined(separator: "; ")
    }

    private func openApplication(at url: URL) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        if let codexHomeEnvironmentValue {
            var environment = ProcessInfo.processInfo.environment
            environment[CodexHomeLocation.environmentVariableName] = codexHomeEnvironmentValue
            if let liveKey = await launchAgentManager.currentEnvironmentValue() {
                environment[KeychainManager.serviceName] = liveKey
            } else {
                environment.removeValue(forKey: KeychainManager.serviceName)
            }
            configuration.environment = environment
        }
        _ = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
    }

    private var codexHomeEnvironmentValue: String? {
        configManager.codexHome.usesEnvironmentVariable ? configManager.configDirectory.path : nil
    }

    private func shellQuoted(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
    }
}

enum SetupError: LocalizedError {
    case operationFailed(String)

    var errorDescription: String? {
        switch self {
        case .operationFailed(let message): return message
        }
    }
}
