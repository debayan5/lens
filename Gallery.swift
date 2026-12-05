import SwiftUI
import Photos
import AVKit

final class LensLibrary: ObservableObject {
    @Published var assets: [PHAsset] = []
    @Published var denied = false

    func load() {
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { st in
            DispatchQueue.main.async {
                guard st == .authorized || st == .limited else { self.denied = true; return }
                self.denied = false
                self.assets = Self.fetch()
            }
        }
    }

    static func fetch() -> [PHAsset] {
        guard let a = LensSave.album() else { return [] }
        let o = PHFetchOptions()
        o.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        var out: [PHAsset] = []
        PHAsset.fetchAssets(in: a, options: o).enumerateObjects { x, _, _ in out.append(x) }
        return out
    }

    func delete(_ a: PHAsset) {
        PHPhotoLibrary.shared().performChanges({ PHAssetChangeRequest.deleteAssets([a] as NSArray) }) { ok, _ in
            if ok { DispatchQueue.main.async { self.assets.removeAll { $0.localIdentifier == a.localIdentifier } } }
        }
    }

    // Original file size in bytes, as read by Photos
    static func fileSize(_ a: PHAsset) -> Int64? {
        let res = PHAssetResource.assetResources(for: a)
        guard let r = res.first(where: { $0.type == .photo || $0.type == .video }) ?? res.first,
              r.responds(to: NSSelectorFromString("fileSize")) else { return nil }
        return (r.value(forKey: "fileSize") as? NSNumber)?.int64Value
    }

    static func fileExtension(_ a: PHAsset) -> String {
        let res = PHAssetResource.assetResources(for: a)
        guard let r = res.first(where: { $0.type == .photo || $0.type == .video }) ?? res.first else { return "" }
        return (r.originalFilename as NSString).pathExtension.uppercased()
    }

    static func share(_ a: PHAsset) {
        if a.mediaType == .video {
            PHImageManager.default().requestAVAsset(forVideo: a, options: nil) { av, _, _ in
                if let u = (av as? AVURLAsset)?.url { DispatchQueue.main.async { presentShare([u]) } }
            }
        } else {
            let o = PHImageRequestOptions()
            o.isNetworkAccessAllowed = true
            PHImageManager.default().requestImageDataAndOrientation(for: a, options: o) { data, _, _, _ in
                if let d = data, let img = UIImage(data: d) { DispatchQueue.main.async { presentShare([img]) } }
            }
        }
    }
}

struct AssetImage: View {
    let asset: PHAsset
    let size: CGSize
    var fill = true
    @State private var img: UIImage?

    var body: some View {
        Group {
            if let img = img {
                Image(uiImage: img).resizable().aspectRatio(contentMode: fill ? .fill : .fit)
            } else {
                Color.white.opacity(0.08)
            }
        }
        .onAppear {
            let o = PHImageRequestOptions()
            o.deliveryMode = .opportunistic
            o.isNetworkAccessAllowed = true
            PHImageManager.default().requestImage(for: asset, targetSize: size, contentMode: .aspectFit, options: o) { i, _ in
                if let i = i { DispatchQueue.main.async { img = i } }
            }
        }
    }
}

struct ViewIndex: Identifiable { let id: Int }

