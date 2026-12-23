import SwiftUI

struct RemoteMailSettings: View {
    let clients: [ClientRecord]
    let changed: () -> Void
    @State private var vaultMessage: String?
    @State private var saving = false
    @State private var forgetting = false
    @State private var loading = false
    private var record: ClientRecord? { clients.first { $0.id == selected && $0.isTrusted } }

    private func vault(_ message: String, _ operation: () throws -> Void) {
        do {
            try operation()
            vaultMessage = message
        } catch let failure as MailAccountVault.Failure {
            vaultMessage = failure.localizedDescription
        } catch {
            vaultMessage =
                "Could not access accounts for this trusted client. Check the protected Keychain and the selected client."
        }
    }

    @State private var selected = RemoteMail.shared.clientID ?? ""
    @State private var mode = RemoteMail.shared.mode
    @State private var dailyLimit = RemoteMail.shared.dailyLimit
    @State private var active = RemoteMail.shared.enabled
    @State private var confirming = false
    @State private var addingSMTP = false
    @State private var senders = RemoteMail.shared.senders

    var body: some View {
        Section {
            Picker("Authorized client", selection: $selected) {
                Text("Choose a trusted client").tag("")
                ForEach(clients.filter(\.isTrusted)) { client in
                    Text("\(client.displayName) · \(client.signature?.team ?? String(client.id.prefix(12)))").tag(
                        client.id
                    )
                }
            }
            .disabled(active)
            Stepper("Attempts per 24 hours: \(dailyLimit)", value: $dailyLimit, in: 1 ... MailAttempts.dayLimit)
                .disabled(active)
            Picker("Sending permission", selection: $mode) {
                Text("Always confirm on this Mac").tag(RemoteMail.DeliveryMode.confirm)
                Text("Remote replies to the original author only").tag(RemoteMail.DeliveryMode.repliesOnly)
                Text("Remote sending to any address").tag(RemoteMail.DeliveryMode.unrestricted)
            }
            .disabled(active || record == nil)
            .onChange(of: selected) { _, _ in
                if !active { mode = .confirm }
            }
            Toggle(
                "Enable SMTP delivery",
                isOn: Binding(
                    get: { active },
                    set: { value in
                        if value {
                            confirming = true
                        } else {
                            RemoteMail.shared.disable()
                            senders = []
                            active = false
                            mode = .confirm
                            changed()
                        }
                    }
                )
            )
            .disabled(!active && !clients.contains { $0.id == selected && $0.isTrusted })
            if active {
                ForEach(senders, id: \.self) { sender in
                    HStack {
                        Text(sender)
                        Spacer()
                        Button("Remove active sender") {
                            RemoteMail.shared.removeAccount(sender)
                            senders = RemoteMail.shared.senders
                            active = RemoteMail.shared.enabled
                            if !active { mode = .confirm }
                            changed()
                        }
                    }
                }
                Button("Add SMTP account…") { addingSMTP = true }
                    .sheet(isPresented: $addingSMTP) {
                        RemoteSMTPForm(client: selected) {
                            senders = RemoteMail.shared.senders; changed()
                        }
                    }
                if senders.isEmpty {
                    Text("Add an SMTP account to enable delivery, or load a saved set for this client.")
                    Button("Load saved accounts…") { loading = true }
                } else {
                    Button("Save accounts in Keychain…") { saving = true }
                    Text(
                        "SMTP only. Each address must be explicitly configured. No Apple Mail fallback. Removing the last profile turns off Remote Mail. Changes cancel pending previews."
                    )
                }
            }
            Button("Forget saved accounts…") { forgetting = true }
            if let vaultMessage { Text(vaultMessage) }
            if clients.isEmpty {
                Text("Trust a client under Clients first. A client name alone cannot authorize sending.")
            }
        } header: {
            Text("Remote Mail")
        } footer: {
            Text(
                "Up to 2 attempts per minute. The daily limit covers all accounts. Permission applies to new sessions of this client until iMCP quits. Each message needs a one-use preview. The client must ask you in chat. iMCP cannot verify your chat approval."
            )
        }
        .onChange(of: clients) { _, _ in
            active = RemoteMail.shared.enabled
            mode = RemoteMail.shared.mode
            senders = RemoteMail.shared.senders
            if !clients.contains(where: { $0.id == selected }) { selected = "" }
        }
        .alert("Save all active accounts on this Mac?", isPresented: $saving) {
            Button("Cancel", role: .cancel) {}
            Button("Save", role: .destructive) {
                guard let record else { return }
                vault("Accounts saved for this client.") {
                    try MailAccountVault.save(RemoteMail.shared.snapshot(for: record))
                }
            }
        } message: {
            Text(
                "Replaces the saved set, including passwords, for any previous client. Removing active senders or disabling Remote Mail leaves this snapshot in Keychain."
            )
        }
        .alert("Load saved accounts for this client?", isPresented: $loading) {
            Button("Cancel", role: .cancel) {}
            Button("Load") {
                guard let record else { return }
                vault("Saved accounts loaded.") {
                    try RemoteMail.shared.restore(MailAccountVault.read(), for: record)
                    senders = RemoteMail.shared.senders
                    changed()
                }
            }
        } message: {
            Text("This client will be able to send from all accounts and aliases in the saved set.")
        }
        .alert("Delete the saved accounts from Keychain?", isPresented: $forgetting) {
            Button("Cancel", role: .cancel) {}
            Button("Forget", role: .destructive) {
                vault("Removed saved accounts.") { try MailAccountVault.delete() }
            }
        } message: {
            Text("Active accounts remain in memory until you disable Remote Mail or quit.")
        }
        .alert("Enable SMTP for this client?", isPresented: $confirming) {
            Button("Cancel", role: .cancel) {}
            Button(
                mode == .confirm ? "Enable with confirmation" : "Allow sending without Mac approval",
                role: .destructive
            ) {
                guard let record = clients.first(where: { $0.id == selected && $0.isTrusted }) else { return }
                RemoteMail.shared.authorize(record, mode: mode, dailyLimit: dailyLimit)
                senders = []
                active = RemoteMail.shared.enabled
                changed()
            }
        } message: {
            switch mode {
            case .confirm:
                Text("Each message requires confirmation on this Mac before delivery.")
            case .repliesOnly:
                Text(
                    "Anyone with this credential or trusted signature can reply to original authors without Mac approval. AI can invent content, quote private history or send without your consent. iMCP cannot verify chat approval."
                )
            case .unrestricted:
                Text(
                    "Anyone with this credential or trusted signature can send arbitrary mail and quoted history to any address without Mac approval. AI can invent content or send without your consent. iMCP cannot verify chat approval."
                )
            }
        }
    }
}

