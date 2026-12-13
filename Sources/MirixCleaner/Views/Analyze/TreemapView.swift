import SwiftUI

struct TreemapView: View {
    let entries: [AnalyzeEntry]
    var isSelectMode: Bool = false
    var selectedPaths: Set<String> = []
    let onToggleSelect: (AnalyzeEntry) -> Void
    let onOpenFolder: (AnalyzeEntry) -> Void
    let onRevealInFinder: (AnalyzeEntry) -> Void
    let onTrash: (AnalyzeEntry) -> Void

    @State private var hoveredID: String? = nil

    var body: some View {
        GeometryReader { geo in
            let tiles = SquarifiedTreemap.layout(
                entries: entries,
                in: CGRect(origin: .zero, size: geo.size),
                gap: 6,
                maxTopTiles: 12
            )

            ZStack(alignment: .topLeading) {
                ForEach(tiles) { tile in
                    let isHover = hoveredID == tile.id
                    let isSelected = tile.path.map { selectedPaths.contains($0) } ?? false
                    let baseColor = tile.isGroup
                        ? Color(hex: 0x67584B)
                        : AppTheme.treemapPalette[tile.colorIndex % AppTheme.treemapPalette.count]

                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(baseColor.opacity(isSelected ? 1.0 : (isHover ? 0.98 : 0.90)))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(
                                        isSelected ? Color.white : Color.white.opacity(isHover ? 0.30 : 0.08),
                                        lineWidth: isSelected ? 2.2 : (isHover ? 1.2 : 0.8)
                                    )
                            )

                        if isSelected {
                            VStack {
                                HStack {
                                    Spacer()
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 15))
                                        .foregroundStyle(Color.white)
                                        .padding(7)
                                }
                                Spacer()
                            }
                        }

                        if tile.rect.width > 64 && tile.rect.height > 44 {
                            VStack(spacing: 4) {
                                HStack(spacing: 5) {
                                    Image(systemName: tile.isGroup ? "square.grid.2x2" : (tile.isDir ? "folder" : "doc"))
                                        .font(.system(size: 12, weight: .regular))
                                        .foregroundStyle(Color.white.opacity(0.86))
                                    Text(tile.name)
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(Color.white)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Text(ByteFormatter.format(tile.size))
                                    .font(.system(size: 11.5))
                                    .monospacedDigit()
                                    .foregroundStyle(Color.white.opacity(0.74))
                            }
                            .padding(.horizontal, 10)
                        }
                    }
                    .frame(width: tile.rect.width, height: tile.rect.height)
                    .handCursor(!tile.isGroup)
                    .scaleEffect(isHover ? 0.992 : 1.0)
                    .offset(x: tile.rect.minX, y: tile.rect.minY)
                    .animation(.easeOut(duration: 0.14), value: isHover)
                    .onHover { hovering in
                        hoveredID = hovering ? tile.id : (hoveredID == tile.id ? nil : hoveredID)
                    }
                    .onTapGesture {
                        guard !tile.isGroup, let path = tile.path,
                              let entry = entries.first(where: { $0.path == path }) else { return }
                        if isSelectMode {
                            onToggleSelect(entry)
                        } else if entry.isDir {
                            onOpenFolder(entry)
                        } else {
                            onRevealInFinder(entry)
                        }
                    }
                    .contextMenu {
                        if !tile.isGroup, let path = tile.path,
                           let entry = entries.first(where: { $0.path == path }) {
                            if entry.isDir {
                                Button("Open Folder") { onOpenFolder(entry) }
                            }
                            Button("Reveal in Finder") { onRevealInFinder(entry) }
                            Divider()
                            Button("Move to Trash", role: .destructive) { onTrash(entry) }
                        }
                    }
                }
            }
        }
    }
}
