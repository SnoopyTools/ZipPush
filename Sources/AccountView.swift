import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Account sheet: who you're signed in as, your token (hidden until you reveal it, copyable),
/// and how many GitHub Actions minutes you've used and have left this month.
struct AccountView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    let repos: [Repo]

    @AppStorage("includedActionsMinutes") private var included = 2000
    @State private var showToken = false
    @State private var copied = false
    @State private var usage: [UsageItem]?
    @State private var loading = false
    @State private var usageError: String?

    var body: some View {
        NavigationStack {
            List {
                accountSection
                tokenSection
                usageSection
            }
            .themedBackground()
            .navigationTitle("Account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .refreshable { await loadUsage() }
            .task { if usage == nil { await loadUsage() } }
        }
    }

    // MARK: Account

    private var accountSection: some View {
        Section("Signed in") {
            HStack {
                Text("User")
                Spacer()
                Text(state.user?.login ?? "–").foregroundStyle(.secondary)
            }
            HStack {
                Text("Token type")
                Spacer()
                Text(tokenKind).foregroundStyle(.secondary)
            }
            if let scopes = state.scopes {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Scopes")
                    Text(scopes.isEmpty ? "none" : scopes)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
        }
    }

    private var tokenKind: String {
        let t = state.token ?? ""
        if t.hasPrefix("github_pat_") { return "Fine-grained PAT" }
        if t.hasPrefix("ghp_") { return "Classic PAT" }
        if t.hasPrefix("gho_") { return "OAuth (device sign-in)" }
        return "Token"
    }

    // MARK: Token

    private var tokenSection: some View {
        Section {
            HStack(spacing: 10) {
                Text(showToken ? (state.token ?? "") : masked)
                    .font(.callout.monospaced())
                    .lineLimit(showToken ? nil : 1)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button { showToken.toggle() } label: {
                    Image(systemName: showToken ? "eye.slash" : "eye")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(showToken ? "Hide token" : "Show token")
                Button { copyToken() } label: {
                    Image(systemName: copied ? "checkmark.circle.fill" : "doc.on.doc")
                        .foregroundStyle(copied ? .green : Theme.indigo)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Copy token")
            }
        } header: {
            Text("API token")
        } footer: {
            Text("Anyone with this token can act on your GitHub account. Copied tokens are cleared from the clipboard after 2 minutes.")
        }
    }

    private var masked: String {
        guard let t = state.token, t.count > 8 else { return "••••••••" }
        let prefix = t.firstIndex(of: "_").map { String(t[...$0]) } ?? ""
        return prefix + String(repeating: "•", count: 12) + t.suffix(4)
    }

    private func copyToken() {
        guard let t = state.token else { return }
        UIPasteboard.general.setItems([[UTType.plainText.identifier: t]],
                                      options: [.expirationDate: Date().addingTimeInterval(120)])
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        copied = true
        Task { try? await Task.sleep(nanoseconds: 1_500_000_000); copied = false }
    }

    // MARK: Actions usage

    /// Minutes on private repos, weighted by runner type (macOS ×10, Windows ×2) — what counts against the free allowance.
    private var allowanceUsed: Double {
        let privateNames = Set(repos.filter(\.isPrivate).flatMap { [$0.fullName.lowercased(), $0.name.lowercased()] })
        let publicNames = Set(repos.filter { !$0.isPrivate }.flatMap { [$0.fullName.lowercased(), $0.name.lowercased()] })
        return (usage ?? []).filter(\.isActionsMinutes).reduce(0) { sum, item in
            let name = (item.repositoryName ?? "").lowercased()
            // Public repos on standard runners are free; unknown repos are counted to be safe.
            if publicNames.contains(name) && !privateNames.contains(name) { return sum }
            return sum + item.minutes * item.multiplier
        }
    }

    private var minutesByRunner: [(String, Double)] {
        var out: [String: Double] = [:]
        for item in (usage ?? []) where item.isActionsMinutes { out[item.runnerName, default: 0] += item.minutes }
        return out.sorted { $0.value > $1.value }
    }

    private var billed: Double {
        (usage ?? []).filter { ($0.product ?? "").lowercased() == "actions" }.reduce(0) { $0 + ($1.netAmount ?? 0) }
    }

    private var daysToReset: Int {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let now = Date()
        guard let start = cal.date(from: cal.dateComponents([.year, .month], from: now)),
              let next = cal.date(byAdding: .month, value: 1, to: start) else { return 0 }
        return max(0, cal.dateComponents([.day], from: now, to: next).day ?? 0)
    }

    @ViewBuilder
    private var usageSection: some View {
        Section {
            if loading && usage == nil {
                HStack { Spacer(); ProgressView(); Spacer() }
            } else if let usageError {
                Label(usageError, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            } else if usage != nil {
                let used = allowanceUsed
                let left = max(0, Double(included) - used)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("\(Int(left.rounded()).formatted())")
                            .font(.largeTitle.bold().monospacedDigit())
                        Text("of \(included.formatted()) min left")
                            .foregroundStyle(.secondary)
                    }
                    ProgressView(value: min(used, Double(included)), total: Double(max(included, 1)))
                        .tint(left < Double(included) * 0.1 ? .red : Theme.indigo)
                    Text("\(Int(used.rounded()).formatted()) used on private repos · resets in \(daysToReset) day\(daysToReset == 1 ? "" : "s")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)

                ForEach(minutesByRunner, id: \.0) { runner, minutes in
                    HStack {
                        Text(runner)
                        Spacer()
                        Text("\(Int(minutes.rounded()).formatted()) min").foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                HStack {
                    Text("Billed this month")
                    Spacer()
                    Text(billed, format: .currency(code: "USD")).foregroundStyle(billed > 0 ? .red : .secondary)
                }
            }

            Picker("Monthly allowance", selection: $included) {
                Text("Free – 2,000 min").tag(2000)
                Text("Pro – 3,000 min").tag(3000)
            }
            Button { openURL(URL(string: "https://github.com/settings/billing")!) } label: {
                IconLabel("Billing & spending limit on GitHub", systemImage: "creditcard.fill", color: .green)
            }
        } header: {
            Text("Actions minutes this month")
        } footer: {
            Text("Estimate from GitHub's usage report. macOS runners use 10× and Windows 2× your allowance; public repos are free. Pull down to refresh.")
        }
    }

    private func loadUsage() async {
        guard let api = state.api, let login = state.user?.login else {
            usageError = "Not signed in yet."
            return
        }
        loading = true
        defer { loading = false }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let c = cal.dateComponents([.year, .month], from: Date())
        do {
            usage = try await api.billingUsage(login: login, year: c.year ?? 2026, month: c.month ?? 1)
            usageError = nil
        } catch let e as GitHubError where [401, 403, 404].contains(e.status) {
            usageError = "GitHub won't share billing with this token. Sign out and sign in again: device sign-in now asks for it, "
                + "or use a classic token with the user scope (fine-grained: Plan, read-only)."
        } catch {
            usageError = error.localizedDescription
        }
    }
}
