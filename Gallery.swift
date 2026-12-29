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

    // Delete several at once: iOS asks for confirmation only once for the whole group
    func delete(_ list: [PHAsset]) {
        guard !list.isEmpty else { return }
        PHPhotoLibrary.shared().performChanges({ PHAssetChangeRequest.deleteAssets(list as NSArray) }) { ok, _ in
            if ok {
                let ids = Set(list.map { $0.localIdentifier })
                DispatchQueue.main.async { self.assets.removeAll { ids.contains($0.localIdentifier) } }
            }
        }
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

private struct GridTopKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

struct GalleryView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var lib = LensLibrary()
    @State private var viewing: ViewIndex?
    @State private var selecting = false
    @State private var closing = false
    @State private var picked: Set<String> = []
    private let cols = Array(repeating: GridItem(.flexible(), spacing: 2), count: 3)

    private func toggle(_ a: PHAsset) {
        if picked.contains(a.localIdentifier) { picked.remove(a.localIdentifier) } else { picked.insert(a.localIdentifier) }
    }

    private var deleteBar: some View {
        VStack {
            Spacer()
            Button {
                // iOS shows its own confirmation once for the whole selection
                let list = lib.assets.filter { picked.contains($0.localIdentifier) }
                lib.delete(list)
                picked = []
                selecting = false
            } label: {
                Text(picked.isEmpty ? "Select photos to delete" : "Delete \(picked.count)")
                    .font(.headline)
                    .foregroundColor(.white)
                    .padding(.horizontal, 28).padding(.vertical, 12)
                    .background(Capsule().fill(picked.isEmpty ? Color.gray.opacity(0.5) : Color.red))
            }
            .disabled(picked.isEmpty)
            .padding(.bottom, 24)
        }
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                HStack(spacing: 14) {
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 16, weight: .semibold)).foregroundColor(.white)
                            .frame(width: 36, height: 36)
                            .background(Circle().fill(Color.white.opacity(0.16)))
                    }
                    .buttonStyle(PressStyle())
                    Text("Gallery").font(.title2.bold())
                    Spacer()
                    if !lib.assets.isEmpty {
                        Button(selecting ? "Cancel" : "Select") {
                            selecting.toggle()
                            picked = []
                        }
                        .foregroundColor(.yellow)
                    }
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
                                Button {
                                    if selecting { toggle(a) } else { viewing = ViewIndex(id: i) }
                                } label: {
                                    Color.clear.aspectRatio(1, contentMode: .fit)
                                        .overlay(AssetImage(asset: a, size: CGSize(width: 300, height: 300)))
                                        .overlay(alignment: .bottomTrailing) {
                                            if a.mediaType == .video {
                                                Image(systemName: "video.fill").font(.caption).padding(4).foregroundColor(.white)
                                            }
                                        }
                                        .overlay(alignment: .topTrailing) {
                                            if selecting {
                                                let on = picked.contains(a.localIdentifier)
                                                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                                                    .font(.title3)
                                                    .foregroundColor(on ? .yellow : .white)
                                                    .padding(6)
                                            }
                                        }
                                        .clipped()
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .background(GeometryReader { p in
                            Color.clear.preference(key: GridTopKey.self, value: p.frame(in: .named("lensGrid")).minY)
                        })
                    }
                    .coordinateSpace(name: "lensGrid")
                    .onPreferenceChange(GridTopKey.self) { y in
                        // pulled down past the top of the list: close the gallery and return to the camera
                        if y > 90 && !selecting && !closing && viewing == nil {
                            closing = true
                            dismiss()
                        }
                    }
                }
            }
            if selecting { deleteBar }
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
    @State private var dragX: CGFloat = 0
    @State private var dragY: CGFloat = 0
    @State private var axis: Axis?
    @State private var pullToClose = false
    @State private var scale: CGFloat = 1
    @State private var pinch: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var panDrag: CGSize = .zero

    init(lib: LensLibrary, start: Int) {
        self.lib = lib
        _index = State(initialValue: start)
    }

    private var current: PHAsset? { lib.assets.indices.contains(index) ? lib.assets[index] : nil }
    private var visible: [Int] { [index - 1, index, index + 1].filter { lib.assets.indices.contains($0) } }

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

    private var controls: some View {
        VStack {
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left").font(.title3.weight(.semibold)).frame(width: 44, height: 44)
                }
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.top, 50)
            Spacer()
            HStack(spacing: 56) {
                Button { if let a = current { LensLibrary.share(a) } } label: { Image(systemName: "square.and.arrow.up") }
                Button { showInfo = true } label: { Image(systemName: "info.circle") }
                Button { if let a = current { lib.delete(a) } } label: { Image(systemName: "trash") }
            }
            .font(.title2)
            .padding(.bottom, 40)
        }
        .foregroundColor(.white)
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            ZStack {
                Color.black.opacity(1 - Double(min(max(dragY, 0) / 600, 0.7))).ignoresSafeArea()
                ForEach(visible, id: \.self) { i in
                    let cur = i == index
                    AssetPage(asset: lib.assets[i])
                        .frame(width: w, height: h)
                        .scaleEffect(cur ? scale * pinch * (1 - min(max(dragY, 0) / 1800, 0.18)) : 1)
                        .offset(x: CGFloat(i - index) * w + dragX + (cur ? pan.width + panDrag.width : 0),
                                y: cur ? dragY + pan.height + panDrag.height : 0)
                }
                controls
                    .opacity(1 - Double(min(max(abs(dragY), abs(dragX)) / 220, 1)))
            }
            .contentShape(Rectangle())
            .gesture(dragGesture(w, h))
            .simultaneousGesture(MagnificationGesture()
                .onChanged { pinch = $0 }
                .onEnded { v in
                    scale = min(max(scale * v, 1), 6)
                    pinch = 1
                    if scale <= 1.01 { scale = 1; pan = .zero }
                })
            .onTapGesture(count: 2) {                           // double tap: zoom in or back out
                guard current?.mediaType != .video else { return }
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                    if scale > 1.01 { scale = 1; pan = .zero } else { scale = 2.5 }
                }
            }
        }
        .ignoresSafeArea()
        .onChange(of: lib.assets.count) { n in
            if n == 0 { dismiss() } else if index >= n { index = n - 1 }
        }
        .alert("Info", isPresented: $showInfo) { Button("OK", role: .cancel) {} } message: { Text(infoText) }
    }

    // One drag does it all: swipe sideways for the next photo, pull down to close,
    // and move around when zoomed (pulling down at the very top of a zoomed photo closes it too)
    private func dragGesture(_ w: CGFloat, _ h: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { v in
                let dx = v.translation.width
                let dy = v.translation.height
                if axis == nil {
                    guard abs(dx) > 6 || abs(dy) > 6 else { return }
                    if scale > 1.01 {
                        let atTop = pan.height >= (scale - 1) * h / 2 - 2
                        pullToClose = atTop && dy > 0 && abs(dy) > abs(dx)
                        axis = pullToClose ? .vertical : .horizontal
                    } else {
                        axis = abs(dx) > abs(dy) ? .horizontal : .vertical
                        pullToClose = axis == .vertical && dy > 0
                    }
                }
                if scale > 1.01 && !pullToClose { panDrag = v.translation; return }
                if axis == .horizontal {
                    var x = dx
                    if (index == 0 && x > 0) || (index == lib.assets.count - 1 && x < 0) { x *= 0.35 }    // rubber band at the ends
                    dragX = x
                } else if pullToClose {
                    dragY = max(dy, 0)
                }
            }
            .onEnded { v in finishDrag(v, w, h) }
    }

    private func finishDrag(_ v: DragGesture.Value, _ w: CGFloat, _ h: CGFloat) {
        defer { axis = nil; pullToClose = false }
        if scale > 1.01 && !pullToClose {
            let maxX = (scale - 1) * w / 2
            let maxY = (scale - 1) * h / 2
            let nx = min(max(pan.width + v.translation.width, -maxX), maxX)
            let ny = min(max(pan.height + v.translation.height, -maxY), maxY)
            panDrag = .zero
            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { pan = CGSize(width: nx, height: ny) }
            return
        }
        if pullToClose {
            if dragY > 110 || v.predictedEndTranslation.height > 320 {
                withAnimation(.easeOut(duration: 0.22)) { dragY = h }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { dismiss() }
            } else {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { dragY = 0 }
            }
            return
        }
        let predicted = v.predictedEndTranslation.width
        let next = (dragX < -w * 0.28 || predicted < -w * 0.45) && index < lib.assets.count - 1
        let prev = (dragX > w * 0.28 || predicted > w * 0.45) && index > 0
        if next || prev {
            withAnimation(.spring(response: 0.36, dampingFraction: 0.88)) { dragX = (next ? -1 : 1) * w }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) {
                    index += next ? 1 : -1
                    dragX = 0
                    scale = 1; pinch = 1; pan = .zero
                }
            }
        } else {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { dragX = 0 }
        }
    }
}

struct AssetPage: View {
    let asset: PHAsset

    var body: some View {
        if asset.mediaType == .video {
            VideoPage(asset: asset)
        } else {
            AssetImage(asset: asset, size: CGSize(width: 1600, height: 1600), fill: false)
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
