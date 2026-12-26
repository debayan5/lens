import SwiftUI
import UIKit

struct UpdateInfo: Identifiable {
    let id = UUID()
    let version: String
    let changes: [String]
    let url: URL
}

// In-app updates: look for a newer build in the GitHub repo, download the IPA, then hand it to ESign
final class UpdateManager: NSObject, ObservableObject, URLSessionDownloadDelegate {
    static let repoRaw = "https://raw.githubusercontent.com/debayan5/lens/main"

    @Published var info: UpdateInfo?
    @Published var showing = false
    @Published var downloading = false
    @Published var progress: Double = 0
    @Published var message = ""

    private var session: URLSession?
    private var opener: UIDocumentInteractionController?     // must stay alive while the menu is shown

    static var installed: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }
        let y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0
            let q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    // At startup: remove old downloaded IPAs and leftover recordings from the temporary folder to free storage
    func cleanTemp() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: fm.temporaryDirectory, includingPropertiesForKeys: nil) else { return }
        for f in files {
            let n = f.lastPathComponent.lowercased()
            if n.hasSuffix(".ipa") || (n.hasPrefix("lens-") && (n.hasSuffix(".mov") || n.hasSuffix(".pdf"))) {
                try? fm.removeItem(at: f)
            }
        }
    }

    // MARK: Check

    func check() {
        guard let url = URL(string: Self.repoRaw + "/source.json") else { return }
        let req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        URLSession.shared.dataTask(with: req) { data, _, _ in
            guard let data = data,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let app = (obj["apps"] as? [[String: Any]])?.first,
                  let ver = app["version"] as? String,
                  let dl = app["downloadURL"] as? String, let dlURL = URL(string: dl),
                  Self.isNewer(ver, than: Self.installed) else { return }
            // pressed "Later" for this version? stay quiet until the snooze runs out
            let d = UserDefaults.standard
            if d.string(forKey: "updateSnoozeVersion") == ver,
               let until = d.object(forKey: "updateSnoozeUntil") as? Date, Date() < until { return }
            var fallback: [String] = []
            for line in (app["versionDescription"] as? String ?? "").components(separatedBy: "\n") {
                if line.isEmpty { break }
                if line.hasPrefix("- ") { fallback.append(String(line.dropFirst(2))) }
            }
            self.loadNotes(for: ver, fallback: fallback) { notes in
                DispatchQueue.main.async {
                    self.info = UpdateInfo(version: ver, changes: notes, url: dlURL)
                    self.message = ""
                    self.progress = 0
                    self.showing = true
                }
            }
        }.resume()
    }

    private func loadNotes(for ver: String, fallback: [String], done: @escaping ([String]) -> Void) {
        guard let url = URL(string: Self.repoRaw + "/changelog.json") else { done(fallback); return }
        let req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        URLSession.shared.dataTask(with: req) { data, _, _ in
            if let data = data,
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let vs = obj["versions"] as? [[String: Any]],
               let e = vs.first(where: { ($0["version"] as? String) == ver }),
               let c = e["changes"] as? [String], !c.isEmpty {
                done(c)
            } else {
                done(fallback)
            }
        }.resume()
    }

    // "Later": ask again tomorrow
    func later() {
        let d = UserDefaults.standard
        d.set(info?.version, forKey: "updateSnoozeVersion")
        d.set(Date().addingTimeInterval(24 * 3600), forKey: "updateSnoozeUntil")
        showing = false
    }

    // MARK: Download

    func startDownload() {
        guard let info = info, !downloading else { return }
        downloading = true
        progress = 0
        message = ""
        let s = URLSession(configuration: .default, delegate: self, delegateQueue: OperationQueue.main)
        session = s
        s.downloadTask(with: info.url).resume()
    }

    func cancel() {
        session?.invalidateAndCancel()
        session = nil
        downloading = false
        progress = 0
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesExpectedToWrite > 0 { progress = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("Lens-\(info?.version ?? "update").ipa")
        try? FileManager.default.removeItem(at: dest)
        do {
            try FileManager.default.moveItem(at: location, to: dest)     // temporary folder: iOS can reclaim it
        } catch {
            downloading = false
            message = "Could not save the download."
            return
        }
        progress = 1
        downloading = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            self.showing = false
            self.openIPA(dest)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error = error else { return }
        if (error as NSError).code == NSURLErrorCancelled { return }
        downloading = false
        message = "Download failed. Check your connection and try again."
    }

    // MARK: Hand off to ESign

    // Shows iOS's clean "Open in ..." menu. If no app accepts the file, falls back to the normal share sheet.
    func openIPA(_ file: URL) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              var top = (scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first)?.rootViewController else {
            presentShare([file])
            return
        }
        while let p = top.presentedViewController { top = p }
        let rect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.maxY - 2, width: 2, height: 2)
        for uti in ["com.debayan.lens.ipa", "com.apple.itunes.ipa"] {
            let c = UIDocumentInteractionController(url: file)
            c.uti = uti
            opener = c
            if c.presentOpenInMenu(from: rect, in: top.view, animated: true) { return }
        }
        opener = nil
        presentShare([file])
    }
}

struct UpdatePopup: View {
    @ObservedObject var u: UpdateManager

    var body: some View {
        if let info = u.info {
            ZStack {
                Color.black.opacity(0.6).ignoresSafeArea()
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 10) {
                        Image(systemName: "arrow.down.circle.fill").font(.title2).foregroundColor(Theme.accent)
                        Text("Update available").font(.title3.bold())
                    }
                    HStack {
                        Text("Lens \(info.version)").font(.headline).foregroundColor(Theme.accent)
                        Spacer()
                        Text("You have \(UpdateManager.installed)").font(.footnote).foregroundColor(.white.opacity(0.55))
                    }
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(Array(info.changes.enumerated()), id: \.offset) { _, c in
                                HStack(alignment: .top, spacing: 8) {
                                    Text("•").foregroundColor(Theme.accent)
                                    Text(c).font(.system(size: 14)).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                    .frame(maxHeight: 220)

                    if u.downloading || u.progress > 0 {
                        VStack(alignment: .leading, spacing: 6) {
                            ProgressView(value: u.progress).tint(Theme.accent)
                            Text("\(Int(u.progress * 100))%").font(.footnote.monospacedDigit()).foregroundColor(.white.opacity(0.7))
                        }
                    }
                    if !u.message.isEmpty {
                        Text(u.message).font(.footnote).foregroundColor(.red)
                    }
                    HStack(spacing: 12) {
                        Button { u.downloading ? u.cancel() : u.later() } label: {
                            Text(u.downloading ? "Cancel" : "Later")
                                .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 12)
                                .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.12)))
                        }
                        Button { u.startDownload() } label: {
                            Text(u.downloading ? "Downloading…" : (u.message.isEmpty ? "Update now" : "Try again"))
                                .font(.headline).foregroundColor(.black).frame(maxWidth: .infinity).padding(.vertical, 12)
                                .background(RoundedRectangle(cornerRadius: 12).fill(Theme.accent.opacity(u.downloading ? 0.5 : 1)))
                        }
                        .disabled(u.downloading)
                    }
                }
                .foregroundColor(.white)
                .padding(20)
                .background(RoundedRectangle(cornerRadius: 22).fill(Color(white: 0.12)))
                .overlay(RoundedRectangle(cornerRadius: 22).stroke(Color.white.opacity(0.1)))
                .padding(.horizontal, 28)
            }
        }
    }
}
