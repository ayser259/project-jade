//
//  UnsubscribeService.swift
//  ProjectJade
//
//  Service for handling email unsubscribes via List-Unsubscribe header
//

import Foundation

public struct UnsubscribeResult {
    public let success: Bool
    public let message: String
    public let method: UnsubscribeMethod?
    public let details: String?  // Additional details for verification (URL, email address, etc.)
    public let requiresManualAction: Bool  // True if user needs to complete unsubscribe manually
    
    public var verificationInfo: String {
        guard let method = method else { return message }
        switch method {
        case .http(let url):
            if requiresManualAction {
                return "Tap to complete unsubscribe:\n\(url.host ?? url.absoluteString)"
            }
            return "Unsubscribe request sent to: \(url.host ?? url.absoluteString)\nNote: Some senders may require manual confirmation"
        case .mailto(let email):
            return "Unsubscribe email sent to: \(email)\nYou may receive a confirmation email"
        }
    }
    
    public var manualActionURL: URL? {
        guard let method = method, requiresManualAction else { return nil }
        switch method {
        case .http(let url):
            return url
        case .mailto:
            return nil  // Can't open mailto in browser for manual action
        }
    }
}

public enum UnsubscribeMethod {
    case http(url: URL)
    case mailto(email: String)
}

/// Everything a sender's List-Unsubscribe headers offer.
public struct UnsubscribeOptions: Sendable, Equatable {
    /// https links from List-Unsubscribe, in header order.
    public var webURLs: [URL] = []
    /// mailto address and optional subject/body from List-Unsubscribe.
    public var mailtoAddress: String?
    public var mailtoSubject: String?
    public var mailtoBody: String?
    /// RFC 8058: the sender accepts a one-click POST to the https link.
    public var supportsOneClick = false

    public var isEmpty: Bool { webURLs.isEmpty && mailtoAddress == nil }
    /// The link to open in a browser when nothing automatic works.
    public var browserURL: URL? { webURLs.first }

    public init() {}
}

public class UnsubscribeService {
    public static let shared = UnsubscribeService()

    private init() {}

    /// Parses List-Unsubscribe (RFC 2369) and List-Unsubscribe-Post (RFC 8058). Header names are lowercased.
    public func extractOptions(from headers: [String: String]) -> UnsubscribeOptions? {
        guard let listUnsubscribe = headers["list-unsubscribe"] else { return nil }
        var options = UnsubscribeOptions()

        // Entries are <...> separated by commas; URLs may themselves contain commas, so split on brackets.
        let pattern = try? NSRegularExpression(pattern: "<([^>]+)>")
        let range = NSRange(listUnsubscribe.startIndex..., in: listUnsubscribe)
        var entries = pattern?.matches(in: listUnsubscribe, range: range).compactMap {
            Range($0.range(at: 1), in: listUnsubscribe).map { String(listUnsubscribe[$0]) }
        } ?? []
        if entries.isEmpty {
            entries = listUnsubscribe.components(separatedBy: ",")
        }

        for raw in entries {
            let entry = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if entry.lowercased().hasPrefix("mailto:"), options.mailtoAddress == nil {
                let rest = String(entry.dropFirst(7))
                let parts = rest.split(separator: "?", maxSplits: 1).map(String.init)
                let address = parts.first?.removingPercentEncoding ?? parts.first ?? ""
                guard address.contains("@") else { continue }
                options.mailtoAddress = address
                if parts.count > 1, let query = URLComponents(string: "x:?\(parts[1])")?.queryItems {
                    options.mailtoSubject = query.first { $0.name.lowercased() == "subject" }?.value
                    options.mailtoBody = query.first { $0.name.lowercased() == "body" }?.value
                }
            } else if let url = URL(string: entry), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" {
                options.webURLs.append(url)
            }
        }

