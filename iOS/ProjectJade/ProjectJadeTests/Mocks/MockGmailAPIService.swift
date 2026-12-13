//
//  MockGmailAPIService.swift
//  ProjectJadeTests
//
//  Mock implementation of GmailAPIService for testing
//

import Foundation
import ProjectJadeShared

class MockGmailAPIService {
    // Test data storage
    var accounts: [GmailAccount] = []
    var messages: [String: GmailMessage] = [:] // keyed by messageId
    var messageReferences: [GmailMessageReference] = []
    var labels: [String: String] = [:]
    
    var labelStatsById: [String: GmailLabelStats] = [:]
    
    // Behavior control
    var shouldFailTokenRefresh = false
    var shouldFailAPI = false
    var shouldReturnRateLimit = false
    var apiError: GmailAPIError?
    var delay: TimeInterval = 0
    
    // Call tracking
    var tokenRefreshCallCount = 0
    var apiCallCount = 0
    
    // Initialize with test data
    init() {
        setupDefaultTestData()
    }
    
    private func setupDefaultTestData() {
        // Create a default test account
        let testAccount = GmailAccount(
            id: "test@example.com",
            email: "test@example.com",
            name: "Test User",
            accessToken: "test_access_token",
            refreshToken: "test_refresh_token",
            tokenExpiry: Date().addingTimeInterval(3600),
            lastSync: nil,
            unreadEmailsNextPageToken: nil
        )
        accounts.append(testAccount)
        
        // Create default test messages
        let testMessage = createTestGmailMessage(
            id: "msg1",
            subject: "Test Email",
            sender: "sender@example.com",
            snippet: "Test snippet"
        )
        messages["msg1"] = testMessage
        messageReferences.append(GmailMessageReference(id: "msg1", threadId: "thread1"))
        
        // Default labels
        labels = [
            "INBOX": "Inbox",
            "UNREAD": "Unread",
            "STARRED": "Starred"
        ]
    }
    
    // MARK: - Test Data Helpers
    
    func createTestGmailMessage(
        id: String,
        subject: String,
        sender: String,
        snippet: String,
        isRead: Bool = false,
        isStarred: Bool = false
    ) -> GmailMessage {
        let headers = [
            GmailHeader(name: "Subject", value: subject),
            GmailHeader(name: "From", value: sender),
            GmailHeader(name: "To", value: "test@example.com")
        ]
        
        var labelIds = ["INBOX"]
        if !isRead {
            labelIds.append("UNREAD")
        }
        if isStarred {
            labelIds.append("STARRED")
        }
        
        let payload = GmailPayload(
            mimeType: "text/plain",
            headers: headers,
            parts: nil,
            body: GmailBody(data: nil, size: nil)
        )
        
        let internalDate = String(Int(Date().timeIntervalSince1970 * 1000))
        
        return GmailMessage(
            id: id,
            threadId: "thread_\(id)",
            snippet: snippet,
            payload: payload,
            labelIds: labelIds,
            internalDate: internalDate
        )
    }
    
    func addTestMessage(_ message: GmailMessage) {
        messages[message.id] = message
        messageReferences.append(GmailMessageReference(id: message.id, threadId: message.threadId))
    }
    
    func addTestAccount(_ account: GmailAccount) {
        accounts.append(account)
    }
    
    // MARK: - Mock API Methods
    
    func getAllAccounts() -> [GmailAccount] {
        return accounts
    }
    
    func getAccount(byEmail email: String) -> GmailAccount? {
        return accounts.first { $0.email == email }
    }
    
    func getUserProfile(for account: GmailAccount) async throws -> GmailProfile {
        if shouldFailAPI {
            throw apiError ?? GmailAPIError.apiError("Mock API error")
        }
        
        if delay > 0 {
            try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        }
        
        apiCallCount += 1
        return GmailProfile(emailAddress: account.email)
    }
    
    func listMessages(
        for account: GmailAccount,
        query: String? = "is:unread in:inbox",
        labelIds: [String]? = nil,
        maxResults: Int = 50,
        pageToken: String? = nil,
        fields: String? = nil
    ) async throws -> (messages: [GmailMessageReference], nextPageToken: String?) {
        if shouldFailAPI {
            throw apiError ?? GmailAPIError.apiError("Mock API error")
        }
        
        if shouldReturnRateLimit {
            throw GmailAPIError.apiError("429 Rate Limit Exceeded")
        }
        
        if delay > 0 {
            try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        }
        
        apiCallCount += 1
        
        let filteredMessages = messageReferences.filter { ref in
            guard let message = messages[ref.id] else { return false }
            if let labelIds, !labelIds.isEmpty {
                return labelIds.allSatisfy { message.labelIds.contains($0) }
            }
            let effectiveQuery = query ?? "is:unread in:inbox"
            if effectiveQuery.contains("is:unread") {
                return message.labelIds.contains("UNREAD") && message.labelIds.contains("INBOX")
            }
            if effectiveQuery.contains("is:starred"), !effectiveQuery.contains("in:inbox") {
                return message.labelIds.contains("STARRED")
            }
            if effectiveQuery.contains("in:sent") {
                return message.labelIds.contains("SENT")
            }
            if effectiveQuery.contains("in:inbox") {
                return message.labelIds.contains("INBOX")
            }
            return message.labelIds.contains("INBOX")
        }
        
        let startIndex: Int
        if let pageToken, let tokenIndex = Int(pageToken) {
            startIndex = tokenIndex
        } else {
            startIndex = 0
        }
        let endIndex = min(startIndex + maxResults, filteredMessages.count)
        let page = startIndex < endIndex ? Array(filteredMessages[startIndex..<endIndex]) : []
        let nextPageToken = endIndex < filteredMessages.count ? String(endIndex) : nil
        return (page, nextPageToken)
    }
    
