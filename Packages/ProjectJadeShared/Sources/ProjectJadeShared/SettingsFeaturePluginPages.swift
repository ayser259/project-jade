//
//  SettingsFeaturePluginPages.swift
//  ProjectJadeShared
//
//  One settings page per feature (Stories, Brief) that gathers every lever in one place:
//  on/off, which mail accounts, See More / See Less history, excluded senders, model and prompt.
//

import SwiftUI

/// Form on macOS, List on iOS — matches the other Settings pages.
private struct SettingsPage<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        Group {
            #if os(macOS)
            Form { content() }
                .formStyle(.grouped)
            #else
            List { content() }
            #endif
        }
        .scrollContentBackground(.hidden)
        .background(SharedAppTheme.primaryBackground)
        .navigationTitle(title)
        .keyboardDismissControls()
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

/// Adds a sender address to an exclusion list.
private struct AddSenderField: View {
    let placeholder: String
    let onAdd: (String) -> Void
    @State private var text = ""

    var body: some View {
        HStack {
            TextField(placeholder, text: $text)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.emailAddress)
                #endif
                .autocorrectionDisabled()
                .onSubmit(add)
            Button("Add", action: add)
                .disabled(!isValid)
        }
    }

    private var isValid: Bool {
        let key = InterestProfileStore.senderKey(text)
        return key.contains("@") && key.contains(".")
    }

    private func add() {
        guard isValid else { return }
        onAdd(text)
        text = ""
    }
}

// MARK: - Stories

struct SettingsStoriesPluginView: View {
    @ObservedObject private var flags = FeatureFlagsStore.shared
    @State private var themes: [(key: String, value: Double)] = []
    @State private var senders: [(key: String, value: Double)] = []
    @State private var excluded: [String] = []
    @State private var confirmReset = false

    var body: some View {
        SettingsPage(title: "Feed") {
            Section {
                Toggle(isOn: $flags.isStoriesEnabled) {
                    Label("Feed", systemImage: "newspaper")
                }
            } footer: {
                Text("One card per newsletter sender, with a short overview and a row for each topic that opens the email.")
            }

            Section("Emails") {
                NavigationLink {
                    SettingsStoriesInclusionDetailView()
                } label: {
                    Label("Accounts and newsletter address", systemImage: "person.crop.circle")
                }
            }

            Section {
                if themes.isEmpty {
                    Text("No topics rated yet. Use See More or See Less on a Feed card.")
                        .foregroundStyle(SharedAppTheme.secondaryText)
                } else {
                    ForEach(themes, id: \.key) { entry in
                        scoreRow(
                            title: "#\(entry.key)",
                            score: entry.value,
                            onLess: { Task { await InterestProfileStore.shared.adjustTheme(entry.key, more: false); await load() } },
                            onMore: { Task { await InterestProfileStore.shared.adjustTheme(entry.key, more: true); await load() } },
                            onForget: { Task { await InterestProfileStore.shared.forgetTheme(entry.key); await load() } }
                        )
                    }
                }
            } header: {
                Text("Topics (See More / See Less)")
            } footer: {
                Text("Liked topics are favored when your Feed is built. Topics and senders you keep marking See Less are skipped.")
            }

            Section("Senders (See More / See Less)") {
                if senders.isEmpty {
                    Text("No senders rated yet.")
                        .foregroundStyle(SharedAppTheme.secondaryText)
                } else {
                    ForEach(senders, id: \.key) { entry in
                        scoreRow(
                            title: entry.key,
                            score: entry.value,
                            onLess: { Task { await InterestProfileStore.shared.adjustSender(entry.key, more: false); await load() } },
                            onMore: { Task { await InterestProfileStore.shared.adjustSender(entry.key, more: true); await load() } },
                            onForget: { Task { await InterestProfileStore.shared.forgetSender(entry.key); await load() } }
                        )
                    }
                }
            }

            Section {
                ForEach(excluded, id: \.self) { sender in
                    HStack {
                        Text(sender)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button("Include Again") {
                            Task { await InterestProfileStore.shared.includeSender(sender); await load() }
                        }
                        .buttonStyle(.borderless)
                    }
                }
                AddSenderField(placeholder: "sender@example.com") { sender in
                    Task {
                        await InterestProfileStore.shared.excludeSender(sender)
                        await StoriesFeedStore.shared.removeStories(fromSender: InterestProfileStore.senderKey(sender))
                        await load()
                    }
                }
            } header: {
                Text("Excluded senders")
            } footer: {
                Text("Newsletters from these senders never appear in your Feed. Exclude Sender on a Feed card adds to this list.")
            }

            Section("AI") {
                NavigationLink {
                    SettingsPluginModelSettingsView(kind: .stories)
                } label: {
                    Label("Model", systemImage: "cpu")
                }
                NavigationLink {
                    SettingsPluginPromptEditorView(kind: .stories)
                } label: {
                    Label("Prompt", systemImage: "text.quote")
                }
            }

            Section {
                Button("Reset See More / See Less History", role: .destructive) {
                    confirmReset = true
                }
                .disabled(themes.isEmpty && senders.isEmpty)
            } footer: {
                Text("Excluded senders are kept.")
            }
        }
        .confirmationDialog("Reset your Feed preferences?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Reset", role: .destructive) {
                Task { await InterestProfileStore.shared.resetPreferences(); await load() }
            }
            Button("Cancel", role: .cancel) {}
        }
        .task { await load() }
    }

    private func scoreRow(
        title: String,
        score: Double,
        onLess: @escaping () -> Void,
        onMore: @escaping () -> Void,
        onForget: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Text(Self.scoreLabel(score))
                .font(.caption)
                .foregroundStyle(score >= 0 ? SharedAppTheme.accent : SharedAppTheme.secondaryText)
            Button(action: onLess) { Image(systemName: "minus.circle") }
                .buttonStyle(.borderless)
                .help("See less")
            Button(action: onMore) { Image(systemName: "plus.circle") }
                .buttonStyle(.borderless)
                .help("See more")
            Button(action: onForget) { Image(systemName: "xmark.circle") }
                .buttonStyle(.borderless)
                .foregroundStyle(SharedAppTheme.secondaryText)
                .help("Forget this rating")
        }
    }

    static func scoreLabel(_ score: Double) -> String {
        switch score {
        case 0.5...: return "More"
        case 0.01..<0.5: return "A bit more"
        case -0.49..<0.01: return score < 0 ? "A bit less" : "Neutral"
        default: return "Less"
        }
    }

    private func load() async {
        let profile = await InterestProfileStore.shared.currentProfile()
        let excludedList = await InterestProfileStore.shared.excludedSenders()
        await MainActor.run {
            themes = profile.themeScores.sorted { $0.value > $1.value }.map { (key: $0.key, value: $0.value) }
            senders = profile.senderScores.sorted { $0.value > $1.value }.map { (key: $0.key, value: $0.value) }
            excluded = excludedList
        }
    }
}

