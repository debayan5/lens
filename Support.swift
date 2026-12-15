import UIKit
import Photos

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
