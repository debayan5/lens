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
    @Published var checking = false                           // a manual check from Settings is running
    @Published var status = ""                                // result of the manual check
    @Published var downloaded: URL?                           // set once the IPA is saved

    static let shared = UpdateManager()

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

    func check(manual: Bool = false) {
        guard !downloading, let url = URL(string: Self.repoRaw + "/source.json") else { return }
        if manual { checking = true; status = "" }
        let req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        URLSession.shared.dataTask(with: req) { data, _, _ in
            func report(_ text: String) {
                guard manual else { return }
                DispatchQueue.main.async { self.checking = false; self.status = text }
            }
            guard let data = data,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let app = (obj["apps"] as? [[String: Any]])?.first,
                  let ver = app["version"] as? String,
                  let dl = app["downloadURL"] as? String, let dlURL = URL(string: dl) else {
                report("Couldn’t check. Try again.")
                return
            }
            guard Self.isNewer(ver, than: Self.installed) else {
                report("You’re up to date")
                return
            }
            // pressed "Later" for this version? stay quiet until the snooze runs out (a manual check always shows it)
            let d = UserDefaults.standard
            if !manual, d.string(forKey: "updateSnoozeVersion") == ver,
               let until = d.object(forKey: "updateSnoozeUntil") as? Date, Date() < until { return }
            var fallback: [String] = []
            for line in (app["versionDescription"] as? String ?? "").components(separatedBy: "\n") {
                if line.isEmpty { break }
                if line.hasPrefix("- ") { fallback.append(String(line.dropFirst(2))) }
            }
            self.loadNotes(for: ver, fallback: fallback) { notes in
                DispatchQueue.main.async {
                    self.checking = false
                    self.status = ""
                    self.info = UpdateInfo(version: ver, changes: notes, url: dlURL)
                    self.message = ""
                    self.progress = 0
                    self.downloaded = nil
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
        downloaded = nil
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
        downloaded = dest                                   // the popup now offers "Open in ESign"
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error = error else { return }
        if (error as NSError).code == NSURLErrorCancelled { return }
        downloading = false
        progress = 0
        message = "Download failed. Check your connection and try again."
    }

    // MARK: Hand off to ESign

    func openDownloaded() {
        if let f = downloaded { openIPA(f) }
    }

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

struct PressScale: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

struct UpdatePopup: View {
    @ObservedObject var u: UpdateManager
    @State private var shown = false

    private enum Stage { case idle, downloading, done, failed }
    private var stage: Stage {
        if u.downloaded != nil { return .done }
        if u.downloading { return .downloading }
        return u.message.isEmpty ? .idle : .failed
    }

    private var gold: LinearGradient {
        LinearGradient(colors: [Color(red: 1.0, green: 0.86, blue: 0.25), Color(red: 1.0, green: 0.72, blue: 0.0)],
                       startPoint: .top, endPoint: .bottom)
    }

    private func primary(_ title: String, _ icon: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let icon = icon { Image(systemName: icon).font(.system(size: 16, weight: .semibold)) }
                Text(title).font(.system(size: 17, weight: .semibold))
            }
            .foregroundColor(.black)
            .frame(maxWidth: .infinity)
            .frame(height: 52)
            .background(Capsule().fill(gold))
            .shadow(color: Theme.accent.opacity(0.35), radius: 12, y: 5)
        }
        .buttonStyle(PressScale())
    }

    private func secondary(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 16, weight: .medium))
                .foregroundColor(.white.opacity(0.6))
                .frame(maxWidth: .infinity)
                .frame(height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScale())
    }

    private var header: some View {
        VStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous).fill(gold)
                Image(systemName: stage == .done ? "checkmark" : "camera.aperture")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundColor(.black)
            }
            .frame(width: 64, height: 64)
            .shadow(color: Theme.accent.opacity(0.4), radius: 16, y: 6)
            Text(stage == .done ? "Ready to install" : "Update Available")
                .font(.system(size: 22, weight: .bold))
            if let info = u.info {
                HStack(spacing: 6) {
                    Text(info.version)
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundColor(Theme.accent)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Capsule().fill(Theme.accent.opacity(0.15)))
                    Text("you have \(UpdateManager.installed)")
                        .font(.system(size: 13)).foregroundColor(.white.opacity(0.5))
                }
            }
        }
    }

    private func notes(_ info: UpdateInfo) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("WHAT’S NEW")
                .font(.system(size: 11, weight: .semibold)).kerning(0.8)
                .foregroundColor(.white.opacity(0.45))
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(info.changes.enumerated()), id: \.offset) { _, c in
                        HStack(alignment: .top, spacing: 10) {
                            Circle().fill(Theme.accent).frame(width: 5, height: 5).padding(.top, 7)
                            Text(c)
                                .font(.system(size: 14))
                                .foregroundColor(.white.opacity(0.88))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .frame(maxHeight: 170)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.white.opacity(0.06)))
    }

    private var progressArea: some View {
        VStack(spacing: 8) {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.12))
                    Capsule().fill(gold)
                        .frame(width: max(8, g.size.width * CGFloat(u.progress)))
                        .animation(.linear(duration: 0.2), value: u.progress)
                }
            }
            .frame(height: 8)
            HStack {
                Text("Downloading").font(.system(size: 13)).foregroundColor(.white.opacity(0.55))
                Spacer()
                Text("\(Int(u.progress * 100))%")
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .foregroundColor(.white)
            }
        }
    }

    var body: some View {
        if let info = u.info {
            ZStack {
                Color.black.opacity(0.5).ignoresSafeArea()
                VStack(spacing: 18) {
                    header
                    if stage != .done { notes(info) }
                    switch stage {
                    case .idle:
                        VStack(spacing: 4) {
                            primary("Update Now", "arrow.down.circle.fill") { u.startDownload() }
                            secondary("Later") { u.later() }
                        }
                    case .downloading:
                        VStack(spacing: 6) {
                            progressArea
                            secondary("Cancel") { u.cancel() }
                        }
                    case .done:
                        VStack(spacing: 4) {
                            Text("Tap below, then choose your sideloader from the list.")
                                .font(.system(size: 14)).foregroundColor(.white.opacity(0.6))
                                .multilineTextAlignment(.center).padding(.bottom, 10)
                            primary("Open in Sideloader", "square.and.arrow.up") { u.openDownloaded() }
                            secondary("Close") { u.showing = false }
                        }
                    case .failed:
                        VStack(spacing: 4) {
                            Text(u.message)
                                .font(.system(size: 13)).foregroundColor(Color(red: 1, green: 0.45, blue: 0.4))
                                .multilineTextAlignment(.center).padding(.bottom, 6)
                            primary("Try Again", "arrow.clockwise") { u.startDownload() }
                            secondary("Later") { u.later() }
                        }
                    }
                }
                .foregroundColor(.white)
                .padding(24)
                .frame(maxWidth: 380)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 32, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 32, style: .continuous).stroke(Color.white.opacity(0.12), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.45), radius: 30, y: 12)
                .padding(.horizontal, 24)
                .scaleEffect(shown ? 1 : 0.92)
                .opacity(shown ? 1 : 0)
                .animation(.spring(response: 0.4, dampingFraction: 0.85), value: stage)
            }
            .onAppear { withAnimation(.spring(response: 0.45, dampingFraction: 0.82)) { shown = true } }
        }
    }
}
