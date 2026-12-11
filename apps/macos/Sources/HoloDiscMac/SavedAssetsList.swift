import AppKit
import HoloDiscCore
import SwiftUI

/// Everything generated previously that is still on disk — depth holograms and
/// Meshy 3D models — with one click to put an asset back on the disc.
struct SavedAssetsList: View {
    @Bindable var model: StudioModel

    @State private var meshes: [SavedMeshAsset] = []
    @State private var depths: [SavedDepthAsset] = []
    @State private var loaded = false
    @State private var busy: Set<String> = []
    @State private var added: Set<String> = []
    @State private var failures: [String: String] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !loaded {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Looking for saved 3D assets…")
                        .font(Theme.label)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 120)
            } else if meshes.isEmpty && depths.isEmpty {
                emptyState
            } else {
                if !depths.isEmpty {
                    section("Depth Holograms", count: depths.count) {
                        ForEach(depths) { asset in depthRow(asset) }
                    }
                }
                if !meshes.isEmpty {
                    section("3D Models", count: meshes.count) {
                        ForEach(meshes) { asset in meshRow(asset) }
                    }
                }
                Text("Kept in Application Support › HoloDisc so generated 3D assets stay reusable across projects.")
                    .font(Theme.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task { await reload() }
    }

    private func reload() async {
        let found = await Task.detached(priority: .userInitiated) { () -> ([SavedMeshAsset], [SavedDepthAsset]) in
            let store = SavedAssetStore()
            return (store.meshAssets(), store.depthAssets())
        }.value
        meshes = found.0
        depths = found.1
        loaded = true
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "tray")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(Theme.textFaint)
                .accessibilityHidden(true)
            Text("No saved 3D assets yet")
                .font(Theme.sectionHeader)
                .foregroundStyle(.primary)
            Text("Every Meshy model and depth hologram you generate is saved locally and appears here for one-click reuse.")
                .font(Theme.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 40)
        .frame(maxWidth: .infinity, minHeight: 180)
    }

    private func section<Rows: View>(_ title: String, count: Int, @ViewBuilder rows: () -> Rows) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(title)
                    .font(Theme.subsectionHeader)
                    .foregroundStyle(.secondary)
                Text("\(count)")
                    .font(Theme.caption.monospacedDigit())
                    .foregroundStyle(Theme.textFaint)
            }
            VStack(spacing: 0) { rows() }
                .studioGroupSurface(cornerRadius: 10)
        }
    }

    // MARK: Rows

    private func depthRow(_ asset: SavedDepthAsset) -> some View {
        let isNB3 = asset.depthModel == DepthEstimationBackend.nanoBanana3DepthModelID
        let variant = asset.depthModel.flatMap(DepthPro2Variant.resolve)
        let modelLabel = isNB3 ? "Nano Banana 3" : ("Depth Anything V2" + (variant.map { " \($0.shortLabel)" } ?? ""))
        let detail = [modelLabel, Self.date(asset.createdAt)]
        return row(
            id: asset.id,
            title: asset.displayName,
            detail: detail.joined(separator: " · "),
            thumbnail: asset.sourceImageURL,
            symbol: "square.3.layers.3d",
            reveal: asset.directory,
            last: asset.id == depths.last?.id,
            adjust: { model.adjustSavedDepth(asset) }
        ) {
            await model.addSavedDepth(asset)
        }
    }

    private func meshRow(_ asset: SavedMeshAsset) -> some View {
        let detail = [asset.url.pathExtension.uppercased(), formatBytes(asset.fileSize), Self.date(asset.modifiedAt)]
        return row(
            id: asset.id,
            title: asset.name,
            detail: detail.joined(separator: " · "),
            thumbnail: nil,
            meshAsset: asset,
            symbol: "cube.transparent",
            reveal: asset.url,
            last: asset.id == meshes.last?.id,
            adjust: nil
        ) {
            await model.addSavedMesh(asset)
        }
    }

    private static func date(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .omitted)
    }

    private func row(id: String, title: String, detail: String, thumbnail: URL?, meshAsset: SavedMeshAsset? = nil,
                     symbol: String, reveal: URL, last: Bool, adjust: (() -> Void)?,
                     add: @escaping @MainActor () async -> String?) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                SavedThumbnail(url: thumbnail, meshAsset: meshAsset, symbol: symbol)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(Theme.labelMedium)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(detail)
                        .font(Theme.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let failure = failures[id] {
                        Text(failure)
                            .font(Theme.caption)
                            .foregroundStyle(Theme.warn)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let adjust {
                    Button("Adjust…", action: adjust)
                        .controlSize(.small)
                        .fixedSize()
                        .disabled(model.isGenerating)
                }
                Button { NSWorkspace.shared.activateFileViewerSelecting([reveal]) } label: {
                    Image(systemName: "folder")
                }
                .controlSize(.small)
                .accessibilityLabel("Reveal in Finder")
                addButton(id: id, add: add)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            if !last { Divider().padding(.leading, 74) }
        }
        .contextMenu {
            Button("Add to Disc") { run(id: id, add) }
            if let adjust { Button("Adjust…", action: adjust).disabled(model.isGenerating) }
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([reveal]) }
        }
    }

    @ViewBuilder
    private func addButton(id: String, add: @escaping @MainActor () async -> String?) -> some View {
        if added.contains(id) {
            Label("Added", systemImage: "checkmark")
                .font(Theme.labelMedium)
                .foregroundStyle(Theme.ok)
                .frame(minWidth: 84)
        } else {
            Button { run(id: id, add) } label: {
                if busy.contains(id) {
                    ProgressView().controlSize(.small).frame(minWidth: 66)
                } else {
                    Text("Add to Disc").frame(minWidth: 66)
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.accent)
            .controlSize(.small)
            .disabled(busy.contains(id))
        }
    }

    private func run(id: String, _ add: @escaping @MainActor () async -> String?) {
        guard !busy.contains(id) else { return }
        busy.insert(id)
        failures[id] = nil
        Task {
            let failure = await add()
            busy.remove(id)
            if let failure {
                failures[id] = failure
                return
            }
            added.insert(id)
            try? await Task.sleep(for: .seconds(2))
            added.remove(id)
        }
    }
}

