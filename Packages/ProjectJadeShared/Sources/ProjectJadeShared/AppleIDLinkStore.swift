//
//  AppleIDLinkStore.swift
//  ProjectJadeShared
//
//  Sign in with Apple: links Jade to the user's Apple ID. The link is stored in iCloud Keychain,
//  so every device signed in to the same Apple ID shows it as linked. The push relay records the
//  Apple user id next to each device token (verified with Apple's signed identity token), which
//  ties all of the user's devices together on the server.
//

import AuthenticationServices
import SwiftUI

public struct AppleIDLink: Codable, Equatable, Sendable {
    public var userID: String
    public var name: String?
    public var email: String?
    public var linkedAt: Date
}

@MainActor
public final class AppleIDLinkStore: ObservableObject {
    public static let shared = AppleIDLinkStore()

    @Published public private(set) var link: AppleIDLink?
    @Published public private(set) var lastError: String?

    /// Apple's signed token from the most recent sign-in (valid ~10 minutes); handed to the push relay once.
    private(set) var pendingIdentityToken: String?

    private static let service = "com.projectjade.appleid"
    private static let account = "link"

    private init() {
        link = Self.load()
    }

    public var isLinked: Bool { link != nil }

    /// Configure the Sign in with Apple request.
    public func prepare(_ request: ASAuthorizationAppleIDRequest) {
        request.requestedScopes = [.fullName, .email]
    }

    /// Handle the Sign in with Apple result.
    public func complete(_ result: Result<ASAuthorization, Error>) {
        switch result {
        case .success(let authorization):
            guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential else { return }
            // Apple only sends name and email on the very first sign-in; keep what we already had.
            let name = credential.fullName.flatMap {
                PersonNameComponentsFormatter.localizedString(from: $0, style: .default)
            }.flatMap { $0.isEmpty ? nil : $0 }
            let updated = AppleIDLink(
                userID: credential.user,
                name: name ?? (link?.userID == credential.user ? link?.name : nil),
                email: credential.email ?? (link?.userID == credential.user ? link?.email : nil),
                linkedAt: Date()
            )
            link = updated
            lastError = nil
            save(updated)
            pendingIdentityToken = credential.identityToken.flatMap { String(data: $0, encoding: .utf8) }
            Task { await PushRegistrationService.shared.appleIDDidLink() }
        case .failure(let error):
            if (error as? ASAuthorizationError)?.code == .canceled { return }
            lastError = error.localizedDescription
        }
    }

    public func unlink() {
        link = nil
        pendingIdentityToken = nil
        SyncedKeychain.delete(service: Self.service, account: Self.account)
    }

    func consumeIdentityToken() -> String? {
        defer { pendingIdentityToken = nil }
        return pendingIdentityToken
    }

    /// On launch: pick up a link made on another device, and drop it if the Apple ID was revoked
    /// (Settings > Apple ID > Sign in with Apple > Stop using).
    public func refreshCredentialState() async {
        link = Self.load()
        guard let userID = link?.userID else { return }
        let state: ASAuthorizationAppleIDProvider.CredentialState? = await withCheckedContinuation { continuation in
            ASAuthorizationAppleIDProvider().getCredentialState(forUserID: userID) { state, error in
                continuation.resume(returning: error == nil ? state : nil)
            }
        }
        if state == .revoked {
            unlink()
        }
    }

    private static func load() -> AppleIDLink? {
        guard let data = SyncedKeychain.read(service: service, account: account).data else { return nil }
        return try? JSONDecoder().decode(AppleIDLink.self, from: data)
    }

    private func save(_ link: AppleIDLink) {
        if let data = try? JSONEncoder().encode(link) {
            SyncedKeychain.write(service: Self.service, account: Self.account, data: data)
        }
    }
}

/// Settings section: link or show the Apple ID.
public struct AppleIDLinkSection: View {
    @ObservedObject private var store = AppleIDLinkStore.shared
    @Environment(\.colorScheme) private var colorScheme
    @State private var confirmUnlink = false

    public init() {}

    public var body: some View {
        Section {
            if let link = store.link {
                HStack(spacing: 12) {
                    Image(systemName: "apple.logo")
                        .font(.system(size: 20))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(link.name ?? "Apple ID linked")
                            .font(SharedAppTheme.body)
                        Text(link.email ?? "Linked \(link.linkedAt.formatted(date: .abbreviated, time: .omitted))")
                            .font(SharedAppTheme.caption)
                            .foregroundStyle(SharedAppTheme.secondaryText)
                    }
                    Spacer()
                    Button("Unlink", role: .destructive) { confirmUnlink = true }
                        .buttonStyle(.borderless)
                }
            } else {
                SignInWithAppleButton(.signIn) { request in
                    store.prepare(request)
                } onCompletion: { result in
                    store.complete(result)
                }
                .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
                .frame(height: 40)
                .frame(maxWidth: 320)
            }
            if let error = store.lastError {
                Text(error)
                    .font(SharedAppTheme.caption)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("Apple ID")
        } footer: {
            Text("Links Jade to your Apple ID so your Mac, iPad and iPhone are recognized as yours, including for push notifications. Your settings already sync through the iCloud account on each device.")
        }
        .confirmationDialog("Unlink your Apple ID from Jade?", isPresented: $confirmUnlink, titleVisibility: .visible) {
            Button("Unlink", role: .destructive) { store.unlink() }
        } message: {
            Text("Sync through iCloud keeps working. You can link again any time.")
        }
        .task { await store.refreshCredentialState() }
    }
}
