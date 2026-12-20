import SwiftUI
import UIKit

// MARK: - Helpers

private let isoFormatter = ISO8601DateFormatter()

func parseISO(_ s: String?) -> Date? { s.flatMap { isoFormatter.date(from: $0) } }

func timeAgo(_ s: String?) -> String? {
    guard let d = parseISO(s) else { return nil }
    let f = RelativeDateTimeFormatter()
    f.unitsStyle = .short
    return f.localizedString(for: d, relativeTo: Date())
}

func durationString(from: String?, to: String?) -> String? {
    guard let a = parseISO(from), let b = parseISO(to), b > a else { return nil }
    let secs = Int(b.timeIntervalSince(a))
    return secs >= 60 ? "\(secs / 60)m \(secs % 60)s" : "\(secs)s"
}

/// Icon and colour for a run, job or step.
func runStatusLook(_ status: String?, _ conclusion: String?) -> (icon: String, color: Color, label: String) {
    if status != "completed" {
        switch status {
        case "in_progress": return ("arrow.triangle.2.circlepath.circle.fill", .yellow, "Running")
        case "waiting", "pending", "requested": return ("pause.circle.fill", .orange, "Waiting")
        default: return ("clock.fill", .orange, "Queued")
        }
    }
    switch conclusion {
    case "success": return ("checkmark.circle.fill", .green, "Success")
    case "failure": return ("xmark.circle.fill", .red, "Failed")
    case "timed_out": return ("timer", .red, "Timed out")
    case "cancelled": return ("slash.circle.fill", .gray, "Cancelled")
    case "skipped": return ("forward.circle.fill", .gray, "Skipped")
    case "action_required": return ("exclamationmark.circle.fill", .orange, "Needs approval")
    default: return ("circle.fill", .gray, conclusion?.capitalized ?? "Done")
    }
}

struct StatusIcon: View {
    let status: String?
    let conclusion: String?
    var size: CGFloat = 22
    var body: some View {
        let look = runStatusLook(status, conclusion)
        Image(systemName: look.icon)
            .font(.system(size: size))
            .foregroundStyle(look.color)
            .symbolRenderingMode(.hierarchical)
    }
}

/// Files to put on a release, ready for NewReleaseView.
struct PublishRequest: Identifiable {
    let id = UUID()
    var files: [ReleaseFile]
    var tag: String
    var name: String
    var target: String
    var notes: String
}

struct ReleaseFile: Identifiable, Hashable {
    let id = UUID()
    let url: URL
    var name: String
    var size: Int {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? 0
    }
}

/// Every regular file under a folder, as release files named after the file.
func releaseFiles(in dir: URL) -> [ReleaseFile] {
    var found: [LocalFile] = []
    try? ZipPrep.scan(dir, prefix: "", into: &found)
    return found.filter { $0.mode != "120000" }
        .map { ReleaseFile(url: $0.url, name: $0.url.lastPathComponent) }
}

// MARK: - Actions hub

struct ActionsView: View {
    @EnvironmentObject var state: AppState
    let repo: Repo
    let branch: String

    enum Tab: String, CaseIterable { case runs = "Runs", artifacts = "Artifacts", workflows = "Workflows" }
    @State private var tab: Tab = .runs

