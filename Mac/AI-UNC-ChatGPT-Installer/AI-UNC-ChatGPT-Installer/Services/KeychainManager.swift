import Foundation
import Security

final class KeychainManager: @unchecked Sendable {
    static let serviceName = "UNC_AZURE_API_KEY"

    private let accountName: String

    init(accountName: String = NSUserName()) {
        self.accountName = accountName
    }

    func saveAPIKey(_ apiKey: String) throws {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else {
            throw KeychainError.invalidString
        }

        if apiKeyExists() {
            let updateStatus = SecItemUpdate(baseQuery() as CFDictionary, [kSecValueData as String: data] as CFDictionary)
            if updateStatus == errSecSuccess {
                return
            }

            // If the existing item was created by a differently signed build (e.g. Developer ID vs ad-hoc),
            // /usr/bin/security is already on its trusted ACL and can update or replace it without owner conflicts.
            if saveViaSecurityCLI(data: data) {
                return
            }

            if (try? deleteAPIKey()) != nil {
                try addNewItem(data: data)
                return
            }

            throw KeychainError.securityError(updateStatus)
        }

        try addNewItem(data: data)
    }

    func readAPIKey() throws -> String {
        var query = baseQuery()
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnData as String] = true

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess {
            guard let data = item as? Data,
                  let apiKey = String(data: data, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                  !apiKey.isEmpty else {
                throw KeychainError.invalidString
            }
            return apiKey
        }

        if status != errSecItemNotFound, let cliKey = readViaSecurityCLI() {
            return cliKey
        }

        throw KeychainError.securityError(status)
    }

    func apiKeyExists() -> Bool {
        var query = baseQuery()
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnData as String] = false
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    func deleteAPIKey() throws {
        let query = baseQuery() as CFDictionary
        while true {
            let status = SecItemDelete(query)
            if status == errSecItemNotFound {
                return
            }
            if status == errSecSuccess {
                continue
            }

            if deleteViaSecurityCLI() {
                return
            }
            throw KeychainError.securityError(status)
        }
    }

    private func addNewItem(data: Data) throws {
        var addQuery = baseQuery()
        addQuery[kSecValueData as String] = data
        if let access = makeAccessForEnvironmentLoader() {
            addQuery[kSecAttrAccess as String] = access
        } else {
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        }

        var status = SecItemAdd(addQuery as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(baseQuery() as CFDictionary, [kSecValueData as String: data] as CFDictionary)
            if status != errSecSuccess, saveViaSecurityCLI(data: data) {
                return
            }
        } else if status != errSecSuccess, addQuery[kSecAttrAccess as String] != nil {
            addQuery.removeValue(forKey: kSecAttrAccess as String)
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            status = SecItemAdd(addQuery as CFDictionary, nil)
        }

        guard status == errSecSuccess else {
            throw KeychainError.securityError(status)
        }
    }

    private func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.serviceName,
            kSecAttrAccount as String: accountName
        ]
    }

    private func makeAccessForEnvironmentLoader() -> SecAccess? {
        let trustedApplications = [
            trustedApplication(path: nil),
            trustedApplication(path: "/usr/bin/security")
        ].compactMap { $0 }

        guard !trustedApplications.isEmpty else { return nil }

        var access: SecAccess?
        let status = SecAccessCreate(
            Self.serviceName as CFString,
            trustedApplications as CFArray,
            &access
        )
        return status == errSecSuccess ? access : nil
    }

    private func trustedApplication(path: String?) -> SecTrustedApplication? {
        var application: SecTrustedApplication?
        let status: OSStatus

        if let path {
            status = path.withCString { SecTrustedApplicationCreateFromPath($0, &application) }
        } else {
            status = SecTrustedApplicationCreateFromPath(nil, &application)
        }

        return status == errSecSuccess ? application : nil
    }

    // MARK: - /usr/bin/security Fallbacks

    private func saveViaSecurityCLI(data: Data) -> Bool {
        // Pipe hex-encoded secret over stdin to `security -i` so the key never appears in process arguments.
        let hexSecret = data.map { String(format: "%02x", $0) }.joined()
        var commandParts = [
            "add-generic-password",
            "-U",
            "-s", securityQuoted(Self.serviceName),
            "-a", securityQuoted(accountName),
            "-T", securityQuoted("/usr/bin/security")
        ]
        if let appPath = currentAppTrustPath {
            commandParts += ["-T", securityQuoted(appPath)]
        }
        commandParts += ["-X", hexSecret]

        let result = runSecurityCLI(arguments: ["-i"], standardInput: commandParts.joined(separator: " ") + "\n")
        return result.succeeded
    }

    private func readViaSecurityCLI() -> String? {
        let result = runSecurityCLI(arguments: [
            "find-generic-password",
            "-s", Self.serviceName,
            "-a", accountName,
            "-w"
        ])
        guard result.succeeded else { return nil }
        let trimmed = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func deleteViaSecurityCLI() -> Bool {
        for _ in 0..<5 {
            guard apiKeyExists() else { return true }
            let result = runSecurityCLI(arguments: [
                "delete-generic-password",
                "-s", Self.serviceName,
                "-a", accountName
            ])
            if !result.succeeded {
                return !apiKeyExists()
            }
        }
        return !apiKeyExists()
    }

    private var currentAppTrustPath: String? {
        let bundleURL = Bundle.main.bundleURL
        if bundleURL.pathExtension == "app" {
            return bundleURL.path
        }
        return Bundle.main.executablePath
    }

    private func securityQuoted(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    private func runSecurityCLI(arguments: [String], standardInput: String? = nil) -> (succeeded: Bool, stdout: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = arguments

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let stdinPipe: Pipe? = standardInput != nil ? Pipe() : nil
        if let stdinPipe {
            process.standardInput = stdinPipe
        }

        do {
            try process.run()
        } catch {
            return (false, "")
        }

        try? stdoutPipe.fileHandleForWriting.close()
        try? stderrPipe.fileHandleForWriting.close()

        if let standardInput, let stdinPipe {
            if let inputData = standardInput.data(using: .utf8) {
                try? stdinPipe.fileHandleForWriting.write(contentsOf: inputData)
            }
            try? stdinPipe.fileHandleForWriting.close()
        }

        let outData = (try? stdoutPipe.fileHandleForReading.readToEnd()) ?? Data()
        _ = try? stderrPipe.fileHandleForReading.readToEnd()
        process.waitUntilExit()

        let stdout = String(data: outData, encoding: .utf8) ?? ""
        return (process.terminationStatus == 0, stdout)
    }
}

enum KeychainError: LocalizedError {
    case invalidString
    case securityError(OSStatus)

    var errorDescription: String? {
        switch self {
        case .invalidString:
            return "The API key could not be encoded or decoded."
        case .securityError(let status):
            if status == errSecInvalidOwnerEdit {
                return "macOS Keychain blocked updating the existing \(KeychainManager.serviceName) item because it was created by a differently signed build. Open Keychain Access, delete \(KeychainManager.serviceName), and try again."
            }
            if let message = SecCopyErrorMessageString(status, nil) as String? {
                return message
            }
            return "Keychain returned OSStatus \(status)."
        }
    }
}