    func getMessage(
        for account: GmailAccount,
        messageId: String,
        format: String = "full"
    ) async throws -> GmailMessage {
        if shouldFailAPI {
            throw apiError ?? GmailAPIError.apiError("Mock API error")
        }
        
        if shouldReturnRateLimit {
            throw GmailAPIError.apiError("429 Rate Limit Exceeded")
        }
        
        if delay > 0 {
            try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        }
        
        apiCallCount += 1
        
        guard let message = messages[messageId] else {
            throw GmailAPIError.apiError("Message not found: \(messageId)")
        }
        
        return message
    }
    
    func batchGetMessagesMetadata(
        for account: GmailAccount,
        messageIds: [String]
    ) async throws -> [GmailMessage] {
        if shouldFailAPI {
            throw apiError ?? GmailAPIError.apiError("Mock API error")
        }
        
        apiCallCount += 1
        
        var results: [GmailMessage] = []
        for messageId in messageIds {
            if let message = messages[messageId] {
                results.append(message)
            }
        }
        
        return results
    }
    
    func getLabelStats(for account: GmailAccount, labelId: String) async throws -> GmailLabelStats {
        if shouldFailAPI {
            throw apiError ?? GmailAPIError.apiError("Mock API error")
        }
        apiCallCount += 1
        if let stats = labelStatsById[labelId] {
            return stats
        }
        let unreadRefs = messageReferences.filter { ref in
            guard let message = messages[ref.id] else { return false }
            return message.labelIds.contains("UNREAD") && message.labelIds.contains("INBOX")
        }
        return GmailLabelStats(
            id: labelId,
            name: labelId,
            messagesTotal: messageReferences.filter { messages[$0.id]?.labelIds.contains("INBOX") == true }.count,
            messagesUnread: unreadRefs.count
        )
    }

    func listAllUnreadInboxMessageRefs(
        for account: GmailAccount,
        maxTotal: Int = CatchUpLoadSupport.defaultUnreadListingCap,
        pageSize: Int = CatchUpLoadSupport.defaultPageSize
    ) async throws -> [GmailMessageReference] {
        var allRefs: [GmailMessageReference] = []
        var pageToken: String? = nil
        repeat {
            let remaining = maxTotal - allRefs.count
            guard remaining > 0 else { break }
            let (page, nextToken) = try await listMessages(
                for: account,
                query: nil,
                labelIds: ["INBOX", "UNREAD"],
                maxResults: min(pageSize, remaining),
                pageToken: pageToken
            )
            allRefs.append(contentsOf: page)
            pageToken = nextToken
        } while pageToken != nil
        return allRefs
    }

    func syncUnreadEmailMetadata(
        for account: GmailAccount,
        maxResults: Int = 1000,
        progressCallback: ((Int, Int?) async -> Void)? = nil
    ) async throws -> [EmailMetadata] {
        let refs = try await listAllUnreadInboxMessageRefs(for: account, maxTotal: maxResults)
        
        var metadata: [EmailMetadata] = []
        for ref in refs {
            if let message = messages[ref.id] {
                guard message.labelIds.contains("UNREAD"),
                      message.labelIds.contains("INBOX"),
                      !message.labelIds.contains("STARRED") else {
                    continue
                }
                let emailId = StableID.emailId(gmailId: message.id)
                let metadataItem = parseEmailMetadata(from: message, accountEmail: account.email, emailId: emailId)
                metadata.append(metadataItem)
            }
        }
        
        if let callback = progressCallback {
            await callback(metadata.count, metadata.count)
        }
        
        return metadata
    }

    func syncInboxEmailMetadata(
        for account: GmailAccount,
        maxResults: Int = 1000,
        progressCallback: ((Int, Int?) async -> Void)? = nil
    ) async throws -> [EmailMetadata] {
        let (refs, _) = try await listMessages(for: account, query: "in:inbox", maxResults: maxResults)

        var metadata: [EmailMetadata] = []
        for ref in refs {
            if let message = messages[ref.id] {
                let emailId = StableID.emailId(gmailId: message.id)
                let metadataItem = parseEmailMetadata(from: message, accountEmail: account.email, emailId: emailId)
                metadata.append(metadataItem)
            }
        }

        if let callback = progressCallback {
            await callback(metadata.count, metadata.count)
        }

        return metadata
    }

