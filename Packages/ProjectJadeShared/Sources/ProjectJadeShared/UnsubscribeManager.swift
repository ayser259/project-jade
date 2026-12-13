//
//  UnsubscribeManager.swift
//  ProjectJadeShared
//
//  Unsubscribe tool: every sender in the inbox, most mail first, with their unsubscribe link,
//  an Unsubscribe button and a 30-day snooze. Unsubscribed / snoozed state syncs through iCloud.
//

import SwiftUI

// MARK: - State (synced)

public struct UnsubscribeSenderState: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable {
        case unsubscribed
        case snoozed
    }

    public var status: Status
    public var at: Date
    /// For a snooze: when the sender comes back.
    public var until: Date?
}

/// Per-sender unsubscribe / snooze decisions, stored in UserDefaults and synced by `SettingsCloudSync`.
public enum UnsubscribeStateStore {
    static let defaultsKey = "unsubscribe.state.v1"
    public static let snoozeDays = 30

    public static func load(_ defaults: UserDefaults = .standard) -> [String: UnsubscribeSenderState] {
        guard let data = defaults.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode([String: UnsubscribeSenderState].self, from: data) else {
            return [:]
        }
        return decoded
    }

    static func save(_ states: [String: UnsubscribeSenderState], _ defaults: UserDefaults = .standard) {
        if let data = SettingsCloudSync.stableEncode(states) {
            defaults.set(data, forKey: defaultsKey)
        }
    }

    public static func markUnsubscribed(_ sender: String, now: Date = Date()) {
        var states = load()
        states[InterestProfileStore.senderKey(sender)] = UnsubscribeSenderState(status: .unsubscribed, at: now, until: nil)
        save(states)
    }

    public static func snooze(_ sender: String, now: Date = Date()) {
        var states = load()
        let until = Calendar.current.date(byAdding: .day, value: snoozeDays, to: now) ?? now
        states[InterestProfileStore.senderKey(sender)] = UnsubscribeSenderState(status: .snoozed, at: now, until: until)
        save(states)
    }

    public static func restore(_ sender: String) {
        var states = load()
        states.removeValue(forKey: InterestProfileStore.senderKey(sender))
        save(states)
    }

    /// Hidden from the main list: unsubscribed, or snoozed and the 30 days haven't passed.
    public static func isHidden(_ state: UnsubscribeSenderState?, now: Date = Date()) -> Bool {
        guard let state else { return false }
        switch state.status {
        case .unsubscribed: return true
        case .snoozed: return (state.until ?? .distantPast) > now
        }
    }
}

// MARK: - Sender rows

public struct UnsubscribeSenderRow: Identifiable, Equatable, Sendable {
    public let id: String          // lowercased address
    public let displayName: String
    public let emailCount: Int
    public let unreadCount: Int
    public let latestGmailId: String
    public let accountEmail: String
    public let latestReceived: Date

    /// Senders by email volume, most first. One row per address across accounts.
    public static func rows(from emails: [EmailListItem]) -> [UnsubscribeSenderRow] {
        struct Acc { var name: String; var count = 0; var unread = 0; var latest: EmailListItem; var latestDate: Date }
        var bySender: [String: Acc] = [:]
        for email in emails {
            let key = InterestProfileStore.senderKey(email.sender)
            guard key.contains("@") else { continue }
            let date = EmailListItemDisplay.parseReceivedAt(email.received_at) ?? .distantPast
            var acc = bySender[key] ?? Acc(name: email.sender_name ?? email.sender, latest: email, latestDate: date)
            acc.count += 1
            if !email.is_read { acc.unread += 1 }
            if date > acc.latestDate {
                acc.latest = email
                acc.latestDate = date
                if let name = email.sender_name, !name.isEmpty { acc.name = name }
            }
            bySender[key] = acc
        }
        return bySender.map { key, acc in
            UnsubscribeSenderRow(
                id: key,
                displayName: acc.name,
                emailCount: acc.count,
                unreadCount: acc.unread,
                latestGmailId: acc.latest.gmail_id,
                accountEmail: acc.latest.account_email,
                latestReceived: acc.latestDate
            )
        }
        .sorted { $0.emailCount != $1.emailCount ? $0.emailCount > $1.emailCount : $0.id < $1.id }
    }
}