private struct RemoteSMTPForm: View {
    let client: String
    let changed: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var sender = ""
    @State private var host = ""
    @State private var username = ""
    @State private var password = ""
    @State private var port = 587
    @State private var failure: String?
    @State private var useAccountName = false
    @State private var customName = ""
    @State private var neutralGreeting = false
    @State private var imapHost = ""
    @State private var imapUsername = ""
    @State private var sentFolder = ""
    @State private var verifySent = false
    @State private var fileSent = false
    @State private var markAnswered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Send Remote Mail via SMTP").font(.headline)
            Text(
                "Use your provider’s SMTP server and an app password. Passwords stay in memory unless you explicitly save accounts to Keychain."
            )
            .fixedSize(horizontal: false, vertical: true)
            Form {
                TextField("Sender and aliases in Mail", text: $sender)
                Text("Separate addresses authorized for this login with commas.").font(.caption).fixedSize(
                    horizontal: false,
                    vertical: true
                )
                TextField("Display name for all addresses", text: $customName)
                if customName.trimmingCharacters(in: .whitespaces).isEmpty {
                    Toggle("Use name from Mail for all addresses", isOn: $useAccountName)
                }
                TextField("Provider SMTP hostname", text: $host)
                Picker("TLS", selection: $port) {
                    Text("STARTTLS · 587").tag(587)
                    Text("TLS · 465").tag(465)
                }
                TextField("Username", text: $username)
                SecureField("App password", text: $password)
                Toggle("Hide Mac name in EHLO (client.invalid)", isOn: $neutralGreeting)
                    .help("Some servers may reject a neutral SMTP greeting. This does not hide your IP address.")
                Toggle("Verify Sent copies via IMAP", isOn: $verifySent)
                    .onChange(of: verifySent) { _, enabled in
                        if !enabled { fileSent = false }
                    }
                if verifySent {
                    Toggle("Save missing Sent copies", isOn: $fileSent)
                }
                Toggle("Mark originals answered via IMAP", isOn: $markAnswered)
                if verifySent || markAnswered {
                    TextField("IMAP hostname (TLS, 993)", text: $imapHost)
                    TextField("IMAP user (optional)", text: $imapUsername)
                    Text(
                        "Use only your provider’s IMAP server. It receives the same app password and, unless specified, the SMTP username."
                    ).font(.caption).fixedSize(horizontal: false, vertical: true)
                    if verifySent {
                        TextField("Sent folder (optional)", text: $sentFolder)
                        Text("Blank detects Sent automatically. Disable saving if your provider already saves copies.")
                            .font(.caption).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if let failure {
                Text(failure).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Use SMTP") {
                    do {
                        let addresses = sender.components(separatedBy: ",").map {
                            $0.trimmingCharacters(in: .whitespaces)
                        }
                        guard let first = addresses.first else { throw AutomaticMailError.invalid }
                        let imap: MailIMAP.Settings? =
                            verifySent || markAnswered
                            ? .init(
                                host: imapHost,
                                fileSent: fileSent,
                                markAnswered: markAnswered,
                                sentFolder: verifySent ? sentFolder : "",
                                username: imapUsername,
                                verifySent: verifySent
                            ) : nil
                        try RemoteMail.shared.configure(
                            .init(
                                sender: first,
                                host: host,
                                port: port,
                                username: username,
                                password: password,
                                useAccountName: useAccountName,
                                customName: customName.trimmingCharacters(in: .whitespaces),
                                imap: imap,
                                neutralGreeting: neutralGreeting
                            ),
                            aliases: Array(addresses.dropFirst()),
                            for: client
                        )
                        password = ""
                        changed()
                        dismiss()
                    } catch { failure = error.localizedDescription }
                }
                .disabled(
                    sender.isEmpty || host.isEmpty || username.isEmpty || password.isEmpty
                        || ((verifySent || markAnswered) && !MailPolicy.hostname(imapHost))
                )
            }
        }
        .padding(24)
        .frame(width: 700)
    }
}
