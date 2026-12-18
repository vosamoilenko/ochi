import SwiftUI

struct DebugPanel: View {
    var log: CaptureDebugLog = .shared

    private static let visibleRows = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            header
            Divider().overlay(Token.Palette.hairline)
            if let dump = log.latest {
                rows(for: dump)
            } else {
                Text("Waiting for a copy…")
                    .font(Self.mono)
                    .foregroundStyle(Token.Palette.fogLow)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(height: Token.Metric.debugPanelHeight, alignment: .top)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Token.Palette.slateSink.opacity(0.55))
        .overlay(
            RoundedRectangle(cornerRadius: Token.Metric.controlRadius, style: .continuous)
                .strokeBorder(Token.Palette.hairline, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: Token.Metric.controlRadius, style: .continuous))
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            Text("RAW INPUT")
                .font(.system(size: 9, weight: .semibold).monospaced())
                .foregroundStyle(Token.Palette.fogLow)
                .tracking(0.6)

            if let dump = log.latest {
                Text(dump.outcome.label)
                    .font(.system(size: 9, weight: .semibold).monospaced())
                    .foregroundStyle(dump.outcome.isSkip ? Token.Palette.warning : Token.Palette.success)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(
                        Capsule().fill(
                            (dump.outcome.isSkip ? Token.Palette.warning : Token.Palette.success)
                                .opacity(0.14)
                        )
                    )

                Text(dump.sourceBundleID)
                    .font(Self.mono)
                    .foregroundStyle(Token.Palette.ashMid)
                    .lineLimit(1)
                    .truncationMode(.head)

                Spacer(minLength: 4)

                // Verbatim: `Text` interpolates an `Int` through `LocalizedStringKey`, which adds grouping separators.
                Text(verbatim: "#\(dump.changeCount) · \(dump.entries.count) types · \(dump.totalBytes) B")
                    .font(Self.mono)
                    .foregroundStyle(Token.Palette.fogLow)
            } else {
                Spacer(minLength: 0)
            }
        }
    }

    // MARK: Rows

    @ViewBuilder
    private func rows(for dump: PasteboardDump) -> some View {
        ForEach(dump.entries.prefix(Self.visibleRows)) { entry in
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(entry.type)
                    .foregroundStyle(Token.Palette.boneWhite.opacity(0.75))
                    .frame(width: 210, alignment: .leading)
                    .lineLimit(1)
                    .truncationMode(.head)

                Text(verbatim: "\(entry.byteCount)")
                    .foregroundStyle(Token.Palette.fogLow)
                    .frame(width: 52, alignment: .trailing)

                Text(entry.preview ?? "⟨binary⟩")
                    .foregroundStyle(
                        entry.preview == nil
                            ? Token.Palette.fogLow
                            : Token.Palette.boneWhite.opacity(0.92)
                    )
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .font(Self.mono)
        }

        if dump.entries.count > Self.visibleRows {
            Text(verbatim: "+\(dump.entries.count - Self.visibleRows) more type(s)")
                .font(Self.mono)
                .foregroundStyle(Token.Palette.fogLow)
        }
    }

    private static let mono = Font.system(size: 10, design: .monospaced)
}