private struct SavedThumbnail: View {
    let url: URL?
    var meshAsset: SavedMeshAsset? = nil
    let symbol: String
    @State private var image: NSImage?

    private var meshThumbnail: NSImage? {
        guard let meshAsset else { return nil }
        return SavedMeshThumbnailStore.shared.thumbnail(for: meshAsset)
    }

    private var isMeshLoading: Bool {
        guard let meshAsset else { return false }
        return SavedMeshThumbnailStore.shared.isLoading(meshAsset)
    }

    var body: some View {
        let resolved = image ?? meshThumbnail
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.surfaceElevated)
            if let resolved {
                if meshAsset != nil {
                    Image(nsImage: resolved)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .padding(3)
                        .transition(.opacity)
                } else {
                    Image(nsImage: resolved)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                }
            } else if isMeshLoading {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.75)
            } else {
                Image(systemName: symbol)
                    .font(.system(size: 18, weight: .light))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 52, height: 52)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.hairlineSubtle, lineWidth: 0.75))
        .animation(.easeOut(duration: 0.16), value: resolved != nil)
        .accessibilityHidden(true)
        .task(id: meshAsset?.id) {
            if let meshAsset {
                SavedMeshThumbnailStore.shared.requestThumbnail(for: meshAsset)
            }
        }
        .task(id: url) {
            guard let url else { return }
            let decoded = await Task.detached(priority: .utility) {
                DepthImageIO.cgImage(contentsOf: url, maxDimension: 160)
            }.value
            if let decoded {
                image = NSImage(cgImage: decoded, size: NSSize(width: decoded.width, height: decoded.height))
            }
        }
    }
}
