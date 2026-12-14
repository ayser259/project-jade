//
//  EmailListItemDisplay.swift
//  ProjectJadeShared
//
//  Shared formatting helpers for mailbox list rows.
//

import Foundation

public enum EmailListItemDisplay {
    private static let isoFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let isoFormatterNoFraction: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    public static func isSentMail(_ email: EmailListItem) -> Bool {
        email.labels.contains("SENT")
    }

    public static func senderDisplayName(for email: EmailListItem) -> String {
        let name: String
        if let senderName = email.sender_name?.trimmingCharacters(in: .whitespacesAndNewlines), !senderName.isEmpty {
            name = senderName
        } else {
            name = email.sender
        }
        if isSentMail(email), !name.isEmpty {
            return "To: \(name)"
        }
        return name
    }

    public static func subjectDisplay(for email: EmailListItem) -> String {
        email.subject.isEmpty ? "(No Subject)" : email.subject
    }

    public static func parseReceivedAt(_ dateString: String) -> Date? {
        isoFormatter.date(from: dateString)
            ?? isoFormatterNoFraction.date(from: dateString)
            ?? legacyDateFormatter.date(from: dateString)
    }

    /// Compact relative date for list rows (Today → time, Yesterday, weekday, or MMM d).
    public static func relativeListDate(from dateString: String, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard let date = parseReceivedAt(dateString) else { return "" }

        if calendar.isDateInToday(date) {
            return listTimeFormatter.string(from: date)
        }
        if calendar.isDateInYesterday(date) {
            return "Yesterday"
        }
        if calendar.dateInterval(of: .weekOfYear, for: now)?.contains(date) == true {
            return listWeekdayFormatter.string(from: date)
        }
        return listMonthDayFormatter.string(from: date)
    }

    // Formatters are expensive to build; list rows call this once per row per render.
    private static let listTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        return formatter
    }()

    private static let listWeekdayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEE"
        return formatter
    }()

    private static let listMonthDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d"
        return formatter
    }()

    /// Abbreviated date for macOS list density.
    public static func abbreviatedListDate(from dateString: String) -> String {
        guard let date = parseReceivedAt(dateString) else { return "" }
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    private static let legacyDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSZ"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()
}
