import Foundation
import Testing
@testable import ProjectJadeShared

struct AIFoundationTests {
    @Test("Retired model ids migrate to current ones")
    func testCanonicalModels() {
        #expect(LLMModelCatalog.canonicalModel("gpt-4o-mini", provider: .openAI) == "gpt-5.4-mini")
        #expect(LLMModelCatalog.canonicalModel("gpt-4.1", provider: .openAI) == "gpt-5.5")
        #expect(LLMModelCatalog.canonicalModel("claude-haiku-4-5", provider: .claude) == "claude-haiku-5-5")
        #expect(LLMModelCatalog.canonicalModel("claude-sonnet-4-6", provider: .claude) == "claude-sonnet-5-5")
        #expect(LLMModelCatalog.canonicalModel("claude-opus-5-5", provider: .claude) == "claude-opus-5-5")
        for model in LLMModelCatalog.claudeModels {
            #expect(LLMModelCatalog.canonicalModel(model, provider: .claude) == model)
        }
    }

    @Test("Claude-compatible schemas drop unsupported constraints")
    func testClaudeSchemaSanitizer() throws {
        let sanitized = LLMSchemas.claudeCompatible(LLMSchemas.schema(for: .dailyBrief))
        let data = try JSONSerialization.data(withJSONObject: sanitized, options: [.sortedKeys])
        let text = String(decoding: data, as: UTF8.self)
        #expect(!text.contains("maxItems"))
        #expect(!text.contains("minItems"))
        // ["string", "null"] becomes anyOf.
        #expect(text.contains("anyOf"))
        #expect(text.contains("additionalProperties"))
    }

    @Test("HTML bodies become compact plain text")
    func testHTMLExtraction() {
        let html = """
        <html><head><style>.x{color:red}</style></head><body>
        <p>Hello&nbsp;there &amp; welcome</p><script>alert(1)</script>
        <ul><li>One</li><li>Two</li></ul><p>It&#8217;s here</p></body></html>
        """
        let text = EmailTextExtractor.plainText(fromHTML: html)
        #expect(text.contains("Hello there & welcome"))
        #expect(text.contains("• One"))
        #expect(text.contains("It’s here"))
        #expect(!text.contains("alert"))
        #expect(!text.contains("color:red"))
    }

    @Test("Truncation caps prompt text")
    func testTruncation() {
        let long = String(repeating: "a", count: 50)
        let out = EmailTextExtractor.truncate(long, maxCharacters: 10)
        #expect(out.hasPrefix("aaaaaaaaaa"))
        #expect(out.contains("truncated"))
    }

    @Test("Usage budget stops at the daily cap and resets the next day")
    func testUsageBudget() async {
        let suite = "jade.tests.budget.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let budget = LLMUsageBudget(userDefaults: defaults)
        let today = Date()
        let limit = LLMUsageBudget.dailyLimits["mailbox.analysis"] ?? 0
        for _ in 0..<limit {
            #expect(await budget.consume(feature: "mailbox.analysis", now: today))
        }
        #expect(await budget.consume(feature: "mailbox.analysis", now: today) == false)
        let tomorrow = today.addingTimeInterval(86_400 * 1.5)
        #expect(await budget.consume(feature: "mailbox.analysis", now: tomorrow))
        defaults.removePersistentDomain(forName: suite)
    }
}
