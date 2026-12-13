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

    /// Keys are a row's id: "<account>|<sender>". (Early builds keyed by sender alone; those still apply.)
    public static func markUnsubscribed(_ key: String, now: Date = Date()) {
        var states = load()
        states[key] = UnsubscribeSenderState(status: .unsubscribed, at: now, until: nil)
        save(states)
    }

    public static func snooze(_ key: String, now: Date = Date()) {
        var states = load()
        let until = Calendar.current.date(byAdding: .day, value: snoozeDays, to: now) ?? now
        states[key] = UnsubscribeSenderState(status: .snoozed, at: now, until: until)
        save(states)
    }

    public static func restore(_ row: UnsubscribeSenderRow) {
        var states = load()
        states.removeValue(forKey: row.id)
        states.removeValue(forKey: row.sender)
        save(states)
    }

    /// Hidden from the main list: unsubscribed, or snoozed and the 30 days haven't passed.
    public static func state(for row: UnsubscribeSenderRow, in states: [String: UnsubscribeSenderState]) -> UnsubscribeSenderState? {
        states[row.id] ?? states[row.sender]
    }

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
    public let id: String          // "<account>|<sender>", lowercased
    public let sender: String      // lowercased address
    public let displayName: String
    public let emailCount: Int
    public let unreadCount: Int
    public let latestGmailId: String
    public let accountEmail: String
    public let latestReceived: Date

    /// One row per sender per account it mails, most email first. A sender that mails two of your
    /// accounts gets a row in each, with that account's count.
    public static func rows(from emails: [EmailListItem]) -> [UnsubscribeSenderRow] {
        struct Acc { var sender: String; var name: String; var count = 0; var unread = 0; var latest: EmailListItem; var latestDate: Date }
        var bySender: [String: Acc] = [:]
        for email in emails {
            let sender = InterestProfileStore.senderKey(email.sender)
            guard sender.contains("@") else { continue }
            let key = "\(email.account_email.lowercased())|\(sender)"
            let date = EmailListItemDisplay.parseReceivedAt(email.received_at) ?? .distantPast
            var acc = bySender[key] ?? Acc(sender: sender, name: email.sender_name ?? email.sender, latest: email, latestDate: date)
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
                sender: acc.sender,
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
    private enum Filter: String, CaseIterable, Identifiable {
        case all = "All"
        case withLink = "Has link"
        case unread = "Mostly unread"
        var id: String { rawValue }
    }

    private struct Toast: Equatable {
        let message: String
        let undoRowId: String?
    }

    @State private var rows: [UnsubscribeSenderRow] = []
    @State private var states: [String: UnsubscribeSenderState] = [:]
    @State private var lookups: [String: UnsubscribeOptionsCache.Lookup] = [:]
    @State private var working: Set<String> = []
    @State private var isLoading = true
    @State private var showHidden = false
    @State private var filter: Filter = .all
    @State private var search = ""
    @State private var collapsedAccounts: Set<String> = []
    @State private var confirmRow: UnsubscribeSenderRow?
    @State private var toast: Toast?
    @State private var toastTask: Task<Void, Never>?
    @State private var hoveredRowId: String?
    @Environment(\.openURL) private var openURL

    public init() {}

    // MARK: Data shaping

    private func matches(_ row: UnsubscribeSenderRow) -> Bool {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        if !query.isEmpty, !row.displayName.lowercased().contains(query), !row.sender.contains(query) {
            return false
        }
        switch filter {
        case .all: return true
        case .withLink:
            if case .found? = lookups[row.id] { return true }
            return lookups[row.id] == nil // still checking: keep until known
        case .unread: return row.emailCount > 0 && Double(row.unreadCount) / Double(row.emailCount) >= 0.5
        }
    }

    private var visibleRows: [UnsubscribeSenderRow] {
        let now = Date()
        return rows.filter { row in
            !UnsubscribeStateStore.isHidden(UnsubscribeStateStore.state(for: row, in: states), now: now) && matches(row)
        }
    }

    private var hiddenRows: [UnsubscribeSenderRow] {
        let now = Date()
        return rows.filter { UnsubscribeStateStore.isHidden(UnsubscribeStateStore.state(for: $0, in: states), now: now) }
    }

    /// Accounts with the most mail first; rows inside already sorted by volume.
    private var accountGroups: [(account: String, rows: [UnsubscribeSenderRow])] {
        let grouped = Dictionary(grouping: visibleRows, by: { $0.accountEmail.lowercased() })
        return grouped
            .map { (account: $0.key, rows: $0.value) }
            .sorted { lhs, rhs in
                let l = lhs.rows.reduce(0) { $0 + $1.emailCount }, r = rhs.rows.reduce(0) { $0 + $1.emailCount }
                return l != r ? l > r : lhs.account < rhs.account
            }
    }

    // MARK: Body

    public var body: some View {
        List {
            filterBar
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

            if isLoading {
                HStack { Spacer(); ProgressView(); Spacer() }
                    .listRowBackground(Color.clear)
            } else if rows.isEmpty {
                emptyState(
                    title: "No senders yet",
                    message: "Refresh your mail and senders will show up here, grouped by account.",
                    systemImage: "tray"
                )
            } else if accountGroups.isEmpty {
                emptyState(
                    title: search.isEmpty ? "All clear" : "No matches",
                    message: search.isEmpty
                        ? "Every sender here is unsubscribed or snoozed."
                        : "No sender matches \u{201C}\(search)\u{201D}.",
                    systemImage: search.isEmpty ? "checkmark.circle" : "magnifyingglass"
                )
            } else {
                ForEach(accountGroups, id: \.account) { group in
                    accountSection(group.account, rows: group.rows)
                }
            }

            if !hiddenRows.isEmpty {
                Section(isExpanded: $showHidden) {
                    ForEach(hiddenRows) { row in
                        hiddenRow(row)
                    }
                } header: {
                    Text("Unsubscribed and snoozed (\(hiddenRows.count))")
                }
            }
        }
        #if os(macOS)
        .listStyle(.sidebar)
        #else
        .listStyle(.insetGrouped)
        #endif
        .scrollContentBackground(.hidden)
        .background(SharedAppTheme.primaryBackground)
        .searchable(text: $search, prompt: "Search senders")
        .navigationTitle("Unsubscribe")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .overlay(alignment: .bottom) { toastView }
        .animation(.snappy, value: toast)
        .animation(.default, value: states)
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

    // MARK: Pieces

    private var filterBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Show", selection: $filter) {
                ForEach(Filter.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 360)
            if !isLoading, !rows.isEmpty {
                Text("\(visibleRows.count) senders across \(accountGroups.count) account\(accountGroups.count == 1 ? "" : "s"), most mail first")
                    .font(SharedAppTheme.caption)
                    .foregroundStyle(SharedAppTheme.secondaryText)
            }
        }
        .padding(.vertical, 4)
    }

    private func emptyState(title: String, message: String, systemImage: String) -> some View {
        ContentUnavailableView(title, systemImage: systemImage, description: Text(message))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 40)
            .listRowBackground(Color.clear)
    }

    private func accountSection(_ account: String, rows: [UnsubscribeSenderRow]) -> some View {
        let expanded = Binding(
            get: { !collapsedAccounts.contains(account) },
            set: { open in
                if open { collapsedAccounts.remove(account) } else { collapsedAccounts.insert(account) }
            }
        )
        let total = rows.reduce(0) { $0 + $1.emailCount }
        return Section(isExpanded: expanded) {
            ForEach(rows) { row in
                senderRow(row)
                    .task { await lookUp(row) }
            }
        } header: {
            HStack(spacing: 6) {
                Image(systemName: "envelope")
                Text(account)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Text("\(rows.count) senders · \(total) emails")
                    .font(.caption)
                    .foregroundStyle(SharedAppTheme.secondaryText)
            }
            .textCase(nil)
        }
    }

    @ViewBuilder
    private func senderRow(_ row: UnsubscribeSenderRow) -> some View {
        let isWorking = working.contains(row.id)
        HStack(alignment: .center, spacing: 12) {
            avatar(for: row)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(row.displayName)
                        .font(SharedAppTheme.subheadline.weight(.semibold))
                        .foregroundStyle(SharedAppTheme.primaryText)
                        .lineLimit(1)
                    methodBadge(row)
                }
                Text(row.sender)
                    .font(SharedAppTheme.caption)
                    .foregroundStyle(SharedAppTheme.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(statsLine(row))
                    .font(SharedAppTheme.caption)
                    .foregroundStyle(SharedAppTheme.secondaryText)
            }
            Spacer(minLength: 8)
            if isWorking {
                ProgressView().controlSize(.small)
            } else {
                #if os(macOS)
                macActions(row)
                    .opacity(hoveredRowId == row.id ? 1 : 0.55)
                #else
                Menu {
                    rowMenu(row)
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 20))
                        .foregroundStyle(SharedAppTheme.secondaryText)
                }
                #endif
            }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        #if os(macOS)
        .onHover { inside in hoveredRowId = inside ? row.id : (hoveredRowId == row.id ? nil : hoveredRowId) }
        #endif
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button {
                confirmRow = row
            } label: {
                Label("Unsubscribe", systemImage: "hand.raised")
            }
            .tint(.red)
            .disabled(!hasOptions(row))
            Button {
                snooze(row)
            } label: {
                Label("Snooze", systemImage: "moon.zzz")
            }
            .tint(.orange)
        }
        .contextMenu { rowMenu(row) }
    }

    @ViewBuilder
    private func rowMenu(_ row: UnsubscribeSenderRow) -> some View {
        Button(role: .destructive) {
            confirmRow = row
        } label: {
            Label("Unsubscribe…", systemImage: "hand.raised")
        }
        .disabled(!hasOptions(row))
        Button {
            snooze(row)
        } label: {
            Label("Snooze 30 Days", systemImage: "moon.zzz")
        }
        if case .found(let options)? = lookups[row.id], let url = options.browserURL {
            Divider()
            Button {
                openURL(url)
            } label: {
                Label("Open Unsubscribe Page", systemImage: "safari")
            }
        }
    }

    #if os(macOS)
    private func macActions(_ row: UnsubscribeSenderRow) -> some View {
        HStack(spacing: 6) {
            Button {
                snooze(row)
            } label: {
                Label("Snooze", systemImage: "moon.zzz")
            }
            .buttonStyle(.bordered)
            .help("Hide this sender for 30 days")

            Button {
                confirmRow = row
            } label: {
                Label("Unsubscribe", systemImage: "hand.raised")
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .disabled(!hasOptions(row))
            .help(hasOptions(row) ? methodDescription(for: row) : "This sender has no unsubscribe link")
        }
        .controlSize(.small)
        .labelStyle(.titleAndIcon)
    }
    #endif

    private func avatar(for row: UnsubscribeSenderRow) -> some View {
        let initial = row.displayName.trimmingCharacters(in: .whitespacesAndNewlines).first.map { String($0).uppercased() } ?? "?"
        let hue = Double(row.sender.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF } % 360) / 360
        return Text(initial)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 34, height: 34)
            .background(Circle().fill(Color(hue: hue, saturation: 0.45, brightness: 0.6)))
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private func methodBadge(_ row: UnsubscribeSenderRow) -> some View {
        switch lookups[row.id] {
        case nil:
            EmptyView()
        case .none?:
            badge("No link", color: SharedAppTheme.secondaryText)
        case .found(let options)?:
            if options.supportsOneClick {
                badge("One-click", color: .green)
            } else if options.mailtoAddress != nil {
                badge("By email", color: SharedAppTheme.accent)
            } else {
                badge("Web page", color: SharedAppTheme.accent)
            }
        }
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.15)))
    }

    private func statsLine(_ row: UnsubscribeSenderRow) -> String {
        var parts = ["\(row.emailCount) \(row.emailCount == 1 ? "email" : "emails")"]
        if row.unreadCount > 0 { parts.append("\(row.unreadCount) unread") }
        if row.latestReceived > .distantPast {
            parts.append("last " + row.latestReceived.formatted(.relative(presentation: .named)))
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func hiddenRow(_ row: UnsubscribeSenderRow) -> some View {
        let state = UnsubscribeStateStore.state(for: row, in: states)
        HStack(spacing: 12) {
            avatar(for: row).opacity(0.6)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.displayName).lineLimit(1)
                Group {
                    if state?.status == .snoozed, let until = state?.until {
                        Text("\(row.accountEmail) · snoozed until \(until.formatted(date: .abbreviated, time: .omitted))")
                    } else {
                        Text("\(row.accountEmail) · unsubscribed \(state?.at.formatted(date: .abbreviated, time: .omitted) ?? "")")
                    }
                }
                .font(SharedAppTheme.caption)
                .foregroundStyle(SharedAppTheme.secondaryText)
                .lineLimit(1)
            }
            Spacer()
            Button("Show Again") { restore(row) }
                .buttonStyle(.borderless)
        }
    }

    @ViewBuilder
    private var toastView: some View {
        if let toast {
            HStack(spacing: 12) {
                Text(toast.message)
                    .font(SharedAppTheme.subheadline)
                    .foregroundStyle(SharedAppTheme.primaryText)
                    .lineLimit(2)
                if let id = toast.undoRowId, let row = rows.first(where: { $0.id == id }) {
                    Button("Undo") {
                        restore(row)
                        self.toast = nil
                    }
                    .font(SharedAppTheme.subheadline.weight(.semibold))
                    .buttonStyle(.borderless)
                    .foregroundStyle(SharedAppTheme.accent)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: SharedAppTheme.cornerRadiusMedium)
                    .fill(SharedAppTheme.elevatedSurface)
                    .shadow(color: .black.opacity(0.3), radius: 10, y: 4)
            )
            .padding(.bottom, 20)
            .padding(.horizontal, 20)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    // MARK: Actions

    private func showToast(_ message: String, undo row: UnsubscribeSenderRow?) {
        toast = Toast(message: message, undoRowId: row?.id)
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            await MainActor.run { toast = nil }
        }
    }

    private func snooze(_ row: UnsubscribeSenderRow) {
        UnsubscribeStateStore.snooze(row.id)
        states = UnsubscribeStateStore.load()
        showToast("Snoozed \(row.displayName) for 30 days", undo: row)
    }

    private func restore(_ row: UnsubscribeSenderRow) {
        UnsubscribeStateStore.restore(row)
        states = UnsubscribeStateStore.load()
    }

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
            // The request can't be taken back; Undo only puts the sender back in the list.
            showToast("Unsubscribed from \(row.displayName)", undo: row)
        } else if result.requiresManualAction, let url = result.manualActionURL {
            openURL(url)
            UnsubscribeStateStore.markUnsubscribed(row.id)
            showToast("Finish unsubscribing from \(row.displayName) in your browser", undo: row)
        } else {
            showToast("Couldn't unsubscribe from \(row.displayName): \(result.message)", undo: nil)
        }
        states = UnsubscribeStateStore.load()
    }

    private func load() async {
        let snapshot = await DashboardDataManager.shared.loadCachedSnapshot()
        rows = UnsubscribeSenderRow.rows(from: snapshot?.allEmails ?? [])
        states = UnsubscribeStateStore.load()
        isLoading = false
    }
}
