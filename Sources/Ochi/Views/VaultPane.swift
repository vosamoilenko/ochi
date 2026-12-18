import AppKit
import SwiftUI

struct VaultPane: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().overlay(Token.Palette.hairline)
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: Header

    private var header: some View {
        let entries = model.vaultEntries
        let orphans = entries.count(where: \.isOrphan)
        let isReading = model.isReadingVault && entries.isEmpty
        return HStack(spacing: 6) {
            Text("VAULT")
                .font(.system(size: 9, weight: .semibold).monospaced())
                .foregroundStyle(Token.Palette.fogLow)
                .tracking(0.6)

            Text(verbatim: isReading ? "reading…" : "\(entries.count) in the Keychain")
                .font(Self.mono)
                .foregroundStyle(Token.Palette.ashMid)
                .monospacedDigit()

            if orphans > 0, !isReading {
                Text(verbatim: "\(orphans) orphaned")
                    .font(Self.mono)
                    .foregroundStyle(Token.Palette.warning)
                    .monospacedDigit()
            }

            Spacer(minLength: 6)

            IconButton(symbol: "arrow.clockwise", help: "Re-read the vault") {
                Task { await model.loadVaultInventory() }
            }
            IconButton(symbol: "xmark", help: "Close the vault (esc)") {
                model.send(.toggleVault)
            }
        }
        .lineLimit(1)
        .padding(.bottom, 4)
    }

    // MARK: Body

    @ViewBuilder
    private var content: some View {
        if model.isReadingVault, model.vaultEntries.isEmpty {
            notice("Reading the vault…")
        } else if let notice = model.vaultNotice, model.vaultEntries.isEmpty {
            self.notice(notice)
        } else {
            table
        }
    }

    private var table: some View {
        VStack(alignment: .leading, spacing: 0) {
            columnHeadings
            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(model.vaultEntries) { entry in
                        row(entry)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onChange(of: model.vaultEntries) { model.cancelPendingVaultDelete() }
    }

    private var columnHeadings: some View {
        HStack(spacing: Self.gutter) {
            heading("ITEM", width: Self.itemWidth)
            heading("SECRET", width: nil)
            heading("FROM", width: Self.sourceWidth)
            heading("STORED", width: Self.ageWidth)
            Color.clear.frame(width: Token.Metric.overlayChipSize, height: 1)
            Color.clear.frame(width: Token.Metric.overlayChipSize, height: 1)
        }
        .frame(height: Token.Metric.vaultHeaderHeight)
    }

    private func heading(_ text: String, width: CGFloat?) -> some View {
        Text(verbatim: text)
            .font(.system(size: 8, weight: .semibold).monospaced())
            .foregroundStyle(Token.Palette.fogLow)
            .tracking(0.5)
            .frame(width: width, alignment: .leading)
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
    }

    // MARK: One item

    private func row(_ entry: VaultInventoryEntry) -> some View {
        let revealed = model.vaultReveal(entry)
        return HStack(spacing: Self.gutter) {
            item(entry)
                .frame(width: Self.itemWidth, alignment: .leading)

            secret(entry, revealed: revealed)
                .frame(maxWidth: .infinity, alignment: .leading)

            Text(verbatim: entry.sourceBundleID.map(Self.appName) ?? "—")
                .font(Self.mono)
                .foregroundStyle(Token.Palette.fogLow)
                .frame(width: Self.sourceWidth, alignment: .leading)

            Text(verbatim: entry.entry.createdAt.compactAgo())
                .font(Self.mono)
                .foregroundStyle(Token.Palette.fogLow)
                .monospacedDigit()
                .frame(width: Self.ageWidth, alignment: .leading)

            RevealChip(isRevealed: revealed != nil) {
                model.toggleVaultReveal(entry)
            }

            TrashChip(isArmed: model.isPendingVaultDelete(entry)) {
                model.requestVaultDelete(entry)
            }
        }
        .lineLimit(1)
        .truncationMode(.tail)
        .frame(height: Token.Metric.vaultRowHeight)
    }

    @ViewBuilder
    private func item(_ entry: VaultInventoryEntry) -> some View {
        if entry.isOrphan {
            HStack(spacing: 4) {
                Image(systemName: "questionmark.circle")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Token.Palette.warning)
                Text("Orphaned item")
                    .font(Self.mono)
                    .foregroundStyle(Token.Palette.warning)
            }
            .help("This secret is in the Keychain, but no clip in the history points at it.")
        } else {
            Text(verbatim: "Secret")
                .font(Self.mono)
                .foregroundStyle(Token.Palette.boneWhite)
        }
    }

    @ViewBuilder
    private func secret(_ entry: VaultInventoryEntry, revealed: String?) -> some View {
        if let revealed {
            Text(verbatim: revealed)
                .font(Self.mono)
                .foregroundStyle(Token.Palette.success)
                .textSelection(.enabled)
        } else {
            Text(verbatim: entry.mask ?? ClipStore.vaultMask)
                .font(Self.mono)
                .foregroundStyle(Token.Palette.ashMid)
        }
    }

    private func notice(_ message: String) -> some View {
        Text(verbatim: message)
            .font(Self.mono)
            .foregroundStyle(Token.Palette.fogLow)
            .padding(.top, 4)
    }

    private static func appName(for bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        else { return bundleID }
        return url.deletingPathExtension().lastPathComponent
    }

    private static let mono = Font.system(size: 10, design: .monospaced)
    private static let gutter: CGFloat = 8
    private static let itemWidth: CGFloat = 140
    private static let sourceWidth: CGFloat = 90
    private static let ageWidth: CGFloat = 56
}

private struct RevealChip: View {
    let isRevealed: Bool
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: isRevealed ? "eye.fill" : "eye")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(foreground)
                .frame(
                    width: Token.Metric.overlayChipSize,
                    height: Token.Metric.overlayChipSize
                )
                .glassEffect(
                    isHovering ? Token.Surface.control : Token.Surface.none,
                    in: RoundedRectangle(
                        cornerRadius: Token.Metric.overlayChipRadius,
                        style: .continuous
                    )
                )
        }
        .buttonStyle(.plain)
        .help(isRevealed ? "Hide this secret" : "Reveal this secret for 10 seconds")
        .onHover { hovering in
            withAnimation(Motion.hoverOverlay) { isHovering = hovering }
        }
    }

    private var foreground: Color {
        if isRevealed { return Token.Palette.success }
        return isHovering ? Token.Palette.boneWhite : Token.Palette.fogLow
    }
}

private struct TrashChip: View {
    let isArmed: Bool
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: isArmed ? "trash.fill" : "trash")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(foreground)
                .frame(
                    width: Token.Metric.overlayChipSize,
                    height: Token.Metric.overlayChipSize
                )
                .glassEffect(
                    isHovering || isArmed ? Token.Surface.control : Token.Surface.none,
                    in: RoundedRectangle(
                        cornerRadius: Token.Metric.overlayChipRadius,
                        style: .continuous
                    )
                )
        }
        .buttonStyle(.plain)
        .help(isArmed ? "Answer the question in the toolbar" : "Delete this secret")
        .onHover { hovering in
            withAnimation(Motion.hoverOverlay) { isHovering = hovering }
        }
    }

    private var foreground: Color {
        if isArmed { return Token.Palette.error }
        return isHovering ? Token.Palette.boneWhite : Token.Palette.fogLow
    }
}
