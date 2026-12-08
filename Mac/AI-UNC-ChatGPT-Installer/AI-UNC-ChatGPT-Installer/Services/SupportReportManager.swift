import AppKit
import Foundation

@MainActor
final class SupportReportManager {
    func openMail(report: String) throws {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = ""
        components.queryItems = [
            URLQueryItem(name: "subject", value: "AI @ UNC ChatGPT Installer Support Report"),
            URLQueryItem(name: "body", value: report)
        ]

        guard let url = components.url else {
            throw SupportReportError.invalidMailURL
        }

        guard NSWorkspace.shared.open(url) else {
            throw SupportReportError.mailUnavailable
        }
    }
}

enum SupportReportError: LocalizedError {
    case invalidMailURL
    case mailUnavailable

    var errorDescription: String? {
        switch self {
        case .invalidMailURL:
            return "AI @ UNC ChatGPT Installer could not create a Mail message URL."
        case .mailUnavailable:
            return "macOS could not open a mail app for the support report. Use Copy Report to paste it into an email."
        }
    }
}
