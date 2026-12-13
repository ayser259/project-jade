import SwiftUI
import UserNotifications

/// Settings → Notifications: new important mail, badge, daily reminder, quiet hours.
public struct SettingsNotificationsView: View {
    @ObservedObject private var flags = FeatureFlagsStore.shared
    @State private var prefs = MailNotificationPreferences.load()
    @State private var permissionDenied = false

    public init() {}

    public var body: some View {
        Group {
            #if os(macOS)
            Form { sections }
                .formStyle(.grouped)
            #else
            List { sections }
            #endif
        }
        .scrollContentBackground(.hidden)
        .background(SharedAppTheme.primaryBackground)
        .navigationTitle("Notifications")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { await refreshPermission() }
        .onChange(of: prefs) { _, newValue in
            newValue.save()
            Task { await MailNotificationService.shared.applyPreferences() }
        }
    }

    @ViewBuilder
    private var sections: some View {
        Section {
            Toggle(isOn: Binding(
                get: { flags.isNotificationsEnabled },
                set: { setEnabled($0) }
            )) {
                Label("Allow notifications", systemImage: "bell")
            }
            if permissionDenied {
                Text("Notifications are blocked for Jade in System Settings. Turn them on there, then come back.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        } footer: {
            Text(checkFooter)
        }

        if flags.isNotificationsEnabled {
            Section {
                Toggle("New mail from people", isOn: $prefs.importantMail)
                Toggle("Badge with unread count", isOn: $prefs.badge)
            } header: {
                Text("Mail")
            } footer: {
                Text("Only unread mail in Primary from real senders. Newsletters, promotions and no-reply senders never notify. Several new emails arrive as one summary.")
            }

            Section {
                Toggle("Daily catch-up reminder", isOn: $prefs.dailyReminder)
                if prefs.dailyReminder {
                    Picker("Time", selection: $prefs.dailyReminderHour) {
                        ForEach(5..<23, id: \.self) { hour in
                            Text(hourLabel(hour)).tag(hour)
                        }
                    }
                }
            } header: {
                Text("Reminder")
            }

            Section {
                Toggle("Quiet hours", isOn: $prefs.quietHoursEnabled)
                if prefs.quietHoursEnabled {
                    Picker("From", selection: $prefs.quietStartHour) {
                        ForEach(0..<24, id: \.self) { Text(hourLabel($0)).tag($0) }
                    }
                    Picker("Until", selection: $prefs.quietEndHour) {
                        ForEach(0..<24, id: \.self) { Text(hourLabel($0)).tag($0) }
                    }
                }
            } header: {
                Text("Quiet hours")
            } footer: {
                Text("No banners or sounds during quiet hours. The badge still updates.")
            }
        }
    }

    private var checkFooter: String {
        #if os(macOS)
        return "Jade checks for new mail every 15 minutes while it's running."
        #else
        return "Jade checks for new mail in the background when iOS allows it (usually every 15 to 60 minutes) and whenever you open the app."
        #endif
    }

    private func hourLabel(_ hour: Int) -> String {
        guard let date = Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: Date()) else { return "\(hour):00" }
        return date.formatted(date: .omitted, time: .shortened)
    }

    private func setEnabled(_ enabled: Bool) {
        flags.isNotificationsEnabled = enabled
        Task {
            if enabled {
                let granted = await MailNotificationService.shared.requestAuthorization()
                await MainActor.run {
                    permissionDenied = !granted
                    if !granted { flags.isNotificationsEnabled = false }
                }
                if granted {
                    await MailNotificationService.shared.applyPreferences()
                    NotificationCenter.default.post(name: .mailNotificationsDidChange, object: nil)
                }
            } else {
                await MailNotificationService.shared.disable()
                NotificationCenter.default.post(name: .mailNotificationsDidChange, object: nil)
            }
        }
    }

    private func refreshPermission() async {
        let status = await MailNotificationService.shared.authorizationStatus()
        permissionDenied = status == .denied
    }
}

public extension Notification.Name {
    /// Posted when notifications are switched on or off, so apps can (re)schedule background checks.
    static let mailNotificationsDidChange = Notification.Name("JadeMailNotificationsDidChange")
}
