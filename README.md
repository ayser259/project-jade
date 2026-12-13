# Jade

An inbox management app for iPhone, iPad and Mac that helps you get to inbox zero and stay there.

## Repository layout

| Path | What it is |
| --- | --- |
| `ProjectJade.xcworkspace` | Open this. It contains both app projects. |
| `iOS/ProjectJade` | iPhone and iPad app (SwiftUI, iOS 18.5+). iPad uses a split-view layout (`AdaptiveRootView`). |
| `Mac/ProjectJadeMac` | Mac app (SwiftUI, macOS 26.2+). |
| `Packages/ProjectJadeShared` | Swift package shared by both apps: Gmail sync, caches, AI, vault, and most views. |

App folders use Xcode synchronized groups, so new `.swift` files are picked up automatically.

## Features

- **Mail**: multiple Gmail accounts, unified and per-account mailboxes, threads, reply / reply all, Catch Up review flow, senders and unsubscribe.
- **AI** (bring your own OpenAI or Anthropic key, Settings → Keys):
  - Per-email summaries and suggested replies. Apple's on-device model runs these automatically when available; cloud models only run when you tap, and results are cached.
  - Quick Reply drafting with the whole thread as context.
  - Stories (newsletter insight cards) and the Daily Brief, with brief items addable to Action Items.
  - A daily per-feature request budget (`LLMUsageBudget`) caps cloud spend.
- **Mailbox analysis**: volume trend, categories, top senders, rarely opened newsletters and people waiting on you. Optional AI read-out sends totals only.
- **Notifications** (opt in, Settings → Notifications): new mail from people, badge, daily reminder, quiet hours. Uses iOS background app refresh and a 15-minute check on Mac; no push server needed.
- **Calendar and Action Items** backed by an Obsidian-style vault.

## Setup

1. Open `ProjectJade.xcworkspace` in Xcode.
2. Set your development team for the `ProjectJade` and `ProjectJadeMac` targets.
3. Google OAuth client IDs live in each app's `Info.plist` (`GIDClientID`). See `PROJECT_JADE_MANUAL_SETUP.md` for portal setup.
4. Build and run. Add an AI key in Settings → Keys to enable cloud AI features.

## Tests

- Shared package: `swift test` in `Packages/ProjectJadeShared`, or the package scheme in Xcode.
- App tests: `ProjectJadeTests` and `ProjectJadeMacTests` schemes.

## Not in v1

Search, compose new / forward, the Mac Planner view, APNs push and CloudKit sync (both need a paid Apple Developer Program membership).
