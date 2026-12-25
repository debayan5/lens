import SwiftUI

// A row that opens a small popup list; the selected option and its tick are drawn in the app's yellow
struct OptionRow<T: Hashable>: View {
    let title: String
    let options: [(label: String, value: T)]
    @Binding var selection: T
    @State private var open = false

    private var current: String { options.first { $0.value == selection }?.label ?? "" }

    var body: some View {
        Button { open = true } label: {
            HStack {
                Text(title).foregroundColor(.primary)
                Spacer()
                Text(current).foregroundColor(Theme.accent)
                Image(systemName: "chevron.up.chevron.down").font(.footnote).foregroundColor(.secondary)
            }
        }
        .sheet(isPresented: $open) {
            OptionSheet(title: title, options: options, selection: $selection)
                .presentationDetents([.height(CGFloat(min(options.count, 6)) * 52 + 90)])
        }
    }
}

struct OptionSheet<T: Hashable>: View {
    let title: String
    let options: [(label: String, value: T)]
    @Binding var selection: T
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            Text(title).font(.headline).padding(.top, 22).padding(.bottom, 12)
            ForEach(Array(options.enumerated()), id: \.offset) { _, o in
                let on = o.value == selection
                Button {
                    selection = o.value
                    dismiss()
                } label: {
                    HStack {
                        Text(o.label)
                            .fontWeight(on ? .semibold : .regular)
                            .foregroundColor(on ? Theme.accent : .primary)
                        Spacer()
                        if on { Image(systemName: "checkmark").fontWeight(.semibold).foregroundColor(Theme.accent) }
                    }
                    .padding(.horizontal, 24)
                    .frame(height: 52)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Divider().padding(.leading, 24)
            }
            Spacer(minLength: 0)
        }
        .preferredColorScheme(.dark)
    }
}

struct ChangelogView: View {
    private let entries = ChangelogStore.load()
    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    private let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""

    var body: some View {
        List {
            Section {
                HStack {
                    Text("Installed")
                    Spacer()
                    Text("\(version) (build \(build))").foregroundColor(Theme.accent)
                }
            }
            ForEach(entries) { e in
                Section {
                    ForEach(Array(e.changes.enumerated()), id: \.offset) { _, c in
                        Text(c).font(.subheadline)
                    }
                } header: {
                    HStack {
                        Text("v\(e.version)" + (e.version == version ? " (build \(build))" : ""))
                            .foregroundColor(e.version == version ? Theme.accent : .secondary)
                        if let d = e.date { Spacer(); Text(d) }
                    }
                    .textCase(nil)
                }
            }
        }
        .navigationTitle("Changelog")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct SettingsView: View {
    @ObservedObject var m: CameraModel
    @Environment(\.dismiss) private var dismiss

    private var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }
    private var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "" }

    var body: some View {
        NavigationStack {
            Form {
                Section("Camera") {
                    Toggle("Mirror front camera photos", isOn: $m.mirrorSelfie)
                    Toggle("Face and eye focus", isOn: $m.faceFocusOn)
                    Toggle("Low Light hint", isOn: $m.lowLightHintOn)
                    OptionRow(title: "Super zoom starts at",
                              options: [("3×", 3.0), ("5×", 5.0), ("8×", 8.0)], selection: $m.superZoomStart)
                }
                Section("Portrait blur") {
                    HStack {
                        Text("Low").font(.footnote)
                        Slider(value: $m.blurLevel, in: 0...1)
                        Text("High").font(.footnote)
                    }
                }
                Section("Photo data") {
                    Toggle("Save location in photos", isOn: $m.saveLocation)
                }
                Section("Burst with best shot") {
                    OptionRow(title: "Frames",
                              options: [("5", 5), ("10", 10), ("20", 20), ("30", 30)], selection: $m.burstFrames)
                }
                Section("Long exposure") {
                    OptionRow(title: "Frames",
                              options: [("12", 12), ("24", 24), ("48", 48)], selection: $m.longFrames)
                }
                Section("Tripod Low Light") {
                    OptionRow(title: "Frames",
                              options: [("16", 16), ("32", 32), ("64", 64), ("128", 128)], selection: $m.tripodFrames)
                    Toggle("Star trails", isOn: $m.starTrails)
                }
                Section("Video") {
                    OptionRow(title: "Frame rate",
                              options: [("30 fps", 30), ("60 fps", 60)], selection: $m.videoFPS)
                    OptionRow(title: "Stabilization",
                              options: [("Off", 0), ("Standard", 1), ("Cinematic", 2)], selection: $m.videoStab)
                    Toggle("Video enhancer", isOn: $m.videoEnhance)
                    if m.videoEnhance {
                        OptionRow(title: "Enhancer starts at",
                                  options: [("2×", 2.0), ("5×", 5.0), ("8×", 8.0), ("15×", 15.0)], selection: $m.enhanceStart)
                    }
                }
                Section("Feedback") {
                    Toggle("Shutter sounds", isOn: $m.soundsOn)
                    Toggle("Haptics", isOn: $m.hapticsOn)
                }
                Section("About") {
                    NavigationLink {
                        ChangelogView()
                    } label: {
                        HStack {
                            Text("Version")
                            Spacer()
                            Text("\(version) (build \(build))").foregroundColor(.secondary)
                        }
                    }
                }
                Section("Credits") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Lens, made by Debayan").font(.subheadline.weight(.semibold))
                        Text("AI upscaling: Real-ESRGAN by Xintao Wang and team (BSD 3-Clause), Core ML conversion by ddutchie.")
                            .font(.footnote).foregroundColor(.secondary)
                    }
                    .padding(.vertical, 2)
                }
            }
            .tint(Theme.accent)
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.foregroundColor(Theme.accent)
                }
            }
        }
        .tint(Theme.accent)
        .preferredColorScheme(.dark)
    }
}
