//
//  BriefCandidateSelector.swift
//  ProjectJadeShared
//
//  Picks which emails go into the daily brief, and in which section, before any AI runs.
//  Looks at the last few days of inbox mail whether read or not (actionable mail you've opened
//  is still actionable), drops noise, and ranks what's left.
//

import Foundation

public enum BriefCandidateSelector {
    public enum Bucket: Equatable, Sendable {
        case needsReply
        case deadline
        case money
        case unread
        case noise
    }

    /// How far back the brief looks.
    public static let lookbackDays = 3

    public static func bucket(for email: EmailListItem) -> Bucket {
        let subject = email.subject.lowercased()
        let snippet = email.snippet.lowercased()
        let text = subject + " " + snippet
        let sender = email.sender.lowercased()
        let labels = Set(email.labels.map { $0.uppercased() })

        if isNoise(text: text, subject: subject, sender: sender, labels: labels) {
            return .noise
        }

        let automated = isAutomatedSender(sender)
        let personal = labels.contains("CATEGORY_PERSONAL")
        let peopleWords = ["reschedul", "let's", "can you", "could you", "would you", "are you available",
                           "interview", "meeting", "call with", "following up", "follow up", "quick question",
                           "your thoughts", "please confirm", "please review", "canceled", "cancelled"]
        if (!automated || personal) && (personal || peopleWords.contains(where: text.contains)) {
            return .needsReply
        }

        let deadlineWords = ["expire", "expiring", "expiration", "deadline", "due ", "due:", "overdue",
                             "appointment", "refill", "renew", "action required", "reminder", "in 1 day",
                             "days left", "last chance to", "verify your", "confirm your", "invitation:", "invite"]
        let moneyWords = ["receipt", "invoice", "statement", "bill ", "bill is", "payment", "charged",
                          "order", "refund", "purchase", "transaction", "$"]
        let isMoney = moneyWords.contains(where: text.contains)
        if text.contains("receipt") || text.contains("order confirm") || subject.contains("confirmed") {
            return .money
        }
        // A bill with a due date belongs with money, not deadlines.
        if deadlineWords.contains(where: text.contains), !(isMoney && (text.contains("statement") || text.contains("bill"))) {
            return .deadline
        }
        if isMoney {
            return .money
        }
        if !email.is_read {
            return .unread
        }
        return .noise
    }

    static func isAutomatedSender(_ sender: String) -> Bool {
        let markers = ["noreply", "no-reply", "no_reply", "donotreply", "do-not-reply", "notifications", "alerts",
                       "notify", "mailer", "messenger@", "express@", "updates@", "news@", "info@", "hello@",
                       "support@", "team@", "onboarding@", "marketing", "@email.", "@e.", "@t.", "@messages.", "@mail."]
        return markers.contains(where: sender.contains)
    }

    static func isNoise(text: String, subject: String, sender: String, labels: Set<String>) -> Bool {
        if labels.contains("CATEGORY_PROMOTIONS") || labels.contains("CATEGORY_SOCIAL") || labels.contains("CATEGORY_FORUMS") {
            return true
        }
        let noise = ["newsletter", "digest", "weekly roundup", "survey", "tell us about your experience",
                     "feedback on your", "rate your", "privacy notice", "privacy policy", "terms of service",
                     "updated our terms", "safety tips", "tips for", "cash back", "credits!", "you've got",
                     "points balance", "your balance", "shop together", "started a family cart", "webinar",
                     "% off", "sale ends", "new arrivals", "recommended for you", "details of your no-contact delivery",
                     "has been delivered", "was delivered", "out for delivery", "happenings"]
        return noise.contains(where: text.contains)
    }

    /// Unread first, then mail Gmail marked important, then newest.
    static func rank(_ emails: [EmailListItem], received: (EmailListItem) -> Date) -> [EmailListItem] {
        emails.sorted { a, b in
            if a.is_read != b.is_read { return !a.is_read }
            let ai = a.labels.contains("IMPORTANT"), bi = b.labels.contains("IMPORTANT")
            if ai != bi { return ai }
            return received(a) > received(b)
        }
    }
}
