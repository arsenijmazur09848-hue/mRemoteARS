// SPDX-License-Identifier: GPL-2.0-or-later
// mRemoteARS — Copyright (c) 2026 Arsenij Mazur
// See LICENSE for full text.

import SwiftUI
import MRCore

/// Asks for the master password of a file that uses a custom one.
struct UnlockSheet: View {
    @Environment(DocumentStore.self) private var store
    @State private var password = ""
    @State private var remember = true
    @State private var wrong = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(L("Unlock.Title"), systemImage: "lock.fill").font(.title3.weight(.semibold))
            Text(L("Unlock.Body", store.lockedURL?.lastPathComponent ?? ""))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            SecureField(L("Unlock.Placeholder"), text: $password)
                .onSubmit(unlock)
                .onChange(of: password) { wrong = false }
            if wrong {
                Text(L("Unlock.Wrong")).foregroundStyle(.red).font(.callout)
            }
            Toggle(L("Unlock.Remember"), isOn: $remember)
            HStack {
                Spacer()
                Button(L("Unlock.CloseFile")) { store.close() }
                    .keyboardShortcut(.cancelAction)
                Button(L("Unlock.Unlock"), action: unlock)
                    .keyboardShortcut(.defaultAction)
                    .disabled(password.isEmpty)
            }
        }
        .padding(22)
        .frame(width: 420)
        .interactiveDismissDisabled()
    }

    private func unlock() {
        guard !password.isEmpty else { return }
        if !store.unlock(with: password, remember: remember) {
            wrong = true
            password = ""
        }
    }
}

/// Sets, changes or removes the file's master password.
struct ChangeMasterPasswordSheet: View {
    @Environment(DocumentStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var newPassword = ""
    @State private var confirm = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(L("Master.Title"), systemImage: "key.fill").font(.title3.weight(.semibold))
            Text(L(store.hasCustomMasterPassword ? "Master.BodyChange" : "Master.BodySet"))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            SecureField(L("Master.New"), text: $newPassword)
            SecureField(L("Master.Confirm"), text: $confirm)
            if let error {
                Text(error).foregroundStyle(.red).font(.callout)
            }
            HStack {
                if store.hasCustomMasterPassword {
                    Button(L("Master.Remove")) { apply(MRNGCrypto.defaultPassword) }
                }
                Spacer()
                Button(L("Common.Cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(L("Master.Apply")) {
                    guard newPassword == confirm else { error = L("Master.Mismatch"); return }
                    apply(newPassword)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(newPassword.isEmpty)
            }
        }
        .padding(22)
        .frame(width: 420)
    }

    private func apply(_ value: String) {
        if let message = store.changeMasterPassword(to: value) {
            error = message
        } else {
            dismiss()
        }
    }
}
