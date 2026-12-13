import AppKit
import ShelfCore
import SwiftUI
import UniformTypeIdentifiers

public struct ShelfPanelView: View {
    @ObservedObject var store: ShelfStore
    var onOpenSettings: () -> Void
    var onHide: () -> Void
    var onDragStart: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showingBrowser = false
    @State private var trashTargeted = false
    @State private var deckHovered = false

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
        }
        .frame(width: 261, height: 326)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            ShelfDropBorder(border: border, isTargeted: store.isDropTargeted, acceptedDropID: store.dropFeedbackID)
        }
        .sheet(isPresented: $showingBrowser, onDismiss: { store.setVisibleImageRows([]) }) {
            ShelfBrowserView(store: store)
                .frame(width: 300, height: store.entries.isEmpty ? 140 : min(190, 45 + CGFloat(store.entries.count) * 42))
                .environment(\.colorScheme, theme.colorScheme)
        }
        .environment(\.colorScheme, theme.colorScheme)
        .onChange(of: store.entries.isEmpty) { _, _ in hideIfEmpty() }
        .onChange(of: store.isUndoAvailable) { _, _ in hideIfEmpty() }
        .onChange(of: store.isDropTargeted) { _, _ in hideIfEmpty() }
        .onChange(of: store.hasPendingImports) { _, _ in hideIfEmpty() }
        .onChange(of: showingBrowser) { _, _ in hideIfEmpty() }
        .onChange(of: store.hideWhenEmpty) { _, _ in hideIfEmpty() }
        .onChange(of: store.panelVisible) { _, isVisible in
            if !isVisible { showingBrowser = false }
        }
    }

    private func hideIfEmpty() {
        guard store.autoHidePending, store.entries.isEmpty, store.hideWhenEmpty,
              !store.isUndoAvailable, !store.isDropTargeted, !store.hasPendingImports, !showingBrowser else { return }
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
            .help("Drag this title to move Shelf")
            if !store.entries.isEmpty {
                Button { showingBrowser = true } label: {
                    headerIcon("list.bullet")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Browse Shelf")
                .help("Choose the front card")
            }

            if let front = store.frontEntry {
                Button { store.remove(front.id) } label: {
                    headerIcon(trashTargeted ? "trash.fill" : "trash")
                        .background(trashTargeted ? Color.accentColor.opacity(0.23) : .clear, in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove \(front.displayName) from Shelf")
                .help("Remove the front card from Shelf")
                .overlay { ShelfTrashTarget(store: store, isTargeted: $trashTargeted).accessibilityHidden(true) }
            }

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
        guard !store.entries.isEmpty else { return store.hasPendingImports ? "Import in progress" : "Empty shelf" }
        let count = store.entries.count
        let label = "\(count) \(count == 1 ? "item" : "items")"
        let sizes = store.entries.compactMap(\.byteCount)
        guard sizes.count == count, !store.entries.contains(where: \.isDirectory) else { return label }
        let bytes = sizes.reduce(Int64(0)) { total, size in
            let (sum, overflow) = total.addingReportingOverflow(max(0, size))
            return overflow ? Int64.max : sum
        }
        let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        return "\(label) · \(size)"
    }

    private var emptyHint: String {
        if store.shakeMonitoring { return "Shake while dragging to open Shelf" }
        return store.canHideMenuBar ? "Open Shelf with \(store.shortcut.displayName)" : "Open Shelf from the menu bar"
    }

    private var emptyPresentation: (symbol: String, title: String, detail: String) {
        if store.isDropTargeted { return ("tray.and.arrow.down.fill", "Release to add to Shelf", "Files, web links, and images") }
        if store.hasPendingImports { return ("hourglass", "Adding to Shelf…", store.browserImportActivity?.message ?? "Preparing your items") }
        if case let .failed(issue) = store.browserImportNotice { return ("exclamationmark.circle", "Image not added", issue.message) }
        if let message = store.statusMessage { return ("info.circle", "Shelf is empty", message) }
        return ("tray.and.arrow.down", "Drop items here", "Files, web links, and images")
    }

    private var emptyState: some View {
        let presentation = emptyPresentation
        return VStack(spacing: 10) {
            VStack(spacing: 7) {
                Image(systemName: presentation.symbol)
                    .font(.system(size: 33, weight: .regular))
                    .foregroundStyle(store.isDropTargeted ? Color.accentColor : secondary)
                    .frame(height: 45)
                    .padding(.bottom, 3)
                    .accessibilityHidden(true)
                Text(presentation.title)
                    .font(.system(size: 14, weight: .semibold))
                Text(presentation.detail)
                    .font(.system(size: 11))
                    .foregroundStyle(store.statusMessage == nil && store.browserImportNotice == nil ? secondary : foreground)
                    .frame(maxWidth: 193)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                let target = RoundedRectangle(cornerRadius: 10)
                target.fill(theme.inset)
                target.fill(Color.accentColor.opacity(store.isDropTargeted ? 0.08 : 0))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(store.isDropTargeted ? Color.accentColor : border,
                                  style: StrokeStyle(lineWidth: store.isDropTargeted ? 1.5 : 1, dash: store.isDropTargeted ? [] : [4, 3]))
                    .allowsHitTesting(false)
            }
            if store.hasPendingImports {
                Button("Cancel import") { store.clearAll() }
                    .controlSize(.small)
                    .help("Cancel pending imports and keep your originals.")
            } else if !store.isUndoAvailable {
                Text(emptyHint).font(.system(size: 10)).foregroundStyle(secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
        .padding(.bottom, store.isUndoAvailable ? 54 : 13)
    }

    private var deckCaption: (symbol: String, text: String) {
        if store.isDropTargeted { return ("tray.and.arrow.down.fill", "Release to add to Shelf") }
        if let activity = store.browserImportActivity { return ("hourglass", activity.message) }
        if let notice = store.browserImportNotice {
            if case .failed = notice { return ("exclamationmark.circle", notice.message) }
            return ("checkmark.circle", notice.message)
        }
        if let message = store.statusMessage { return ("info.circle", message) }
        if store.hasPendingImports { return ("hourglass", "Adding to Shelf…") }
        return ("hand.draw", store.copiesAll ? "Drag to Copy All" : "Drag Files Out")
    }

    private var filledState: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                deckDragArea
                if store.isUndoAvailable {
                    undoToast.padding(.horizontal, 14)
                } else {
                    let caption = deckCaption
                    Label(caption.text, systemImage: caption.symbol)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(store.isDropTargeted ? Color.accentColor : store.statusMessage != nil || store.browserImportNotice != nil ? foreground : secondary)
                        .lineLimit(3)
                        .padding(.horizontal, 14)
                        .frame(height: 38)
                        .help(caption.text)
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
                .accessibilityLabel("Remove all items from Shelf")
                .accessibilityHint("Clear Shelf and close the panel")
                .help("Empty Shelf and close it. Your files stay in Finder.")
                Spacer()
                if let front = store.frontEntry {
                    Label(front.requiresCopy ? "Copy One" : "Drag One Out", systemImage: "arrow.up.right.square")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(foreground)
                        .padding(.horizontal, 10).frame(height: 30)
                        .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 7))
                        .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(Color.accentColor.opacity(0.42)).allowsHitTesting(false) }
                        .overlay { OutboundDragSurface(selection: .front, store: store, onClick: openBrowser) }
                        .accessibilityLabel("\(front.requiresCopy ? "Copy One" : "Drag One Out"), \(front.displayName)")
                        .accessibilityHint("Drag this item out. Activate to choose a different item.")
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { openBrowser() }
                        .help("\(front.requiresCopy ? "Copy" : "Drag") \(front.displayName). Click to choose an item.")
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 52)
        }
    }

    private var deckDragArea: some View {
        let rearEntries = store.deckPreviewEntries
        return ZStack {
            if store.entries.count > 2 {
                backCard(entry: rearEntries.dropFirst().first, angle: -12, x: -24, y: -3)
            }
            if store.entries.count > 1 {
                backCard(entry: rearEntries.first, angle: 11, x: 24, y: -4)
            }
            if let front = store.frontEntry {
                FileCardView(entry: front, image: store.thumbnails[front.id], theme: theme)
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.accentColor, lineWidth: 1.5)
                            .opacity(deckHovered || store.isDropTargeted ? 1 : 0)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: deckHovered)
                    }
                    .overlay(alignment: .topTrailing) {
                        if front.isKept {
                            Image(systemName: "pin.fill").font(.system(size: 10, weight: .medium))
                                .frame(width: 20, height: 20).background(theme.surface, in: Circle())
                                .shadow(color: .black.opacity(0.15), radius: 1).padding(5)
                        }
                    }
                    .offset(y: 3)
            }
        }
        .accessibilityHidden(true)
        .frame(width: 196, height: 177)
        .overlay {
            OutboundDragSurface(selection: .all, store: store, onClick: openBrowser)
                .accessibilityElement()
                .accessibilityLabel("\(store.copiesAll ? "Copy All" : "Drag Files Out"), \(countLabel)")
                .accessibilityValue(store.frontEntry.map { "Front card, \($0.kind == .webLink ? $0.url.absoluteString : $0.displayName)" } ?? "")
                .accessibilityHint(store.copiesAll ? "Drag to copy all items. Activate to browse them." : "Drag all files to copy or move them. Activate to browse them.")
                .help(store.copiesAll ? "Copy all items. Kept cards stay on Shelf." : "Drag Files Out")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { openBrowser() }
        }
        .onHover { deckHovered = $0 }
    }

    private func backCard(entry: ShelfEntry?, angle: Double, x: CGFloat, y: CGFloat) -> some View {
        Group {
            if store.showFilePreviews, let entry, let image = store.thumbnails[entry.id] {
                FileCardView(entry: entry, image: image, theme: theme, fillsPhoto: true)
            } else {
                let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
                shape.fill(theme.inset)
                    .overlay { shape.strokeBorder(border) }
                    .frame(width: 116, height: 162)
            }
        }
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

private struct LinkCaption {
    let title: String
    let detail: String?

    init(_ entry: ShelfEntry) {
        let url = entry.url
        let host = url.host ?? url.absoluteString
        let authority = url.port.map { "\(host):\($0)" } ?? host
        let name = entry.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty, name.caseInsensitiveCompare(host) != .orderedSame,
           name.caseInsensitiveCompare(authority) != .orderedSame, name != url.absoluteString {
            title = name
            detail = authority
        } else {
            title = authority
            let path = url.path(percentEncoded: false)
            if !path.isEmpty && path != "/" { detail = path }
            else if let query = url.query { detail = "?\(query)" }
            else { detail = url.fragment.map { "#\($0)" } }
        }
    }
}

private struct FileCardView: View {
    let entry: ShelfEntry
    let image: NSImage?
    let theme: ShelfTheme
    var fillsPhoto = false

    private var isImage: Bool {
        entry.kind == .ownedImage || (!entry.isDirectory && UTType(filenameExtension: entry.url.pathExtension)?.conforms(to: .image) == true)
    }

    private var fileDetail: String {
        let ext = entry.url.pathExtension.uppercased()
        let kind = entry.isDirectory ? "Folder" : ext.isEmpty ? "File" : ext
        if let size = entry.imageSize { return "\(size.width)×\(size.height) · \(kind)" }
        if let bytes = entry.byteCount {
            return "\(kind) · \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))"
        }
        return kind
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        Group {
            if entry.kind == .webLink {
                linkFace
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ZStack {
                        theme.inset
                        if entry.isPDF, let image {
                            theme.inset
                            Image(nsImage: image).resizable().scaledToFit().padding(5)
                                .shadow(color: .black.opacity(0.20), radius: 2, y: 1)
                        } else if let image {
                            Image(nsImage: image).resizable()
                                .aspectRatio(contentMode: fillsPhoto ? .fill : .fit)
                                .frame(width: fillsPhoto ? 116 : 112, height: fillsPhoto ? 106 : 104)
                                .clipped()
                        } else if isImage {
                            Image(systemName: "photo").font(.system(size: 29)).foregroundStyle(.secondary)
                        } else {
                            Image(nsImage: entry.fileTypeIcon).resizable().scaledToFit()
                                .frame(width: 54, height: 54)
                        }
                    }
                    .frame(width: 116, height: 106)
                    .clipped()
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.displayName).font(.system(size: 11, weight: .semibold))
                            .lineLimit(2).truncationMode(.tail)
                        Text(fileDetail).font(.system(size: 10)).foregroundStyle(.secondary)
                            .lineLimit(1).minimumScaleFactor(0.85)
                    }
                    .padding(.horizontal, 9)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                }
            }
        }
        .frame(width: 116, height: 162)
        .background(theme.surface)
        .clipShape(shape)
        .overlay { shape.strokeBorder(theme.divider) }
        .shadow(color: .black.opacity(0.16), radius: 5, y: 3)
    }

    private var linkFace: some View {
        let caption = LinkCaption(entry)
        return VStack(alignment: .leading, spacing: 5) {
            Label("Web link", systemImage: "link")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color.accentColor)
            Spacer(minLength: 0)
            Text(caption.title).font(.system(size: 14, weight: .semibold))
                .lineLimit(3).truncationMode(.tail)
            if let detail = caption.detail {
                Text(detail).font(.system(size: 10)).foregroundStyle(.secondary)
                    .lineLimit(2).truncationMode(.middle)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

private struct VisibleImageRows: PreferenceKey {
    static let defaultValue: Set<UUID> = []

    static func reduce(value: inout Set<UUID>, nextValue: () -> Set<UUID>) {
        value.formUnion(nextValue())
    }
}

private struct ShelfBrowserView: View {
    @ObservedObject var store: ShelfStore
    @Environment(\.dismiss) private var dismiss
    private let viewport = "shelf-items-viewport"
    @State private var copyError: String?
    @State private var copied: UUID?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Shelf Items").font(.headline)
                Text(store.entries.count, format: .number)
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                if store.copyingImageID != nil {
                    ProgressView().controlSize(.small).accessibilityLabel("Copying image")
                } else if copied != nil {
                    Label("Copied", systemImage: "checkmark").font(.caption).foregroundStyle(.secondary)
                }
                Button("Done") { dismiss() }.controlSize(.small).keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16)
            .frame(height: 36)
            Divider()
            if store.entries.isEmpty {
                ContentUnavailableView("Shelf is empty", systemImage: "tray", description: Text("Drop files onto Shelf to stage them."))
            } else {
                GeometryReader { geometry in
                    let bounds = CGRect(origin: .zero, size: geometry.size)
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(store.entries) { entry in
                                row(for: entry)
                                    .background {
                                        if entry.isPhoto || entry.isPDF {
                                            GeometryReader { row in
                                                let frame = row.frame(in: .named(viewport))
                                                Color.clear.preference(key: VisibleImageRows.self, value: bounds.intersects(frame) ? [entry.id] : [])
                                            }
                                        }
                                    }
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                    }
                    .coordinateSpace(name: viewport)
                    .onPreferenceChange(VisibleImageRows.self) { ids in
                        store.setVisibleImageRows(ids)
                    }
                }
            }
        }
        .background(store.theme.canvas)
        .onChange(of: store.entries.isEmpty) { _, empty in if empty { dismiss() } }
        .task(id: copied) {
            guard copied != nil else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { copied = nil }
        }
        .alert("Couldn’t copy image", isPresented: Binding(get: { copyError != nil }, set: { if !$0 { copyError = nil } })) {
            Button("OK") { copyError = nil }
        } message: { Text(copyError ?? "") }
    }

    private func row(for entry: ShelfEntry) -> some View {
        let link = entry.kind == .webLink ? LinkCaption(entry) : nil
        let selected = store.frontEntry?.id == entry.id
        let title = link?.title ?? entry.displayName
        let detail = link?.detail ?? rowSource(for: entry)
        return HStack(spacing: 8) {
            Button {
                store.select(entry.id)
                dismiss()
            } label: {
                HStack(spacing: 10) {
                    rowIcon(for: entry)
                        .frame(width: 32, height: 32)
                        .background(store.theme.inset, in: RoundedRectangle(cornerRadius: 6))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).font(.subheadline.weight(.medium)).lineLimit(1).truncationMode(.middle)
                        if let detail {
                            Text(detail).font(.caption).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if entry.isKept {
                        Image(systemName: "pin.fill").font(.caption).foregroundStyle(.secondary).accessibilityLabel("Kept on Shelf")
                    }
                    if selected && store.entries.count > 1 {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor)
                            .accessibilityHidden(true)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .overlay {
                OutboundDragSurface(selection: .row(entry.id), store: store) {
                    store.select(entry.id)
                    dismiss()
                }.accessibilityHidden(true)
            }
            .accessibilityLabel(title)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityHint("Click to bring to front or drag this item out")
            .help(entry.kind == .webLink ? entry.url.absoluteString : [entry.displayName, entry.sourceURL?.host].compactMap { $0 }.joined(separator: " · "))
            Menu {
                rowActions(for: entry)
            } label: {
                Image(systemName: "ellipsis").frame(width: 24, height: 28)
            }
            .menuStyle(.borderlessButton)
            .labelStyle(.titleAndIcon)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Actions for \(title)")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(selected && store.entries.count > 1 ? Color.accentColor.opacity(0.10) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
        .contextMenu { rowActions(for: entry) }
    }

    private func command(_ item: ShelfItemCommand, title: String? = nil, action: @escaping () -> Void) -> some View {
        Button(role: item == .remove ? .destructive : nil, action: action) {
            Label(title ?? item.rawValue, systemImage: item.symbol).labelStyle(.titleAndIcon)
        }
    }

    @ViewBuilder
    private func rowActions(for entry: ShelfEntry) -> some View {
        command(entry.isKept ? .unpin : .pin) { store.toggleKeep(entry.id) }
        command(.front) { store.select(entry.id); dismiss() }
        if entry.isPhoto {
            command(.copy, title: store.copyingImageID == entry.id ? "Copying…" : nil) {
                Task {
                    copied = nil
                    do { if try await store.copyImage(entry.id) { copied = UUID() } }
                    catch OwnedArtifactStore.Failure.oversized { copyError = "Choose an image up to 20 MB and 40 megapixels." }
                    catch { copyError = "Shelf couldn’t read or copy this image." }
                }
            }.disabled(store.copyingImageID != nil)
        }
        if entry.kind == .ownedImage {
            command(.save) { store.saveImageAs(entry.id) }
        }
        Divider()
        command(entry.kind == .webLink ? .open : .reveal) { store.revealInFinder(entry) }
        command(.remove) { store.remove(entry.id) }
    }

    @ViewBuilder
    private func rowIcon(for entry: ShelfEntry) -> some View {
        if entry.kind == .webLink {
            Image(systemName: "link").font(.system(size: 17, weight: .medium))
                .foregroundStyle(Color.accentColor)
        } else if let image = store.thumbnails[entry.id] {
            if entry.isPDF {
                Image(nsImage: image).resizable().scaledToFit().padding(2).shadow(radius: 1)
            } else {
                Image(nsImage: image).resizable().scaledToFill()
            }
        } else if entry.kind == .ownedImage {
            Image(systemName: "photo").foregroundStyle(.secondary)
        } else {
            Image(nsImage: entry.fileTypeIcon).resizable().scaledToFit().padding(7)
        }
    }

    private func rowSource(for entry: ShelfEntry) -> String? {
        switch entry.kind {
        case .webLink: nil
        case .ownedImage:
            [entry.imageSize.map { "\($0.width)×\($0.height)" },
             entry.byteCount.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) },
             entry.url.pathExtension.uppercased()].compactMap { $0 }.joined(separator: " · ")
        case .local:
            [entry.isPDF ? "PDF" : nil, entry.url.deletingLastPathComponent().lastPathComponent,
             entry.byteCount.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }]
                .compactMap { $0 }.joined(separator: " · ")
        }
    }
}
