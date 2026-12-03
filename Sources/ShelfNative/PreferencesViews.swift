import AppKit
import ShelfCore
import SwiftUI

struct OnboardingView: View {
    @ObservedObject var store: ShelfStore
    let launchAtLogin: LaunchAtLoginSettings
    let contentSize: CGSize
    var onTitleChange: (String) -> Void
    var onFinish: () -> Void
    @State private var step = 0

    var body: some View {
        VStack(spacing: 0) {
            if step == 0 { welcomeContent } else { setupContent }

            Divider()
            ZStack {
                Text("\(step + 1) of 2").font(.system(size: 11)).foregroundStyle(.secondary)
                HStack {
                    if step == 0 {
                        Button("Not now", action: onFinish).buttonStyle(.link)
                    } else {
                        Button { step = 0 } label: {
                            Text("Back").frame(width: 66, height: 20)
                        }
                        .buttonStyle(.bordered)
                    }
                    Spacer()
                    Button {
                        if step == 0 { step = 1 } else { onFinish() }
                    } label: {
                        Text(step == 0 ? "Continue" : "Start Shelf").frame(width: 78, height: 20)
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(.horizontal, 18).frame(height: 62)
        }
        .frame(width: contentSize.width, height: contentSize.height)
        .background(store.theme.canvas)
        .environment(\.colorScheme, store.theme.colorScheme)
        .onChange(of: step) { _, value in onTitleChange(value == 0 ? "Welcome to Shelf" : "Set up Shelf") }
    }

    private var welcomeContent: some View {
        VStack(spacing: 0) {
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor))
                    .shadow(color: .black.opacity(0.16), radius: 5, y: 3)
                    .frame(width: 82, height: 108).rotationEffect(.degrees(-8)).offset(x: -17, y: 2)
                RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor))
                    .shadow(color: .black.opacity(0.16), radius: 5, y: 3)
                    .frame(width: 82, height: 108).rotationEffect(.degrees(8)).offset(x: 17, y: -1)
                RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor))
                    .overlay(Image(systemName: "photo").font(.system(size: 28)).foregroundStyle(Color.accentColor))
                    .shadow(color: .black.opacity(0.18), radius: 6, y: 3)
                    .frame(width: 82, height: 108)
            }
            .frame(height: 130).padding(.top, 72)
            Text("Meet your new Shelf.").font(.system(size: 26, weight: .bold)).padding(.top, 13)
            Text("A temporary place for files while you move\nbetween apps, windows, and folders.")
                .font(.system(size: 13)).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.top, 7)
            Text("Your files stay on your Mac.").font(.system(size: 10)).foregroundStyle(.secondary).padding(.top, 11)
            Spacer(minLength: 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topLeading) {
            ShelfBrandMark().frame(width: 64, height: 64)
                .padding(.leading, 18).padding(.top, 23)
                .accessibilityHidden(true)
        }
    }

    private var setupContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Make yourself at home.").font(.system(size: 24, weight: .bold))
                Text("A few preferences, then you’re ready.").font(.system(size: 13)).foregroundStyle(.secondary).padding(.top, 7)
                VStack(spacing: 0) {
                    LaunchAtLoginRow(setting: launchAtLogin)
                        .padding(.vertical, 9)
                        .frame(minHeight: 50)
                    Divider()
                    Toggle(isOn: $store.shakeEnabled) {
                        preferenceLabel("Shake to open", detail: store.shakeEnabled && !store.shakeMonitoring
                            ? "Mouse monitoring is unavailable."
                            : "Finder files and supported browser links or photos.")
                    }
                    .frame(minHeight: 50)
                    Divider()
                    Toggle(isOn: $store.menuBarVisible) {
                        preferenceLabel("Keep in menu bar", detail: "Open your shelf at any time.")
                    }
                    .disabled(!store.canHideMenuBar)
                    .frame(minHeight: 50)
                    Divider()
                    HStack {
                        preferenceLabel("Keyboard shortcut", detail: "Open Shelf without dragging a file.")
                        Spacer()
                        Text(store.canHideMenuBar ? store.shortcut.displayName : "Unavailable")
                            .font(.system(size: 11, design: .monospaced))
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 5))
                    }
                    .frame(minHeight: 50)
                }
                .padding(.horizontal, 14)
                .background(Color(nsColor: .controlBackgroundColor).opacity(0.72), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.black.opacity(0.08), lineWidth: 0.5))
                .toggleStyle(.switch)
                .padding(.top, 16)
                Text("You can change these later in Settings.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).padding(.top, 12)
            }
            .padding(.horizontal, 36)
            .padding(.top, 20)
            .padding(.bottom, 16)
        }
        .frame(maxHeight: .infinity)
    }

    private func preferenceLabel(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 13, weight: .medium))
            Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
