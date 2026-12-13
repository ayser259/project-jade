import Foundation

/// Identifies a structured-output schema shared by the OpenAI and Claude services.
/// Passed across actors instead of raw `[String: Any]` dictionaries.
public enum LLMSchemaID: String, Sendable {
    case dailyBrief
    case storyInsights
    case quickReply
    case emailSummary
    case smartReplies
    case mailboxAnalysis
}

/// JSON Schemas for every AI feature. OpenAI receives them as-is (`strict: true`);
/// Claude receives `claudeCompatible(_:)`, which strips constraints Claude structured outputs reject.
enum LLMSchemas {
    static func schema(for id: LLMSchemaID) -> [String: Any] {
        switch id {
        case .dailyBrief: return dailyBrief
        case .storyInsights: return storyInsights
        case .quickReply: return quickReply
        case .emailSummary: return emailSummary
        case .smartReplies: return smartReplies
        case .mailboxAnalysis: return mailboxAnalysis
        }
    }

    /// Claude structured outputs do not support numeric/string/array-size constraints or `type` arrays.
    static func claudeCompatible(_ value: Any) -> Any {
        if let dict = value as? [String: Any] {
            var out: [String: Any] = [:]
            for (key, inner) in dict {
                switch key {
                case "minItems", "maxItems", "minimum", "maximum", "minLength", "maxLength", "multipleOf", "uniqueItems":
                    continue
                case "type":
                    if let types = inner as? [String] {
                        out["anyOf"] = types.map { ["type": $0] }
                    } else {
                        out[key] = inner
                    }
                default:
                    out[key] = claudeCompatible(inner)
                }
            }
            return out
        }
        if let array = value as? [Any] {
            return array.map { claudeCompatible($0) }
        }
        return value
    }

    // MARK: - Daily brief

    private static let dailyBriefItem: [String: Any] = [
        "type": "object",
        "properties": [
            "emailId": ["type": "integer"],
            "summary": ["type": "string"],
            "actionItems": [
                "type": "array",
                "items": ["type": "string"]
            ],
            "sourceLabel": ["type": ["string", "null"]]
        ],
        "required": ["emailId", "summary", "actionItems", "sourceLabel"],
        "additionalProperties": false
    ]

    private static let dailyBriefSection: [String: Any] = [
        "type": "object",
        "properties": [
            "kind": [
                "type": "string",
                "enum": ["urgentToday", "criticalReminders", "unreadFromYesterday", "receiptsAndTransactions"]
            ],
            "title": ["type": "string"],
            "items": [
                "type": "array",
                "items": dailyBriefItem,
                "maxItems": 12
            ]
        ],
        "required": ["kind", "title", "items"],
        "additionalProperties": false
    ]

    static let dailyBrief: [String: Any] = [
        "type": "object",
        "properties": [
            "introText": ["type": "string"],
            "sections": [
                "type": "array",
                "items": dailyBriefSection,
                "maxItems": 4
            ]
        ],
        "required": ["introText", "sections"],
        "additionalProperties": false
    ]

    // MARK: - Stories

    private static let singleInsight: [String: Any] = [
        "type": "object",
        "properties": [
            "summary": ["type": "string"],
            "keyPoints": [
                "type": "array",
                "items": ["type": "string"],
                "minItems": 3,
                "maxItems": 3
            ],
            "themeTag": ["type": "string"],
            "confidence": ["type": "number"]
        ],
        "required": ["summary", "keyPoints", "themeTag", "confidence"],
        "additionalProperties": false
    ]

    static let storyInsights: [String: Any] = [
        "type": "object",
        "properties": [
            "insights": [
                "type": "array",
                "items": singleInsight,
                "maxItems": 3
            ]
        ],
        "required": ["insights"],
        "additionalProperties": false
    ]

    // MARK: - Quick reply

    static let quickReply: [String: Any] = [
        "type": "object",
        "properties": [
            "reply": ["type": "string"]
        ],
        "required": ["reply"],
        "additionalProperties": false
    ]

    // MARK: - Email summary

    static let emailSummary: [String: Any] = [
        "type": "object",
        "properties": [
            "tldr": ["type": "string"],
            "keyPoints": [
                "type": "array",
                "items": ["type": "string"],
                "maxItems": 5
            ],
            "suggestedAction": ["type": "string"],
            "needsReply": ["type": "boolean"],
            "urgency": [
                "type": "string",
                "enum": ["low", "normal", "high"]
            ]
        ],
        "required": ["tldr", "keyPoints", "suggestedAction", "needsReply", "urgency"],
        "additionalProperties": false
    ]

    // MARK: - Smart replies

    private static let smartReplyOption: [String: Any] = [
        "type": "object",
        "properties": [
            "label": ["type": "string"],
            "reply": ["type": "string"]
        ],
        "required": ["label", "reply"],
        "additionalProperties": false
    ]

    static let smartReplies: [String: Any] = [
        "type": "object",
        "properties": [
            "replies": [
                "type": "array",
                "items": smartReplyOption,
                "maxItems": 3
            ]
        ],
        "required": ["replies"],
        "additionalProperties": false
    ]

    // MARK: - Mailbox analysis

    private static let mailboxRecommendation: [String: Any] = [
        "type": "object",
        "properties": [
            "title": ["type": "string"],
            "detail": ["type": "string"]
        ],
        "required": ["title", "detail"],
        "additionalProperties": false
    ]

    static let mailboxAnalysis: [String: Any] = [
        "type": "object",
        "properties": [
            "headline": ["type": "string"],
            "observations": [
                "type": "array",
                "items": ["type": "string"],
                "maxItems": 5
            ],
            "recommendations": [
                "type": "array",
                "items": mailboxRecommendation,
                "maxItems": 5
            ]
        ],
        "required": ["headline", "observations", "recommendations"],
        "additionalProperties": false
    ]
}