    var body: some View {
        Group {
            switch tab {
            case .runs: RunsList(repo: repo)
            case .artifacts: ArtifactsList(repo: repo)
            case .workflows: WorkflowsList(repo: repo, branch: branch)
            }
        }
        .safeAreaInset(edge: .top) {
            Picker("Show", selection: $tab) {
                ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.vertical, 6)
            .background(.bar)
        }
        .navigationTitle("Actions")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: Runs

private struct RunsList: View {
    @EnvironmentObject var state: AppState
    let repo: Repo
    @State private var runs: [WorkflowRun] = []
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red) }
            if !loading && runs.isEmpty && error == nil {
                Text("No workflow runs yet.").foregroundStyle(.secondary)
            }
            ForEach(runs) { run in
                NavigationLink {
                    RunView(repo: repo, run: run)
                } label: {
                    RunRow(run: run)
                }
            }
        }
        .themedBackground()
        .overlay { if loading && runs.isEmpty { ProgressView() } }
        .refreshable { await load() }
        .task {
            await load()
            // Keep refreshing while anything is still building.
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                if Task.isCancelled { break }
                if runs.contains(where: { !$0.isFinished }) { await load() }
            }
        }
    }

    private func load() async {
        guard let api = state.api else { return }
        loading = true
        defer { loading = false }
        do {
            runs = try await api.runs(repo.fullName)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct RunRow: View {
    let run: WorkflowRun
    var body: some View {
        HStack(spacing: 12) {
            StatusIcon(status: run.status, conclusion: run.conclusion)
            VStack(alignment: .leading, spacing: 3) {
                Text(run.title).lineLimit(2)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }
    private var subtitle: String {
        var parts = ["\(run.name ?? "Workflow") #\(run.runNumber)"]
        if let b = run.headBranch { parts.append(b) }
        if let t = timeAgo(run.createdAt) { parts.append(t) }
        return parts.joined(separator: " · ")
    }
}

// MARK: Run detail

struct RunView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.openURL) private var openURL
    let repo: Repo
    @State var run: WorkflowRun
    @State private var jobs: [WorkflowJob] = []
    @State private var artifacts: [Artifact] = []
    @State private var error: String?
    @State private var notice: String?
    @State private var busy = false

    init(repo: Repo, run: WorkflowRun) {
        self.repo = repo
        _run = State(initialValue: run)
    }

    var body: some View {
        List {
            Section { header }
            Section("Jobs") {
                if jobs.isEmpty { Text("Loading…").foregroundStyle(.secondary) }
                ForEach(jobs) { job in
                    NavigationLink {
                        JobLogView(repo: repo, job: job)
                    } label: {
                        JobRow(job: job)
                    }
                }
            }
            artifactSection
            Section { controls }
            if let notice { Section { Text(notice).foregroundStyle(.green) } }
            if let error { Section { Text(error).foregroundStyle(.red) } }
        }
        .themedBackground()
        .navigationTitle("Run #\(run.runNumber)")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task {
            await load()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                if Task.isCancelled { break }
                if !run.isFinished || jobs.contains(where: { $0.status != "completed" }) { await load() }
            }
        }
    }

    @ViewBuilder private var artifactSection: some View {
        Section {
            if artifacts.isEmpty {
                Text(run.isFinished ? "This run made no artifacts." : "Artifacts appear when the run finishes.")
                    .foregroundStyle(.secondary)
            }
            ForEach(artifacts) { a in
                ArtifactRow(repo: repo, artifact: a, runNumber: run.runNumber, onDeleted: {
                    artifacts.removeAll { $0.id == a.id }
                })
            }
        } header: {
            Text("Artifacts")
        } footer: {
            if !artifacts.isEmpty { Text("Tap to download. Long-press or swipe to publish to a release.") }
        }
    }

    private var header: some View {
        let look = runStatusLook(run.status, run.conclusion)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                StatusIcon(status: run.status, conclusion: run.conclusion, size: 26)
                Text(look.label).font(.headline).foregroundStyle(look.color)
                Spacer()
                if let d = durationString(from: run.runStartedAt, to: run.isFinished ? run.updatedAt : isoFormatter.string(from: Date())) {
                    Text(d).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            Text(run.title).font(.body.weight(.semibold))
            Text(detailLine).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }

    private var detailLine: String {
        var parts = [run.name ?? "Workflow"]
        if let b = run.headBranch { parts.append(b) }
        parts.append(String(run.headSha.prefix(7)))
        if let e = run.event { parts.append(e) }
        if let a = run.runAttempt, a > 1 { parts.append("attempt \(a)") }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private var controls: some View {
        Button { openURL(run.htmlURL) } label: {
            IconLabel("Open on GitHub", systemImage: "safari.fill", color: .gray)
        }
        if run.isFinished {
            Button { act("Re-run started") { try await $0.rerun(repo.fullName, runID: run.id, failedOnly: false) } } label: {
                IconLabel("Re-run all jobs", systemImage: "arrow.clockwise", color: .blue)
            }
            .disabled(busy)
            if run.conclusion == "failure" || run.conclusion == "timed_out" || run.conclusion == "cancelled" {
                Button { act("Re-running failed jobs") { try await $0.rerun(repo.fullName, runID: run.id, failedOnly: true) } } label: {
                    IconLabel("Re-run failed jobs", systemImage: "arrow.uturn.forward", color: .orange)
                }
                .disabled(busy)
            }
        } else {
            Button(role: .destructive) { act("Cancelling…") { try await $0.cancelRun(repo.fullName, runID: run.id) } } label: {
                IconLabel("Cancel run", systemImage: "stop.circle.fill", color: .red)
            }
            .disabled(busy)
        }
    }

    private func act(_ done: String, _ op: @escaping @MainActor (GitHubAPI) async throws -> Void) {
        guard let api = state.api else { return }
        busy = true
        error = nil
        notice = nil
        Task {
            do {
                try await op(api)
                notice = done
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                await load()
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }

    private func load() async {
        guard let api = state.api else { return }
        do {
            async let r = api.run(repo.fullName, id: run.id)
            async let j = api.jobs(repo.fullName, runID: run.id)
            async let a = api.artifacts(repo.fullName, runID: run.id)
            run = try await r
            jobs = try await j
            artifacts = (try? await a) ?? artifacts
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct JobRow: View {
    let job: WorkflowJob
    var body: some View {
        HStack(spacing: 12) {
            StatusIcon(status: job.status, conclusion: job.conclusion)
            VStack(alignment: .leading, spacing: 3) {
                Text(job.name).lineLimit(2)
                if let step = currentStep {
                    Text(step).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            if let d = durationString(from: job.startedAt, to: job.completedAt) {
                Text(d).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
    }
    private var currentStep: String? {
        let steps = job.steps ?? []
        if let failed = steps.first(where: { $0.conclusion == "failure" }) { return "Failed at: \(failed.name)" }
        if let running = steps.first(where: { $0.status == "in_progress" }) { return running.name }
        return nil
    }
}

// MARK: Job log

struct JobLogView: View {
    @EnvironmentObject var state: AppState
    let repo: Repo
    let job: WorkflowJob
    @State private var text = ""
    @State private var loading = true
    @State private var error: String?
    @State private var share: SharedFile?
    @State private var onlyErrors = false

    var body: some View {
        VStack(spacing: 0) {
            if let error {
                Text(error).foregroundStyle(.red).padding()
                Spacer()
            } else if loading {
                ProgressView("Loading log…").frame(maxHeight: .infinity)
            } else {
                CodeTextView(text: .constant(shown), editable: false)
            }
        }
        .navigationTitle(job.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { onlyErrors.toggle() } label: {
                    Image(systemName: onlyErrors ? "exclamationmark.triangle.fill" : "exclamationmark.triangle")
                }
                .disabled(text.isEmpty)
                Button { shareLog() } label: { Image(systemName: "square.and.arrow.up") }
                    .disabled(text.isEmpty)
            }
        }
        .sheet(item: $share) { ShareSheet(url: $0.url) }
        .task { await load() }
    }

    /// With the filter on, only lines that look like errors or warnings, with a line of context.
    private var shown: String {
        guard onlyErrors else { return text }
        let lines = text.components(separatedBy: "\n")
        var keep = IndexSet()
        for (i, line) in lines.enumerated() {
            let l = line.lowercased()
            if l.contains("error") || l.contains("warning:") || l.contains("failed") || l.contains("fatal") {
                keep.insert(integersIn: max(0, i - 1)...min(lines.count - 1, i + 1))
            }
        }
        if keep.isEmpty { return "No errors or warnings found in this log." }
        return keep.map { lines[$0] }.joined(separator: "\n")
    }

    private func shareLog() {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(job.name.replacingOccurrences(of: "/", with: "-")).log")
        try? text.write(to: url, atomically: true, encoding: .utf8)
        share = SharedFile(url: url)
    }

    private func load() async {
        guard let api = state.api else { return }
        loading = true
        defer { loading = false }
        do {
            text = try await api.jobLog(repo.fullName, jobID: job.id)
            if text.isEmpty { text = "(empty log)" }
        } catch let e as GitHubError where e.status == 404 {
            error = job.status == "completed" ? "This log has expired or was deleted." : "The log is available once the job finishes."
        } catch {
            self.error = error.localizedDescription
        }
    }
}

// MARK: Artifacts

private struct ArtifactsList: View {
    @EnvironmentObject var state: AppState
    let repo: Repo
    @State private var artifacts: [Artifact] = []
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red) }
            if !loading && artifacts.isEmpty && error == nil {
                Text("No build artifacts. Workflows that use actions/upload-artifact show their files here.")
                    .foregroundStyle(.secondary)
            }
            ForEach(artifacts) { a in
                ArtifactRow(repo: repo, artifact: a, runNumber: nil, onDeleted: {
                    artifacts.removeAll { $0.id == a.id }
                })
            }
        }
        .themedBackground()
        .overlay { if loading && artifacts.isEmpty { ProgressView() } }
        .refreshable { await load() }
        .task { await load() }
    }

    private func load() async {
        guard let api = state.api else { return }
        loading = true
        defer { loading = false }
        do {
            artifacts = try await api.artifacts(repo.fullName)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct ArtifactRow: View {
    @EnvironmentObject var state: AppState
    let repo: Repo
    let artifact: Artifact
    let runNumber: Int?
    var onDeleted: () -> Void = {}
    @State private var busy = false
    @State private var share: SharedFile?
    @State private var publish: PublishRequest?
    @State private var error: String?
    @State private var confirmDelete = false

    var body: some View {
        Button { download() } label: { label }
            .disabled(busy || artifact.expired)
            .swipeActions(edge: .trailing) {
                Button { publishFiles() } label: { Label("Release", systemImage: "shippingbox") }.tint(.orange)
                Button { confirmDelete = true } label: { Label("Delete", systemImage: "trash") }.tint(.red)
            }
            .contextMenu {
                Button { publishFiles() } label: { Label("Publish to a release", systemImage: "shippingbox.fill") }
                Button { downloadZip() } label: { Label("Download as .zip", systemImage: "doc.zipper") }
                Button(role: .destructive) { confirmDelete = true } label: { Label("Delete artifact", systemImage: "trash") }
            }
            .sheet(item: $share) { ShareSheet(url: $0.url) }
            .sheet(item: $publish) { req in
                NewReleaseView(repo: repo, request: req).environmentObject(state)
            }
            .confirmationDialog("Delete \(artifact.name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { delete() }
            }
    }

    private var label: some View {
        HStack {
            IconBadge(systemImage: "archivebox.fill", color: artifact.expired ? .gray : Theme.indigo, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(artifact.name).foregroundStyle(.primary).lineLimit(1)
                Text(detail).font(.caption).foregroundStyle(error == nil ? Color.secondary : Color.red).lineLimit(2)
            }
            Spacer()
            if busy {
                ProgressView()
            } else if !artifact.expired {
                Image(systemName: "arrow.down.circle.fill").font(.title3).foregroundStyle(Theme.gradient)
            }
        }
    }

    private var detail: String {
        if let error { return error }
        if artifact.expired { return "Expired" }
        var parts = [sizeString(artifact.sizeInBytes)]
        if let b = artifact.workflowRun?.headBranch { parts.append(b) }
        if let t = timeAgo(artifact.createdAt) { parts.append(t) }
        return parts.joined(separator: " · ")
    }

    private func run(_ op: @escaping @MainActor (GitHubAPI) async throws -> Void) {
        guard let api = state.api else { return }
        busy = true
        error = nil
        Task {
            do { try await op(api) } catch { self.error = error.localizedDescription }
            busy = false
        }
    }

    /// One file inside (usually the .ipa) is shared directly, so it can go straight to LiveContainer.
    private func download() {
        run { api in
            let dir = try await api.downloadArtifact(artifact)
            let files = releaseFiles(in: dir)
            if files.count == 1 {
                share = SharedFile(url: files[0].url)
            } else {
                share = SharedFile(url: try await api.downloadArtifactZip(artifact))
            }
        }
    }

    private func downloadZip() {
        run { api in share = SharedFile(url: try await api.downloadArtifactZip(artifact)) }
    }

    private func publishFiles() {
        run { api in
            let dir = try await api.downloadArtifact(artifact)
            let files = releaseFiles(in: dir)
            guard !files.isEmpty else { throw GitHubError(status: 0, message: "The artifact is empty.") }
            let stamp = Date().formatted(.iso8601.year().month().day()).replacingOccurrences(of: "-", with: "")
            let tag = runNumber.map { "build-\($0)" } ?? "\(artifact.name)-\(stamp)-\(artifact.id % 10000)"
            let sha = artifact.workflowRun?.headSha ?? ""
            publish = PublishRequest(files: files, tag: tag, name: runNumber.map { "\(repo.name) build \($0)" } ?? artifact.name,
                                     target: sha, notes: sha.isEmpty ? "" : "Built from \(sha).")
        }
    }

    private func delete() {
        run { api in
            try await api.deleteArtifact(repo.fullName, id: artifact.id)
            onDeleted()
        }
    }
}

// MARK: Workflows

private struct WorkflowsList: View {
    @EnvironmentObject var state: AppState
    let repo: Repo
    let branch: String
    @State private var workflows: [Workflow] = []
    @State private var loading = false
    @State private var error: String?
    @State private var notice: String?
    @State private var confirm: Workflow?

    var body: some View {
        List {
            if let notice { Text(notice).foregroundStyle(.green) }
            if let error { Text(error).foregroundStyle(.red) }
            if !loading && workflows.isEmpty && error == nil {
                Text("No workflows. Add a file under .github/workflows to get started.").foregroundStyle(.secondary)
            }
            Section {
                ForEach(workflows) { wf in
                    Button { confirm = wf } label: {
                        HStack {
                            IconBadge(systemImage: "gearshape.2.fill", color: wf.state == "active" ? .blue : .gray, size: 30)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(wf.name).foregroundStyle(.primary)
                                Text(wf.path).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "play.circle.fill").font(.title3).foregroundStyle(Theme.gradient)
                        }
                    }
                }
            } footer: {
                if !workflows.isEmpty {
                    Text("Tap a workflow to run it on \(branch). It needs a workflow_dispatch trigger.")
                }
            }
        }
        .themedBackground()
        .overlay { if loading && workflows.isEmpty { ProgressView() } }
        .refreshable { await load() }
        .task { await load() }
        .confirmationDialog(confirm.map { "Run \($0.name) on \(branch)?" } ?? "",
                            isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }),
                            titleVisibility: .visible) {
            Button("Run workflow") { if let wf = confirm { start(wf) } }
        }
    }

    private func start(_ wf: Workflow) {
        guard let api = state.api else { return }
        error = nil
        notice = nil
        Task {
            do {
                try await api.dispatch(repo.fullName, workflowID: wf.id, ref: branch)
                notice = "Started \(wf.name). It shows under Runs in a few seconds."
            } catch let e as GitHubError where e.status == 422 {
                error = "\(wf.name) can't be started from here: it has no workflow_dispatch trigger."
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func load() async {
        guard let api = state.api else { return }
        loading = true
        defer { loading = false }
        do {
            workflows = try await api.workflows(repo.fullName)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}
