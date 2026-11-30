import AppKit
import ShelfCore
import SwiftUI

public struct ShelfPanelView: View {
    @ObservedObject var store: ShelfStore
    var onOpenSettings: () -> Void
    var onHide: () -> Void
    var onDragStart: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showingBrowser = false
    @State private var trashTargeted = false

    init(store: ShelfStore, onOpenSettings: @escaping () -> Void, onHide: @escaping () -> Void, onDragStart: @escaping () -> Void) {
        self.store = store
        self.onOpenSettings = onOpenSettings
        self.onHide = onHide
        self.onDragStart = onDragStart
    }

    private var theme: ShelfTheme { store.theme }
    private var foreground: Color { .primary }
    private var secondary: Color { .secondary }
    private var border: Color { theme.divider }

    public var body: some View {
        ZStack {
            theme.canvas
                .allowsHitTesting(false)
            VStack(spacing: 0) {
                header
                Rectangle().fill(border).frame(height: 1)
                    .padding(.horizontal, 14)
                if store.entries.isEmpty {
                    emptyState
                } else {
                    filledState
                }
            }
            .padding(.horizontal, 1)
            .overlay(alignment: .bottom) {
                if store.entries.isEmpty, store.isUndoAvailable {
                    undoToast.padding([.horizontal, .bottom], 12)
                }
            }
            .overlay(alignment: .top) {
                if let message = store.statusMessage {
                    Text(message).font(.system(size: 10)).foregroundStyle(secondary)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(theme.surface, in: Capsule()).padding(.top, 58)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
        }
        .frame(width: 261, height: 326)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            ShelfDropBorder(border: border, isTargeted: store.isDropTargeted, acceptedDropID: store.dropFeedbackID)
        }
        .sheet(isPresented: $showingBrowser) {
            ShelfBrowserView(store: store)
                .frame(width: 340, height: min(520, CGFloat(max(1, store.entries.count)) * 56 + 84))
                .environment(\.colorScheme, theme.colorScheme)
        }
        .environment(\.colorScheme, theme.colorScheme)
        .onChange(of: store.entries.isEmpty) { _, _ in hideIfEmpty() }
        .onChange(of: store.isUndoAvailable) { _, _ in hideIfEmpty() }
        .onChange(of: store.isDropTargeted) { _, _ in hideIfEmpty() }
        .onChange(of: showingBrowser) { _, _ in hideIfEmpty() }
        .onChange(of: store.hideWhenEmpty) { _, _ in hideIfEmpty() }
    }

    private func hideIfEmpty() {
        guard store.autoHidePending, store.entries.isEmpty, store.hideWhenEmpty,
              !store.isUndoAvailable, !store.isDropTargeted, !showingBrowser else { return }
        onHide()
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 5) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Shelf").font(.system(size: 13, weight: .semibold)).foregroundStyle(foreground)
                Text(countLabel).font(.system(size: 10)).foregroundStyle(secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .overlay { PanelMoveSurface(onDragStart: onDragStart).accessibilityHidden(true) }
            Button { showingBrowser = true } label: {
                headerIcon("square.stack.3d.up")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Browse Shelf")
            .help("Browse Shelf")

            Button {
                if let entry = store.frontEntry { store.remove(entry.id) }
            } label: {
                headerIcon(trashTargeted ? "trash.fill" : "trash")
                    .opacity(store.frontEntry == nil ? 0.45 : 1)
                    .background(trashTargeted ? Color.accentColor.opacity(0.23) : .clear, in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .disabled(store.frontEntry == nil)
            .accessibilityLabel("Remove front item from Shelf")
            .help("Remove the front item, or drop Shelf cards here")
            .overlay { ShelfTrashTarget(store: store, isTargeted: $trashTargeted).accessibilityHidden(true) }

            Button(action: onOpenSettings) {
                headerIcon("gearshape")
            }
            .buttonStyle(.plain)
            .keyboardShortcut(",")
            .accessibilityLabel("Settings")
            .help("Open Settings")

            Button(action: onHide) {
                headerIcon("xmark")
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.escape, modifiers: [])
            .accessibilityLabel("Hide Shelf")
            .help("Hide Shelf")
        }
        .padding(.horizontal, 14)
        .frame(height: 54)
    }

    private func headerIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(secondary)
            .frame(width: 25, height: 27)
            .contentShape(Rectangle())
    }

    private var countLabel: String {
        guard !store.entries.isEmpty else { return "Ready when you are" }
        let bytes = store.entries.compactMap(\.byteCount).reduce(Int64(0)) { total, size in
            let (sum, overflow) = total.addingReportingOverflow(max(0, size))
            return overflow ? Int64.max : sum
        }
        let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        return "\(store.entries.count) file\(store.entries.count == 1 ? "" : "s") · \(size)"
    }

    private var emptyHint: String {
        if store.shakeMonitoring { return "Shake while dragging from Finder" }
        return store.canHideMenuBar ? "Press \(store.shortcut.displayName) to open Shelf" : "Open Shelf from the menu bar"
    }

    private var emptyState: some View {
        VStack(spacing: 0) {
            ZStack {
                RoundedRectangle(cornerRadius: 9)
                    .fill(theme.inset)
                    .overlay {
                        let target = RoundedRectangle(cornerRadius: 9)
                        target.strokeBorder(border)
                        target.fill(Color.accentColor.opacity(0.10))
                            .overlay { target.strokeBorder(Color.accentColor.opacity(0.85)) }
                            .opacity(store.isDropTargeted ? 1 : 0)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: store.isDropTargeted)
                    }
                VStack(spacing: 11) {
                    Image(systemName: store.isDropTargeted ? "tray.and.arrow.down.fill" : "tray")
                        .font(.system(size: 31, weight: .regular))
                        .foregroundStyle(store.isDropTargeted ? Color.accentColor : secondary)
                        .frame(height: 40)
                    Text(store.isDropTargeted ? "Release to add files" : "Drop files here")
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(store.isDropTargeted ? Color.accentColor : foreground)
                    Text(store.isDropTargeted ? "Add them to your shelf" : emptyHint)
                        .font(.system(size: 10)).foregroundStyle(secondary)
                }
                .multilineTextAlignment(.center)
                .padding(.horizontal, 10)
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
            .frame(height: 252)
            Spacer(minLength: 0)
        }
    }

    private var filledState: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                deckDragArea
                if store.isUndoAvailable {
                    undoToast.padding(.horizontal, 14)
                } else {
                    Label(store.entries.count == 1 ? "Drag to move file" : "Drag to move all \(store.entries.count) files", systemImage: "arrow.up.right")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(secondary)
                        .frame(height: 32)
                        .accessibilityHidden(true)
                }
            }
            .frame(height: 215)
            Rectangle().fill(border).frame(height: 1).padding(.horizontal, 14)
            HStack {
                Button {
                    store.clearAll()
                    onHide()
                } label: {
                    Text("Clear All")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(secondary)
                        .padding(.horizontal, 6).frame(height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Remove every reference and close Shelf")
                Spacer()
                if let front = store.frontEntry {
                    Label("Move One", systemImage: "arrow.up.right.square")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(foreground)
                        .padding(.horizontal, 10).frame(height: 30)
                        .background(theme.surface, in: RoundedRectangle(cornerRadius: 7))
                        .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(border).allowsHitTesting(false) }
                        .overlay { OutboundDragSurface(selection: .front, store: store, onClick: openBrowser) }
                        .accessibilityLabel("Move One: \(front.displayName)")
                        .accessibilityHint("Drag to move this file. Activate to choose a different file.")
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { openBrowser() }
                        .help("Drag to move \(front.displayName). Click to choose a file.")
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 52)
        }
    }

    private var deckDragArea: some View {
        ZStack {
            if store.entries.count > 2 {
                backCard(angle: -12, x: -24, y: -3)
            }
            if store.entries.count > 1 {
                backCard(angle: 11, x: store.entries.count > 2 ? 24 : 17, y: -4)
            }
            if let front = store.frontEntry {
                FileCardView(entry: front, image: store.thumbnails[front.id], theme: theme)
                    .offset(y: 3)
            }
        }
        .accessibilityHidden(true)
        .frame(width: 196, height: 177)
        .overlay {
            OutboundDragSurface(selection: .all, store: store, onClick: openBrowser)
                .accessibilityElement()
                .accessibilityLabel("Move all \(store.entries.count) staged items")
                .accessibilityHint("Drag the deck to move all items. Activate to browse them.")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { openBrowser() }
        }
    }

    private func backCard(angle: Double, x: CGFloat, y: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 10)
            .fill(theme.inset)
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(border) }
            .frame(width: 116, height: 162)
            .rotationEffect(.degrees(angle))
            .offset(x: x, y: y)
    }

    private func openBrowser() { showingBrowser = true }

    @ViewBuilder
    private var undoToast: some View {
        if let message = store.undoMessage {
            HStack(spacing: 10) {
                Text(message).font(.system(size: 10)).lineLimit(1)
                Spacer(minLength: 2)
                Button("Undo", action: store.undo).font(.system(size: 11, weight: .bold)).buttonStyle(.borderless)
            }
            .padding(.horizontal, 10).frame(height: 36)
            .background(theme.surface, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(border, lineWidth: 0.5))
            .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
        }
    }
}

