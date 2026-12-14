# Jade for iPhone and iPad

See the [root README](../README.md) for features, setup and the repository layout.

- Entry point: `ProjectJade/ProjectJadeApp.swift`
- Root navigation: `AdaptiveRootView` (tab bar on iPhone, split view on iPad)
- Background mail checks for notifications: `MailBackgroundRefresh` in `ProjectJadeApp.swift`, identifier `com.projectjade.mail.refresh` (listed in `Info.plist` under `BGTaskSchedulerPermittedIdentifiers`)
- Most views and all services live in `Packages/ProjectJadeShared`.