struct GalleryView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var lib = LensLibrary()
    @State private var viewing: ViewIndex?
    private let cols = Array(repeating: GridItem(.flexible(), spacing: 2), count: 3)

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                HStack {
                    Text("Lens").font(.title2.bold())
                    Spacer()
                    Button("Done") { dismiss() }.foregroundColor(.yellow)
                }
                .padding(.horizontal, 20).padding(.vertical, 12)

                if lib.denied {
                    Text("Allow photo access in the iPhone Settings to see your Lens photos here.")
                        .multilineTextAlignment(.center).foregroundColor(.white.opacity(0.7)).padding()
                    Spacer()
                } else if lib.assets.isEmpty {
                    Spacer()
                    Text("No Lens photos yet").foregroundColor(.white.opacity(0.6))
                    Spacer()
                } else {
                    ScrollView {
                        LazyVGrid(columns: cols, spacing: 2) {
                            ForEach(Array(lib.assets.enumerated()), id: \.element.localIdentifier) { i, a in
                                Button { viewing = ViewIndex(id: i) } label: {
                                    Color.clear.aspectRatio(1, contentMode: .fit)
                                        .overlay(AssetImage(asset: a, size: CGSize(width: 300, height: 300)))
                                        .overlay(alignment: .bottomTrailing) {
                                            if a.mediaType == .video {
                                                Image(systemName: "video.fill").font(.caption).padding(4).foregroundColor(.white)
                                            }
                                        }
                                        .clipped()
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
        }
        .foregroundColor(.white)
        .onAppear { lib.load() }
        .fullScreenCover(item: $viewing) { v in PagerView(lib: lib, start: v.id) }
    }
}

struct PagerView: View {
    @ObservedObject var lib: LensLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var index: Int
    @State private var showInfo = false

    init(lib: LensLibrary, start: Int) {
        self.lib = lib
        _index = State(initialValue: start)
    }

    private var current: PHAsset? { lib.assets.indices.contains(index) ? lib.assets[index] : nil }

    private var infoText: String {
        guard let a = current else { return "" }
        let f = DateFormatter()
        f.dateStyle = .medium; f.timeStyle = .short
        let kind = a.mediaType == .video ? String(format: "Video, %.0f s", a.duration) : "Photo"
        let mp = Double(a.pixelWidth * a.pixelHeight) / 1_000_000
        var size = ""
        if let bytes = LensLibrary.fileSize(a) { size = String(format: " · %.1f MB", Double(bytes) / 1_000_000) }
        let ext = LensLibrary.fileExtension(a)
        return "\(kind)\(ext.isEmpty ? "" : " · " + ext)\n"
            + String(format: "%.1f MP", mp) + size + "\n\(a.pixelWidth) × \(a.pixelHeight)\n"
            + (a.creationDate.map { f.string(from: $0) } ?? "")
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if !lib.assets.isEmpty {
                TabView(selection: $index) {
                    ForEach(Array(lib.assets.enumerated()), id: \.element.localIdentifier) { i, a in
                        AssetPage(asset: a).tag(i)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .ignoresSafeArea()
            }
            VStack {
                HStack {
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.left").font(.title3.weight(.semibold)).frame(width: 44, height: 44)
                    }
                    Spacer()
                }
                .padding(.horizontal, 12)
                Spacer()
                HStack(spacing: 56) {
                    Button { if let a = current { LensLibrary.share(a) } } label: { Image(systemName: "square.and.arrow.up") }
                    Button { showInfo = true } label: { Image(systemName: "info.circle") }
                    Button { if let a = current { lib.delete(a) } } label: { Image(systemName: "trash") }
                }
                .font(.title2)
                .padding(.bottom, 24)
            }
            .foregroundColor(.white)
        }
        .onChange(of: lib.assets.count) { n in
            if n == 0 { dismiss() } else if index >= n { index = n - 1 }
        }
        .alert("Info", isPresented: $showInfo) { Button("OK", role: .cancel) {} } message: { Text(infoText) }
    }
}

struct AssetPage: View {
    let asset: PHAsset
    @State private var scale: CGFloat = 1

    var body: some View {
        if asset.mediaType == .video {
            VideoPage(asset: asset)
        } else {
            AssetImage(asset: asset, size: CGSize(width: 1600, height: 1600), fill: false)
                .scaleEffect(scale)
                .gesture(MagnificationGesture()
                    .onChanged { scale = max(1, $0) }
                    .onEnded { _ in withAnimation { scale = 1 } })
        }
    }
}

struct VideoPage: View {
    let asset: PHAsset
    @State private var player: AVPlayer?

    var body: some View {
        Group {
            if let player = player { VideoPlayer(player: player) } else { ProgressView() }
        }
        .onAppear {
            let o = PHVideoRequestOptions()
            o.isNetworkAccessAllowed = true
            PHImageManager.default().requestPlayerItem(forVideo: asset, options: o) { item, _ in
                if let item = item { DispatchQueue.main.async { player = AVPlayer(playerItem: item) } }
            }
        }
        .onDisappear { player?.pause() }
    }
}