private struct ShelfDropBorder: View {
    let border: Color
    let isTargeted: Bool
    let acceptedDropID: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let edge = RoundedRectangle(cornerRadius: 14, style: .continuous)
        ZStack {
            edge.strokeBorder(border, lineWidth: 1)
            edge.strokeBorder(Color.accentColor, lineWidth: 1.5)
                .opacity(isTargeted ? 0.7 : 0)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isTargeted)
            if !reduceMotion {
                pulse
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var pulse: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(Color.accentColor, lineWidth: 2)
            .keyframeAnimator(initialValue: 0.0, trigger: acceptedDropID) { edge, strength in
                edge.opacity(strength)
            } keyframes: { _ in
                KeyframeTrack(\.self) {
                    LinearKeyframe(0.80, duration: 0.07)
                    LinearKeyframe(0.0, duration: 0.23)
                }
            }
    }
}

private struct FileCardView: View {
    let entry: ShelfEntry
    let image: NSImage?
    let theme: ShelfTheme

    private var kind: String {
        if entry.isDirectory { return "FOLDER" }
        let ext = entry.url.pathExtension.uppercased()
        return ext.isEmpty ? "FILE" : String(ext.prefix(5))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(kind).font(.system(size: 8, weight: .bold))
                .foregroundStyle(Color.accentColor)
            ZStack {
                RoundedRectangle(cornerRadius: 7).fill(theme.inset)
                if let image {
                    Image(nsImage: image).resizable().scaledToFit().padding(2)
                } else {
                    Image(nsImage: entry.fileTypeIcon)
                        .resizable().scaledToFit().padding(20)
                }
            }
            .frame(width: 96, height: 86)
            .clipShape(RoundedRectangle(cornerRadius: 7))
            Text(entry.displayName).font(.system(size: 11, weight: .semibold)).foregroundStyle(.primary)
                .lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
            Text(entry.byteCount.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? (entry.isDirectory ? "Folder" : "File"))
                .font(.system(size: 9)).foregroundStyle(.secondary)
        }
        .padding(10)
        .frame(width: 116, height: 162)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(theme.divider) }
        .shadow(color: .black.opacity(0.18), radius: 6, y: 4)
    }
}

