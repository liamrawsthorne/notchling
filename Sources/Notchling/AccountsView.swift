import AppKit
import SwiftUI

/// The "Accounts…" window: see what was found automatically, and add
/// claude.ai accounts (session cookie) or API orgs (Admin API key).
@MainActor
struct AccountsView: View {
    @ObservedObject var usage: UsageMonitor

    @State private var webLabel = ""
    @State private var webSecret = ""
    @State private var adminLabel = ""
    @State private var adminSecret = ""
    @State private var problem: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                claudeCodeSection
                webSection
                adminSection

                Text("Keys you add are stored in your macOS Keychain and only ever sent to claude.ai or api.anthropic.com. These usage endpoints aren't officially documented, so a row may stop working if Anthropic changes them.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minWidth: 520, minHeight: 560)
    }

    // MARK: Claude Code

    private var claudeCodeSection: some View {
        let found = usage.entries.filter { $0.source == .claudeCode }

        return VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Claude Code logins", symbol: "terminal.fill",
                         detail: "Found automatically on this Mac. Notchling only reads them, and never refreshes or changes them.")

            if found.isEmpty {
                Text(usage.isRefreshing ? "Looking…" : "None found. Run `claude` and use /login.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(found) { entry in
                    AccountRow(title: entry.label, plan: entry.plan, entries: [entry], onRemove: nil)
                }
            }

            Text("Want another account here? Give it its own config folder: `CLAUDE_CONFIG_DIR=~/.claude-work claude`, then /login. Notchling will find it on the next refresh.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Button("Rescan now") { Task { await usage.refresh() } }
                .disabled(usage.isRefreshing)
        }
    }

    // MARK: claude.ai

    private var webSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("claude.ai accounts", symbol: "globe",
                         detail: "Shows the same session and weekly limits as Settings → Usage on claude.ai.")

            ForEach(usage.accounts.filter { $0.kind == .web }) { account in
                AccountRow(title: account.label, plan: nil, entries: usage.entries(for: account)) {
                    usage.removeAccount(account.id)
                }
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Name, e.g. Personal or Work", text: $webLabel)
                    HStack {
                        SecureField("sessionKey (starts with sk-ant-sid…)", text: $webSecret)
                        Button("Paste") { webSecret = NSPasteboard.general.string(forType: .string) ?? "" }
                    }
                    HStack {
                        Button("Add claude.ai account") {
                            add(kind: .web, label: webLabel, secret: webSecret) {
                                webLabel = ""
                                webSecret = ""
                            }
                        }
                        .disabled(webSecret.trimmingCharacters(in: .whitespaces).isEmpty)
                        Spacer()
                    }
                    Text("To find it: open claude.ai signed in to that account → Developer Tools (⌥⌘I) → Storage/Application → Cookies → https://claude.ai → copy the value of `sessionKey`. It's as powerful as your password, so keep it private. For a second account, sign in using a private window and then close the window without logging out, because logging out invalidates the key.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(4)
            }
        }
    }

    // MARK: API spend

    private var adminSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("API spend", symbol: "dollarsign.circle.fill",
                         detail: "Month-to-date and today's spend for a Claude Console organization.")

            ForEach(usage.accounts.filter { $0.kind == .admin }) { account in
                AccountRow(title: account.label, plan: nil, entries: usage.entries(for: account)) {
                    usage.removeAccount(account.id)
                }
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Name, e.g. Acme API", text: $adminLabel)
                    HStack {
                        SecureField("Admin API key (sk-ant-admin…)", text: $adminSecret)
                        Button("Paste") { adminSecret = NSPasteboard.general.string(forType: .string) ?? "" }
                    }
                    HStack {
                        Button("Add API organization") {
                            add(kind: .admin, label: adminLabel, secret: adminSecret) {
                                adminLabel = ""
                                adminSecret = ""
                            }
                        }
                        .disabled(adminSecret.trimmingCharacters(in: .whitespaces).isEmpty)
                        Spacer()
                    }
                    Text("Create one in the Claude Console under Settings → Admin keys (you need to be an org admin). Admin keys only work for organizations, not individual accounts.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(4)
            }

            if let problem {
                Text(problem).foregroundStyle(.red)
            }
        }
    }

    // MARK: Helpers

    private func add(kind: UsageSource, label: String, secret: String, clear: () -> Void) {
        if usage.addAccount(kind: kind, label: label, secret: secret) {
            problem = nil
            clear()
        } else {
            problem = "Couldn't save that key to the Keychain."
        }
    }

    private func sectionTitle(_ title: String, symbol: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(title, systemImage: symbol)
                .font(.headline)
            Text(detail)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct AccountRow: View {
    let title: String
    let plan: String?
    let entries: [UsageEntry]
    let onRemove: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title).fontWeight(.semibold)
                    if let plan {
                        Text(plan)
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 5)
                            .background(Color.secondary.opacity(0.15), in: Capsule())
                    }
                }
                if entries.isEmpty {
                    Text("Checking…").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(entries) { entry in
                    Text(summary(entry))
                        .font(.caption)
                        .foregroundStyle(entry.status == nil ? Color.secondary : Color.orange)
                }
            }
            Spacer()
            if let onRemove {
                Button(role: .destructive, action: onRemove) {
                    Text("Remove")
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func summary(_ entry: UsageEntry) -> String {
        if let status = entry.status { return status }
        if entry.source == .admin {
            return String(format: "$%.2f this month · $%.2f today", entry.monthSpend ?? 0, entry.todaySpend ?? 0)
        }
        var parts: [String] = []
        if entries.count > 1 { parts.append(entry.label) }
        if let session = entry.session { parts.append("5-hour \(Int(session.percent.rounded()))%") }
        if let weekly = entry.weekly { parts.append("weekly \(Int(weekly.percent.rounded()))%") }
        return parts.joined(separator: " · ")
    }
}