// MARK: - Brief

struct SettingsBriefPluginView: View {
    @ObservedObject private var flags = FeatureFlagsStore.shared
    @State private var prefs = BriefPreferences.load()

    var body: some View {
        SettingsPage(title: "Brief") {
            Section {
                Toggle(isOn: $flags.isBriefEnabled) {
                    Label("Daily brief", systemImage: "sun.horizon")
                }
            } footer: {
                Text("Made once a day from your inbox. Use ↻ next to Brief in the sidebar to make a new one.")
            }

            Section("Emails") {
                NavigationLink {
                    SettingsBriefInclusionDetailView()
                } label: {
                    Label("Accounts included", systemImage: "person.crop.circle")
                }
            }

            Section {
                ForEach(BriefingSectionKind.allCases, id: \.self) { kind in
                    Toggle(isOn: sectionBinding(kind)) {
                        Label(kind.defaultTitle, systemImage: kind.iconName)
                    }
                }
            } header: {
                Text("Sections")
            } footer: {
                Text("Turned-off sections are left out of the next brief.")
            }

            Section {
                if prefs.senderScores.isEmpty {
                    Text("No senders rated yet. Use the ⋯ menu on a brief item for More or Less.")
                        .foregroundStyle(SharedAppTheme.secondaryText)
                } else {
                    ForEach(prefs.senderScores.sorted { $0.value > $1.value }, id: \.key) { entry in
                        HStack {
                            Text(entry.key)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Text(entry.value > 0 ? "More (\(entry.value))" : "Less (\(-entry.value))")
                                .font(.caption)
                                .foregroundStyle(entry.value > 0 ? SharedAppTheme.accent : SharedAppTheme.secondaryText)
                            Button {
                                prefs.senderScores.removeValue(forKey: entry.key)
                                prefs.save()
                            } label: {
                                Image(systemName: "xmark.circle")
                            }
                            .buttonStyle(.borderless)
                            .foregroundStyle(SharedAppTheme.secondaryText)
                            .help("Forget this rating")
                        }
                    }
                }
            } header: {
                Text("Senders (More / Less)")
            } footer: {
                Text("Senders you want more of come first. Senders marked Less twice are left out of the brief.")
            }

            Section {
                ForEach(prefs.excludedSenders, id: \.self) { sender in
                    HStack {
                        Text(sender)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button("Include Again") {
                            prefs.excludedSenders.removeAll { $0 == sender }
                            prefs.save()
                        }
                        .buttonStyle(.borderless)
                    }
                }
                AddSenderField(placeholder: "sender@example.com") { sender in
                    let key = InterestProfileStore.senderKey(sender)
                    guard !prefs.excludedSenders.contains(key) else { return }
                    prefs.excludedSenders.append(key)
                    prefs.excludedSenders.sort()
                    prefs.save()
                }
            } header: {
                Text("Excluded senders")
            } footer: {
                Text("Mail from these senders never appears in the brief. Exclude Sender in a brief item's ⋯ menu adds to this list.")
            }

            Section("AI") {
                NavigationLink {
                    SettingsPluginModelSettingsView(kind: .brief)
                } label: {
                    Label("Model", systemImage: "cpu")
                }
                NavigationLink {
                    SettingsPluginPromptEditorView(kind: .brief)
                } label: {
                    Label("Prompt", systemImage: "text.quote")
                }
            }
        }
    }

    private func sectionBinding(_ kind: BriefingSectionKind) -> Binding<Bool> {
        Binding(
            get: { prefs.includes(kind) },
            set: { isOn in
                if isOn {
                    prefs.disabledSections.remove(kind)
                } else {
                    prefs.disabledSections.insert(kind)
                }
                prefs.save()
            }
        )
    }
}