private struct ShelfBrowserView: View {
    @ObservedObject var store: ShelfStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Shelf Items").font(.system(size: 16, weight: .semibold))
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }.padding(16)
            if store.entries.isEmpty {
                ContentUnavailableView("Shelf is empty", systemImage: "tray", description: Text("Drop files onto Shelf to stage them."))
            } else {
                List {
                    ForEach(store.entries) { entry in
                        HStack(spacing: 10) {
                            Button {
                                store.select(entry.id)
                                dismiss()
                            } label: {
                                HStack(spacing: 10) {
                                    Image(nsImage: entry.fileTypeIcon).resizable().frame(width: 30, height: 30)
                                        .accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(entry.displayName).lineLimit(1)
                                        Text(entry.url.path).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint("Bring this file to the front")
                            Menu {
                                Button("Bring to front") { store.select(entry.id); dismiss() }
                                Button("Reveal in Finder") { store.revealInFinder(entry) }
                                Divider()
                                Button("Remove from Shelf", role: .destructive) { store.remove(entry.id) }
                            } label: { Image(systemName: "ellipsis") }
                            .menuStyle(.borderlessButton)
                        }
                        .contentShape(Rectangle())
                        .contextMenu {
                            Button("Bring to front") { store.select(entry.id); dismiss() }
                            Button("Reveal in Finder") { store.revealInFinder(entry) }
                            Button("Remove from Shelf", role: .destructive) { store.remove(entry.id) }
                        }
                    }
                }.listStyle(.plain).scrollContentBackground(.hidden)
            }
        }
        .background(store.theme.canvas)
    }
}
