import UIKit
import SwiftUI
import Photos
import VisionKit
import CoreLocation

// Haptics that respect the Settings switch
enum Haptic {
    static var on: Bool { UserDefaults.standard.object(forKey: "hapticsOn") as? Bool ?? true }
    static func impact(_ s: UIImpactFeedbackGenerator.FeedbackStyle) { if on { UIImpactFeedbackGenerator(style: s).impactOccurred() } }
    static func select() { if on { UISelectionFeedbackGenerator().selectionChanged() } }
}

// Saving photos and videos into a "Lens" album, so the in-app gallery can show them
enum LensSave {
    static let albumTitle = "Lens"

    static func album() -> PHAssetCollection? {
        let o = PHFetchOptions()
        o.predicate = NSPredicate(format: "title = %@", albumTitle)
        return PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: o).firstObject
    }

    static func asset(_ add: @escaping (PHAssetCreationRequest) -> Void, done: @escaping (Bool) -> Void) {
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { st in
            guard st == .authorized || st == .limited else { done(false); return }
            PHPhotoLibrary.shared().performChanges({
                let req = PHAssetCreationRequest.forAsset()
                add(req)
                guard let ph = req.placeholderForCreatedAsset else { return }
                if let a = album(), let cr = PHAssetCollectionChangeRequest(for: a) {
                    cr.addAssets([ph] as NSArray)
                } else {
                    PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: albumTitle)
                        .addAssets([ph] as NSArray)
                }
            }) { ok, _ in done(ok) }
        }
    }
}

func presentShare(_ items: [Any]) {
    guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
          var top = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController else { return }
    while let p = top.presentedViewController { top = p }
    top.present(UIActivityViewController(activityItems: items, applicationActivities: nil), animated: true)
}

// Location for photos (only when the Settings switch is on)
final class LocationProvider: NSObject, CLLocationManagerDelegate {
    static let shared = LocationProvider()
    private let mgr = CLLocationManager()
    private var last: CLLocation?

    override init() {
        super.init()
        mgr.delegate = self
        mgr.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    var recent: CLLocation? {
        if let l = last, Date().timeIntervalSince(l.timestamp) < 600 { return l }
        return nil
    }

    func request() {
        mgr.requestWhenInUseAuthorization()
        refresh()
    }

    func refresh() {
        let s = mgr.authorizationStatus
        if s == .authorizedWhenInUse || s == .authorizedAlways { mgr.requestLocation() }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) { last = locations.last }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) { refresh() }

    static func gps(_ l: CLLocation) -> [String: Any] {
        let f = DateFormatter()
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy:MM:dd"
        let t = DateFormatter()
        t.timeZone = TimeZone(identifier: "UTC")
        t.dateFormat = "HH:mm:ss"
        return [
            kCGImagePropertyGPSLatitude as String: abs(l.coordinate.latitude),
            kCGImagePropertyGPSLatitudeRef as String: l.coordinate.latitude >= 0 ? "N" : "S",
            kCGImagePropertyGPSLongitude as String: abs(l.coordinate.longitude),
            kCGImagePropertyGPSLongitudeRef as String: l.coordinate.longitude >= 0 ? "E" : "W",
            kCGImagePropertyGPSAltitude as String: abs(l.altitude),
            kCGImagePropertyGPSAltitudeRef as String: l.altitude >= 0 ? 0 : 1,
            kCGImagePropertyGPSDateStamp as String: f.string(from: l.timestamp),
            kCGImagePropertyGPSTimeStamp as String: t.string(from: l.timestamp),
        ]
    }
}

// The app's yellow, used by Settings and the new views
enum Theme {
    static let accent = Color(red: 1.0, green: 0.8, blue: 0.0)
}

struct ChangelogEntry: Identifiable {
    let id: String
    let version: String
    let date: String?
    let changes: [String]
}

// Reads the changelog.json that is bundled inside the app
enum ChangelogStore {
    static func load() -> [ChangelogEntry] {
        guard let url = Bundle.main.url(forResource: "changelog", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let versions = obj["versions"] as? [[String: Any]] else { return [] }
        return versions.compactMap { v in
            guard let ver = v["version"] as? String else { return nil }
            return ChangelogEntry(id: ver, version: ver, date: v["date"] as? String,
                                  changes: v["changes"] as? [String] ?? [])
        }
    }
}

// Apple's document scanner (edge detection, perspective fix, multi-page)
struct DocumentScanner: UIViewControllerRepresentable {
    var onDone: ([UIImage]) -> Void

    func makeCoordinator() -> Coord { Coord(onDone) }

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let v = VNDocumentCameraViewController()
        v.delegate = context.coordinator
        return v
    }

    func updateUIViewController(_ v: VNDocumentCameraViewController, context: Context) {}

    final class Coord: NSObject, VNDocumentCameraViewControllerDelegate {
        let onDone: ([UIImage]) -> Void
        init(_ d: @escaping ([UIImage]) -> Void) { onDone = d }
        func documentCameraViewController(_ c: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            onDone((0..<scan.pageCount).map { scan.imageOfPage(at: $0) })
        }
        func documentCameraViewControllerDidCancel(_ c: VNDocumentCameraViewController) { onDone([]) }
        func documentCameraViewController(_ c: VNDocumentCameraViewController, didFailWithError error: Error) { onDone([]) }
    }
}

func makePDF(_ images: [UIImage]) -> URL? {
    guard let first = images.first else { return nil }
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("Lens-scan-\(Int(Date().timeIntervalSince1970)).pdf")
    let r = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: first.size))
    do {
        try r.writePDF(to: url) { ctx in
            for i in images {
                ctx.beginPage(withBounds: CGRect(origin: .zero, size: i.size), pageInfo: [:])
                i.draw(at: .zero)
            }
        }
        return url
    } catch { return nil }
}
