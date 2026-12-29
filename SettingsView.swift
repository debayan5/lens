import SwiftUI

// A row that opens a small popup anchored to the row; the selected option and its tick are drawn in the app's yellow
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
        .popover(isPresented: $open) {
            OptionList(options: options, selection: $selection) { open = false }
                .modifier(CompactPopover())
        }
    }
}

struct OptionList<T: Hashable>: View {
    let options: [(label: String, value: T)]
    @Binding var selection: T
    var onPick: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(options.enumerated()), id: \.offset) { i, o in
                let on = o.value == selection
                Button {
                    selection = o.value
                    Haptic.select()
                    onPick()
                } label: {
                    HStack(spacing: 16) {
                        Text(o.label)
                            .fontWeight(on ? .semibold : .regular)
                            .foregroundColor(on ? Theme.accent : .primary)
                        Spacer(minLength: 24)
                        if on {
                            Image(systemName: "checkmark").font(.subheadline.weight(.bold)).foregroundColor(Theme.accent)
                        }
                    }
                    .padding(.horizontal, 18)
                    .frame(height: 46)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if i < options.count - 1 { Divider() }
            }
        }
        .frame(minWidth: 190)
        .padding(.vertical, 4)
        .preferredColorScheme(.dark)
    }
}

// On iPhone a popover normally becomes a bottom sheet; this keeps it as a small bubble next to the row
struct CompactPopover: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 16.4, *) {
            content.presentationCompactAdaptation(.popover)
        } else {
            content
        }
    }
}

// A glossy pill switch: yellow gradient with a soft glow when on
struct PremiumToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label
            Spacer()
            ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                Capsule()
                    .fill(configuration.isOn
                          ? LinearGradient(colors: [Theme.accent, Color(red: 1.0, green: 0.62, blue: 0.0)], startPoint: .leading, endPoint: .trailing)
                          : LinearGradient(colors: [Color.white.opacity(0.16), Color.white.opacity(0.08)], startPoint: .top, endPoint: .bottom))
                    .overlay(Capsule().stroke(Color.white.opacity(configuration.isOn ? 0.35 : 0.14), lineWidth: 1))
                    .shadow(color: Theme.accent.opacity(configuration.isOn ? 0.55 : 0), radius: 9, y: 1)
                    .frame(width: 56, height: 33)
                Circle()
                    .fill(LinearGradient(colors: [Color.white, Color(white: 0.9)], startPoint: .top, endPoint: .bottom))
                    .overlay(
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .heavy))
                            .foregroundColor(Color(red: 0.85, green: 0.5, blue: 0.0))
                            .opacity(configuration.isOn ? 1 : 0)
                    )
                    .frame(width: 27, height: 27)
                    .shadow(color: .black.opacity(0.35), radius: 3, y: 1.5)
                    .padding(3)
            }
            .animation(.spring(response: 0.32, dampingFraction: 0.72), value: configuration.isOn)
            .onTapGesture {
                Haptic.select()
                configuration.isOn.toggle()
            }
        }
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
    @ObservedObject private var updater = UpdateManager.shared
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
                Section("Viewfinder aids") {
                    Toggle("Grid lines", isOn: $m.gridOn)
                    Toggle("Level", isOn: $m.levelOn)
                    Toggle("Histogram", isOn: $m.histOn)
                    Toggle("Focus peaking", isOn: $m.peakOn)
                    Toggle("Zebra for blown highlights", isOn: $m.zebraOn)
                }
                Section("Zoom Lock") {
                    OptionRow(title: "Zoom Lock",
                              options: [("Off", 0), ("Standard", 1), ("Strong", 2)], selection: $m.zoomLockLevel)
                    OptionRow(title: "Starts at",
                              options: [("5×", 5.0), ("8×", 8.0), ("10×", 10.0)], selection: $m.zoomLockFrom)
                    Toggle("Lock when held steady", isOn: $m.zoomLockAuto)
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
                Section("Astro photography") {
                    OptionRow(title: "Frames",
                              options: [("16", 16), ("32", 32), ("64", 64), ("128", 128)], selection: $m.tripodFrames)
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
                    Button {
                        updater.check(manual: true)
                    } label: {
                        HStack {
                            Text("Check for updates")
                            Spacer()
                            if updater.checking {
                                ProgressView()
                            } else if !updater.status.isEmpty {
                                Text(updater.status).font(.footnote).foregroundColor(.secondary)
                            }
                        }
                    }
                    .disabled(updater.checking)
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
            .toggleStyle(PremiumToggleStyle())
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.foregroundColor(Theme.accent)
                }
            }
        }
        .tint(Theme.accent)
        .preferredColorScheme(.dark)
        .onAppear { updater.status = "" }
        .onChange(of: updater.showing) { showing in
            if showing { dismiss() }            // a manual check found an update: show its popup on the home screen
        }
    }
}
