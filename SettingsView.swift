import SwiftUI

struct SettingsView: View {
    @ObservedObject var m: CameraModel
    @Environment(\.dismiss) private var dismiss

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Camera") {
                    Toggle("Mirror front camera photos", isOn: $m.mirrorSelfie)
                    Toggle("Face and eye focus", isOn: $m.faceFocusOn)
                    Toggle("Low Light hint", isOn: $m.lowLightHintOn)
                    Picker("Super zoom starts at", selection: $m.superZoomStart) {
                        Text("3×").tag(3.0)
                        Text("5×").tag(5.0)
                        Text("8×").tag(8.0)
                    }
                }
                Section {
                    HStack {
                        Text("Low").font(.footnote)
                        Slider(value: $m.blurLevel, in: 0...1)
                        Text("High").font(.footnote)
                    }
                } header: {
                    Text("Portrait blur")
                }
                Section("Photo data") {
                    Toggle("Save location in photos", isOn: $m.saveLocation)
                }
                Section {
                    Picker("Frames", selection: $m.burstFrames) {
                        Text("5").tag(5)
                        Text("10").tag(10)
                        Text("20").tag(20)
                        Text("30").tag(30)
                    }
                } header: {
                    Text("Burst with best shot")
                } footer: {
                    Text("Hold the shutter in Photo mode. Lens takes this many quick frames and keeps only the sharpest.")
                }
                Section {
                    Picker("Frames", selection: $m.longFrames) {
                        Text("12").tag(12)
                        Text("24").tag(24)
                        Text("48").tag(48)
                    }
                } header: {
                    Text("Long exposure")
                } footer: {
                    Text("LONG mode averages this many aligned frames for silky water and clouds. More frames means a longer effect and a longer wait. Tap the shutter again to stop early.")
                }
                Section {
                    Picker("Frames", selection: $m.tripodFrames) {
                        Text("16").tag(16)
                        Text("32").tag(32)
                        Text("64").tag(64)
                        Text("128").tag(128)
                    }
                    Toggle("Star trails", isOn: $m.starTrails)
                } header: {
                    Text("Tripod Low Light")
                } footer: {
                    Text("Used when the phone is completely still. More frames give a cleaner, brighter night photo but take longer, about 2 seconds per frame. Tap the shutter again to stop early. Star trails keeps the brightest value of every pixel, so stars draw streaks.")
                }
                Section {
                    Picker("Frame rate", selection: $m.videoFPS) {
                        Text("30 fps").tag(30)
                        Text("60 fps").tag(60)
                    }
                    Picker("Stabilization", selection: $m.videoStab) {
                        Text("Off").tag(0)
                        Text("Standard").tag(1)
                        Text("Cinematic").tag(2)
                    }
                    Toggle("Video enhancer", isOn: $m.videoEnhance)
                    if m.videoEnhance {
                        Picker("Enhancer starts at", selection: $m.enhanceStart) {
                            Text("2×").tag(2.0)
                            Text("5×").tag(5.0)
                            Text("8×").tag(8.0)
                            Text("15×").tag(15.0)
                        }
                    }
                } header: {
                    Text("Video")
                } footer: {
                    Text("Stronger stabilization crops the picture more. The viewfinder shows the same crop. The enhancer cleans noise and sharpens a video after you stop recording, only when you zoomed to the chosen level or more. It is not the AI model, which is too slow for video.")
                }
                Section("Feedback") {
                    Toggle("Shutter sounds", isOn: $m.soundsOn)
                    Toggle("Haptics", isOn: $m.hapticsOn)
                }
                Section("About") {
                    LabeledContent("Version", value: version)
                }
            }
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .preferredColorScheme(.dark)
    }
}