/// Looks up each sender's List-Unsubscribe headers once (one Gmail metadata call) and remembers the answer.
actor UnsubscribeOptionsCache {
    static let shared = UnsubscribeOptionsCache()

    enum Lookup: Sendable, Equatable {
        case found(UnsubscribeOptions)
        case none
    }

    private var cache: [String: Lookup] = [:]
    private var inFlight: [String: Task<Lookup, Never>] = [:]
    private var running = 0
    private let maxConcurrent = 4

    func options(for row: UnsubscribeSenderRow) async -> Lookup {
        if let cached = cache[row.id] { return cached }
        if let task = inFlight[row.id] { return await task.value }
        let task = Task<Lookup, Never> {
            await self.acquire()
            let options = await UnsubscribeService.shared.getUnsubscribeOptions(
                gmailId: row.latestGmailId,
                accountEmail: row.accountEmail
            )
            self.release()
            return options.map { .found($0) } ?? .none
        }
        inFlight[row.id] = task
        let result = await task.value
        inFlight[row.id] = nil
        cache[row.id] = result
        return result
    }

    private func acquire() async {
        while running >= maxConcurrent {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        running += 1
    }

    private func release() {
        running -= 1
    }
}

// MARK: - View

public struct UnsubscribeManagerView: View {
    @State private var rows: [UnsubscribeSenderRow] = []
    @State private var states: [String: UnsubscribeSenderState] = [:]
    @State private var lookups: [String: UnsubscribeOptionsCache.Lookup] = [:]
    @State private var working: Set<String> = []
    @State private var notice: String?
    @State private var isLoading = true
    @State private var showHidden = false
    @State private var onlyWithLinks = false
    @State private var confirmRow: UnsubscribeSenderRow?
    @Environment(\.openURL) private var openURL

    public init() {}

    private var visibleRows: [UnsubscribeSenderRow] {
        let now = Date()
        return rows.filter { row in
            guard !UnsubscribeStateStore.isHidden(states[row.id], now: now) else { return false }
            if onlyWithLinks, case .none? = lookups[row.id] { return false }
            return true
        }
    }

    private var hiddenRows: [UnsubscribeSenderRow] {
        let now = Date()
        return rows.filter { UnsubscribeStateStore.isHidden(states[$0.id], now: now) }
    }

    public var body: some View {
        List {
            if let notice {
                Section {
                    Text(notice)
                        .font(SharedAppTheme.caption)
                        .foregroundStyle(SharedAppTheme.secondaryText)
                }
            }

            Section {
                if isLoading {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                } else if visibleRows.isEmpty {
                    Text("No senders to show. Refresh your mail to load senders.")
                        .foregroundStyle(SharedAppTheme.secondaryText)
                } else {
                    ForEach(visibleRows) { row in
                        senderRow(row)
                            .task { await lookUp(row) }
                    }
                }
            } header: {
                HStack {
                    Text("\(visibleRows.count) senders, most mail first")
                    Spacer()
                    Toggle("Only with unsubscribe links", isOn: $onlyWithLinks)
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .font(.caption)
                        .fixedSize()
                }
            }

            if !hiddenRows.isEmpty {
                Section {
                    DisclosureGroup(isExpanded: $showHidden) {
                        ForEach(hiddenRows) { row in
                            hiddenRow(row)
                        }
                    } label: {
                        Text("Unsubscribed and snoozed (\(hiddenRows.count))")
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(SharedAppTheme.primaryBackground)
        .navigationTitle("Unsubscribe")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .confirmationDialog(
            "Unsubscribe from \(confirmRow?.displayName ?? "this sender")?",
            isPresented: Binding(get: { confirmRow != nil }, set: { if !$0 { confirmRow = nil } }),
            titleVisibility: .visible,
            presenting: confirmRow
        ) { row in
            Button("Unsubscribe", role: .destructive) {
                Task { await unsubscribe(row) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { row in
            Text(methodDescription(for: row))
        }
        .task { await load() }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
            let latest = UnsubscribeStateStore.load()
            if latest != states { states = latest }
        }
    }

    // MARK: Rows

    @ViewBuilder
    private func senderRow(_ row: UnsubscribeSenderRow) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(row.displayName)
                    .font(SharedAppTheme.subheadline.weight(.semibold))
                    .foregroundStyle(SharedAppTheme.primaryText)
                    .lineLimit(1)
                Text(row.id)
                    .font(SharedAppTheme.caption)
                    .foregroundStyle(SharedAppTheme.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 6) {
                    Text("\(row.emailCount) \(row.emailCount == 1 ? "email" : "emails")\(row.unreadCount > 0 ? " · \(row.unreadCount) unread" : "")")
                    linkBadge(row)
                }
                .font(SharedAppTheme.caption)
                .foregroundStyle(SharedAppTheme.secondaryText)
            }
            Spacer(minLength: 8)
            if working.contains(row.id) {
                ProgressView().controlSize(.small)
            } else {
                Button("Snooze 30 Days") {
                    UnsubscribeStateStore.snooze(row.id)
                    states = UnsubscribeStateStore.load()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Hide this sender here for 30 days")

                Button("Unsubscribe") {
                    confirmRow = row
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!hasOptions(row))
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func linkBadge(_ row: UnsubscribeSenderRow) -> some View {
        switch lookups[row.id] {
        case nil:
            Text("· checking…")
        case .none?:
            Text("· no unsubscribe link")
        case .found(let options)?:
            if let url = options.browserURL {
                Button {
                    openURL(url)
                } label: {
                    Text("· \(options.supportsOneClick ? "one-click" : (options.mailtoAddress != nil ? "by email" : "web")) · \(url.host ?? "link")")
                        .underline()
                }
                .buttonStyle(.plain)
                .foregroundStyle(SharedAppTheme.accent)
                .help(url.absoluteString)
            } else if let address = options.mailtoAddress {
                Text("· by email to \(address)")
            }
        }
    }

    @ViewBuilder
    private func hiddenRow(_ row: UnsubscribeSenderRow) -> some View {
        let state = states[row.id]
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.displayName).lineLimit(1)
                Group {
                    if state?.status == .snoozed, let until = state?.until {
                        Text("Snoozed until \(until.formatted(date: .abbreviated, time: .omitted))")
                    } else {
                        Text("Unsubscribed \(state?.at.formatted(date: .abbreviated, time: .omitted) ?? "")")
                    }
                }
                .font(SharedAppTheme.caption)
                .foregroundStyle(SharedAppTheme.secondaryText)
            }
            Spacer()
            Button("Show Again") {
                UnsubscribeStateStore.restore(row.id)
                states = UnsubscribeStateStore.load()
            }
            .buttonStyle(.borderless)
        }
    }

    // MARK: Actions

    private func hasOptions(_ row: UnsubscribeSenderRow) -> Bool {
        if case .found? = lookups[row.id] { return true }
        return false
    }

    private func methodDescription(for row: UnsubscribeSenderRow) -> String {
        guard case .found(let options)? = lookups[row.id] else { return "" }
        if options.supportsOneClick { return "This sender supports one-click unsubscribe." }
        if let address = options.mailtoAddress { return "An unsubscribe email will be sent from \(row.accountEmail) to \(address)." }
        return "Their unsubscribe page will open in your browser to finish."
    }

    private func lookUp(_ row: UnsubscribeSenderRow) async {
        guard lookups[row.id] == nil else { return }
        let result = await UnsubscribeOptionsCache.shared.options(for: row)
        lookups[row.id] = result
    }

    private func unsubscribe(_ row: UnsubscribeSenderRow) async {
        guard case .found(let options)? = lookups[row.id] else { return }
        working.insert(row.id)
        let result = await UnsubscribeService.shared.executeUnsubscribe(options: options, userEmail: row.accountEmail)
        working.remove(row.id)
        if result.success {
            UnsubscribeStateStore.markUnsubscribed(row.id)
            notice = "Unsubscribed from \(row.displayName)."
        } else if result.requiresManualAction, let url = result.manualActionURL {
            openURL(url)
            UnsubscribeStateStore.markUnsubscribed(row.id)
            notice = "Opened \(row.displayName)'s unsubscribe page in your browser. Finish there; use Show Again below if it didn't work."
        } else {
            notice = "Couldn't unsubscribe from \(row.displayName): \(result.message)"
        }
        states = UnsubscribeStateStore.load()
    }

    private func load() async {
        let snapshot = await DashboardDataManager.shared.loadCachedSnapshot()
        let emails = snapshot?.allEmails ?? []
        let built = UnsubscribeSenderRow.rows(from: emails)
        rows = built
        states = UnsubscribeStateStore.load()
        isLoading = false
    }
}