    func syncSentEmailMetadata(
        for account: GmailAccount,
        maxResults: Int = 500,
        progressCallback: ((Int, Int?) async -> Void)? = nil
    ) async throws -> [EmailMetadata] {
        let (refs, _) = try await listMessages(for: account, query: "in:sent", maxResults: maxResults)

        var metadata: [EmailMetadata] = []
        for ref in refs {
            if let message = messages[ref.id] {
                let emailId = StableID.emailId(gmailId: message.id)
                let metadataItem = parseEmailMetadata(from: message, accountEmail: account.email, emailId: emailId)
                metadata.append(metadataItem)
            }
        }

        if let callback = progressCallback {
            await callback(metadata.count, metadata.count)
        }

        return metadata
    }
    
    func markAsRead(for account: GmailAccount, messageId: String) async throws {
        if shouldFailAPI {
            throw apiError ?? GmailAPIError.apiError("Mock API error")
        }
        
        apiCallCount += 1
        
        if let message = messages[messageId] {
            var labelIds = message.labelIds
            labelIds.removeAll { $0 == "UNREAD" }
            // Note: GmailMessage is a struct, so we need to recreate it
            // For testing purposes, we'll update the stored message
            let updatedMessage = GmailMessage(
                id: message.id,
                threadId: message.threadId,
                snippet: message.snippet,
                payload: message.payload,
                labelIds: labelIds,
                internalDate: message.internalDate
            )
            messages[messageId] = updatedMessage
        }
    }
    
    func starMessage(for account: GmailAccount, messageId: String) async throws {
        if shouldFailAPI {
            throw apiError ?? GmailAPIError.apiError("Mock API error")
        }
        
        apiCallCount += 1
        
        if let message = messages[messageId] {
            var labelIds = message.labelIds
            if !labelIds.contains("STARRED") {
                labelIds.append("STARRED")
            }
            let updatedMessage = GmailMessage(
                id: message.id,
                threadId: message.threadId,
                snippet: message.snippet,
                payload: message.payload,
                labelIds: labelIds,
                internalDate: message.internalDate
            )
            messages[messageId] = updatedMessage
        }
    }
    
    // MARK: - Token Management
    
    func refreshAccessToken(refreshToken: String) async throws -> String {
        tokenRefreshCallCount += 1
        
        if shouldFailTokenRefresh {
            throw GmailAPIError.tokenRefreshFailed
        }
        
        if delay > 0 {
            try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        }
        
        return "new_access_token_\(Date().timeIntervalSince1970)"
    }
    
    // MARK: - Parsing Helpers (copied from GmailAPIService)
    
    private func parseEmailMetadata(from gmailMessage: GmailMessage, accountEmail: String, emailId: Int) -> EmailMetadata {
        let headers = extractHeaders(from: gmailMessage.payload)
        let subject = headers["subject"] ?? ""
        let isSent = gmailMessage.labelIds.contains("SENT")
        let from = headers["from"] ?? ""
        let to = headers["to"] ?? ""
        let partyHeader = isSent ? to : from
        let senderEmail = extractEmail(from: partyHeader)
        let senderName = extractName(from: partyHeader)
        
        let isRead = !gmailMessage.labelIds.contains("UNREAD")
        let isStarred = gmailMessage.labelIds.contains("STARRED")
        
        let receivedAt = parseDate(from: gmailMessage.internalDate) ?? Date()
        let dateFormatter = ISO8601DateFormatter()
        dateFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let receivedAtString = dateFormatter.string(from: receivedAt)
        
        return EmailMetadata(
            id: emailId,
            gmail_id: gmailMessage.id,
            thread_id: gmailMessage.threadId,
            subject: subject,
            sender: senderEmail,
            sender_name: senderName.isEmpty ? nil : senderName,
            snippet: gmailMessage.snippet,
            is_read: isRead,
            is_starred: isStarred,
            labels: gmailMessage.labelIds,
            received_at: receivedAtString,
            account_email: accountEmail
        )
    }
    
    private func extractHeaders(from payload: GmailPayload?) -> [String: String] {
        guard let payload = payload else { return [:] }
        var headers: [String: String] = [:]
        for header in payload.headers {
            headers[header.name.lowercased()] = header.value
        }
        return headers
    }
    
    private func extractEmail(from headerValue: String) -> String {
        if let range = headerValue.range(of: "<") {
            let emailPart = String(headerValue[range.upperBound...])
            if let endRange = emailPart.range(of: ">") {
                return String(emailPart[..<endRange.lowerBound]).trimmingCharacters(in: .whitespaces)
            }
        }
        return headerValue.trimmingCharacters(in: .whitespaces)
    }
    
    private func extractName(from headerValue: String) -> String {
        if let range = headerValue.range(of: "<") {
            let namePart = String(headerValue[..<range.lowerBound])
            return namePart.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        }
        return ""
    }
    
    private func parseDate(from internalDate: String) -> Date? {
        if let milliseconds = Double(internalDate) {
            return Date(timeIntervalSince1970: milliseconds / 1000.0)
        }
        return nil
    }
}