        let post = headers["list-unsubscribe-post"]?.lowercased() ?? ""
        options.supportsOneClick = post.contains("list-unsubscribe=one-click") && options.webURLs.contains { $0.scheme?.lowercased() == "https" }
        return options.isEmpty ? nil : options
    }

    /// Legacy single-method view of the headers.
    public func extractUnsubscribeInfo(from headers: [String: String]) -> UnsubscribeMethod? {
        guard let options = extractOptions(from: headers) else { return nil }
        if let url = options.webURLs.first { return .http(url: url) }
        if let address = options.mailtoAddress { return .mailto(email: address) }
        return nil
    }

    /// Tries, in order: RFC 8058 one-click POST, an unsubscribe email from the user's account,
    /// then hands back the link to open in the browser.
    public func executeUnsubscribe(options: UnsubscribeOptions, userEmail: String) async -> UnsubscribeResult {
        if options.supportsOneClick, let url = options.webURLs.first(where: { $0.scheme?.lowercased() == "https" }) {
            if await postOneClick(url) {
                return UnsubscribeResult(
                    success: true,
                    message: "Unsubscribed",
                    method: .http(url: url),
                    details: "One-click unsubscribe accepted by \(url.host ?? url.absoluteString)",
                    requiresManualAction: false
                )
            }
            logWarning("One-click unsubscribe failed for \(url.host ?? "?"); trying other methods", category: "Unsubscribe")
        }

        if let address = options.mailtoAddress {
            let result = await executeMailtoUnsubscribe(
                email: address,
                subject: options.mailtoSubject,
                body: options.mailtoBody,
                userEmail: userEmail
            )
            if result.success {
                return result
            }
        }

        if let url = options.browserURL {
            return UnsubscribeResult(
                success: false,
                message: "Finish unsubscribing in your browser",
                method: .http(url: url),
                details: url.absoluteString,
                requiresManualAction: true
            )
        }

        return UnsubscribeResult(
            success: false,
            message: "Couldn't unsubscribe automatically",
            method: nil,
            details: nil,
            requiresManualAction: false
        )
    }

    /// Legacy entry point.
    public func executeUnsubscribe(method: UnsubscribeMethod, userEmail: String) async -> UnsubscribeResult {
        var options = UnsubscribeOptions()
        switch method {
        case .http(let url): options.webURLs = [url]
        case .mailto(let email): options.mailtoAddress = email
        }
        return await executeUnsubscribe(options: options, userEmail: userEmail)
    }

    /// RFC 8058 section 3.1: POST with body "List-Unsubscribe=One-Click", no cookies, no redirects followed.
    private func postOneClick(_ url: URL) async -> Bool {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("List-Unsubscribe=One-Click".utf8)
        request.httpShouldHandleCookies = false
        request.timeoutInterval = 20
        do {
            let (_, response) = try await URLSession(configuration: .ephemeral).data(for: request)
            guard let status = (response as? HTTPURLResponse)?.statusCode else { return false }
            return (200...299).contains(status)
        } catch {
            logError("One-click unsubscribe POST failed: \(error)", category: "Unsubscribe")
            return false
        }
    }

    /// Sends the unsubscribe email from the user's account (gmail.send scope).
    private func executeMailtoUnsubscribe(email: String, subject: String?, body: String?, userEmail: String) async -> UnsubscribeResult {
        let gmailService = GmailAPIService.shared
        guard let account = gmailService.getAccount(byEmail: userEmail) else {
            return UnsubscribeResult(
                success: false,
                message: "Account not found",
                method: .mailto(email: email),
                details: "Target email: \(email)",
                requiresManualAction: false
            )
        }

        let subjectLine = (subject?.isEmpty == false ? subject! : "Unsubscribe")
        let bodyText = (body?.isEmpty == false ? body! : "Please unsubscribe me from this mailing list.")
        do {
            try await gmailService.sendEmail(for: account, to: email, subject: subjectLine, body: bodyText)
            return UnsubscribeResult(
                success: true,
                message: "Unsubscribe email sent",
                method: .mailto(email: email),
                details: "Sent from \(userEmail) to \(email)",
                requiresManualAction: false
            )
        } catch {
            return UnsubscribeResult(
                success: false,
                message: "Failed to send unsubscribe email: \(error.localizedDescription)",
                method: .mailto(email: email),
                details: "Target email: \(email)",
                requiresManualAction: false
            )
        }
    }

    /// Unsubscribe options for one email, from its headers.
    public func getUnsubscribeOptions(gmailId: String, accountEmail: String) async -> UnsubscribeOptions? {
        let gmailService = GmailAPIService.shared
        guard let account = gmailService.getAccount(byEmail: accountEmail) else { return nil }
        do {
            let gmailMessage = try await gmailService.getMessageMetadata(for: account, messageId: gmailId)
            return extractOptions(from: gmailService.extractHeaders(from: gmailMessage.payload))
        } catch {
            logError("Failed to get unsubscribe headers: \(error)", category: "Unsubscribe")
            return nil
        }
    }

    /// Unsubscribe options for an email.
    public func getUnsubscribeInfo(for email: EmailDetail, accountEmail: String) async -> UnsubscribeOptions? {
        await getUnsubscribeOptions(gmailId: email.gmail_id, accountEmail: accountEmail)
    }

    /// Unsubscribe options for a sender, from their most recent inbox email.
    public func getUnsubscribeInfoForSender(senderEmail: String, accountEmail: String) async -> UnsubscribeOptions? {
        let gmailService = GmailAPIService.shared
        guard let account = gmailService.getAccount(byEmail: accountEmail) else { return nil }
        do {
            let (messages, _) = try await gmailService.listMessages(for: account, query: "from:\(senderEmail)", maxResults: 1)
            guard let first = messages.first else { return nil }
            return await getUnsubscribeOptions(gmailId: first.id, accountEmail: accountEmail)
        } catch {
            logError("Failed to get unsubscribe info for sender: \(error)", category: "Unsubscribe")
            return nil
        }
    }
}

// MARK: - GmailAPIService Extensions

extension GmailAPIService {
    /// Send email via Gmail API (for mailto unsubscribes)
    public func sendEmail(for account: GmailAccount, to: String, subject: String, body: String) async throws {
        // Get valid access token (this will refresh if needed and update the account)
        let token = try await getValidAccessToken(for: account)
        
        let baseURL = "https://gmail.googleapis.com/gmail/v1"
        let url = URL(string: "\(baseURL)/users/me/messages/send")!
        
        // Create email message in RFC 2822 format
        let emailContent = """
        To: \(to)
        Subject: \(subject)
        Content-Type: text/plain; charset=UTF-8
        
        \(body)
        """
        
        // Base64URL encode the email content
        let emailData = emailContent.data(using: .utf8)!
        let base64Encoded = emailData.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        
        let requestBody: [String: Any] = [
            "raw": base64Encoded
        ]
        
        request.httpBody = try JSONSerialization.data(withJSONObject: requestBody)
        
        let (_, response) = try await URLSession.shared.data(for: request)
        
        guard let httpResponse = response as? HTTPURLResponse,
              (200...299).contains(httpResponse.statusCode) else {
            throw GmailAPIError.apiError("Failed to send email: \(response)")
        }
    }
}

