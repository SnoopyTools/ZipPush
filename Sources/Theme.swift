import SwiftUI

enum Theme {
    static let cyan = Color(red: 0.024, green: 0.714, blue: 0.831)
    static let indigo = Color(red: 0.388, green: 0.400, blue: 0.945)
    static let purple = Color(red: 0.659, green: 0.333, blue: 0.969)
    static let gradient = LinearGradient(colors: [cyan, indigo, purple],
                                         startPoint: .topLeading, endPoint: .bottomTrailing)

    static let repoURL = URL(string: "https://github.com/SnoopyTools/ZipPush")!

    static var versionNumber: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    }
    static var buildNumber: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
    }
    static var version: String { "Version \(versionNumber) (build \(buildNumber))" }
}

/// Soft tinted gradient behind lists and forms.
struct ThemedBackground: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .background {
                ZStack {
                    Color(.systemGroupedBackground)
                    LinearGradient(colors: [Theme.indigo.opacity(scheme == .dark ? 0.28 : 0.13),
                                            .clear,
                                            Theme.purple.opacity(scheme == .dark ? 0.18 : 0.08)],
                                   startPoint: .top, endPoint: .bottom)
                }
                .ignoresSafeArea()
            }
    }
}

extension View {
    func themedBackground() -> some View { modifier(ThemedBackground()) }
}

/// Settings-style row label with a coloured rounded-square icon.
struct IconLabel: View {
    let title: String
    let systemImage: String
    let color: Color

    init(_ title: String, systemImage: String, color: Color) {
        self.title = title
        self.systemImage = systemImage
        self.color = color
    }

    var body: some View {
        Label {
            Text(title).foregroundStyle(.primary)
        } icon: {
            IconBadge(systemImage: systemImage, color: color)
        }
    }
}

struct IconBadge: View {
    let systemImage: String
    let color: Color
    var size: CGFloat = 28

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: size * 0.26, style: .continuous))
    }
}

struct GradientButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(Theme.gradient, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .opacity(isEnabled ? 1 : 0.45)
            .shadow(color: Theme.indigo.opacity(isEnabled ? 0.35 : 0), radius: 10, y: 5)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.spring(response: 0.25), value: configuration.isPressed)
    }
}

/// A full-width gradient button that sits on its own in a List/Form row.
struct GradientRowButton: View {
    let title: String
    let systemImage: String
    let action: () -> Void

    init(_ title: String, systemImage: String, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.action = action
    }

    var body: some View {
        Button(action: action) { Label(title, systemImage: systemImage) }
            .buttonStyle(GradientButtonStyle())
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
    }
}

struct AppLogo: View {
    var size: CGFloat = 96
    var body: some View {
        Image("Logo")
            .resizable()
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.225, style: .continuous))
            .shadow(color: .black.opacity(0.35), radius: size * 0.12, y: size * 0.06)
    }
}

struct VersionFooter: View {
    var body: some View {
        Text("GitXplore · \(Theme.version)")
            .font(.caption2)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .listRowBackground(Color.clear)
    }
}

// MARK: - About

struct AboutView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(spacing: 10) {
                        AppLogo(size: 100)
                        Text("GitXplore").font(.title.bold())
                        Text(Theme.version)
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text("Browse, edit and push to your GitHub repos, right from your iPhone.")
                            .font(.footnote)
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .listRowBackground(Color.clear)
                }

                Section("Features") {
                    IconLabel("Browse and edit code", systemImage: "chevron.left.forwardslash.chevron.right", color: .blue)
                    IconLabel("Commit changes and new files", systemImage: "checkmark.seal.fill", color: .green)
                    IconLabel("Releases and downloads", systemImage: "shippingbox.fill", color: .orange)
                    IconLabel("Actions runs, logs and artifacts", systemImage: "play.rectangle.on.rectangle.fill", color: .indigo)
                    IconLabel("Publish builds to releases", systemImage: "paperplane.fill", color: .teal)
                    IconLabel("One-tap build workflow and permissions", systemImage: "gearshape.2.fill", color: .mint)
                    IconLabel("New folders, swipe to delete", systemImage: "folder.badge.plus", color: .yellow)
                    IconLabel("Push a zip as one commit", systemImage: "arrow.up.doc.fill", color: Theme.purple)
                    IconLabel("Create new repos", systemImage: "plus.rectangle.on.folder.fill", color: .pink)
                }

                Section {
                    Button { openURL(Theme.repoURL) } label: {
                        IconLabel("Source code on GitHub", systemImage: "curlybraces", color: .gray)
                    }
                    Button { openURL(Theme.repoURL.appendingPathComponent("releases")) } label: {
                        IconLabel("Check for updates", systemImage: "arrow.down.circle.fill", color: Theme.indigo)
                    }
                } footer: {
                    Text("Made by SnoopyTools")
                        .frame(maxWidth: .infinity)
                        .padding(.top, 8)
                }
            }
            .themedBackground()
            .navigationTitle("About")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}
