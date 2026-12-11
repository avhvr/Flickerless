//
//  ContentView.swift
//  Flickerless
//

import SwiftUI
import Combine
import AVFoundation
import AppKit

struct ContentView: View {
    @ObservedObject var enforcer: Enforcer
    @ObservedObject var grabber: FrameGrabber
    @ObservedObject var ui: ViewState

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            Divider()
            settings
            Divider()
            previewSection
            Divider()
            logSection
        }
        .padding(18)
        .frame(width: 520)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { _ in
            ui.showPreview = false
        }
        .onChange(of: enforcer.selectedID) { _ in
            if ui.showPreview { grabber.start(deviceID: enforcer.selectedID) }
        }
    }

    // MARK: Header / status

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 4) {
                Text("Flickerless").font(.title2).bold()
                statusLine
            }
        }
    }

    @ViewBuilder
    private var statusLine: some View {
        if let problem = enforcer.problem {
            Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundColor(.orange)
        } else if let raw = enforcer.reportedRaw {
            if raw == enforcer.target.rawValue {
                Label("\(enforcer.connectedName ?? "Camera") is at \(PowerLine.label(for: raw))",
                      systemImage: "checkmark.circle.fill").foregroundColor(.green)
            } else {
                Label("Camera reports \(PowerLine.label(for: raw)), fixing…",
                      systemImage: "arrow.triangle.2.circlepath").foregroundColor(.orange)
            }
        } else {
            Label("Looking for the camera…", systemImage: "camera").foregroundColor(.secondary)
        }
    }

    // MARK: Settings

    private var settings: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Camera").frame(width: 90, alignment: .leading)
                Picker("", selection: $enforcer.selectedID) {
                    if enforcer.cameras.isEmpty { Text("No USB camera found").tag("") }
                    ForEach(enforcer.cameras) { Text($0.name).tag($0.id) }
                }
                .labelsHidden()
                Button {
                    enforcer.refreshCameras()
                    enforcer.connect(reason: "manual refresh")
                } label: { Image(systemName: "arrow.clockwise") }
                .help("Look for cameras again")
            }
            HStack {
                Text("Anti-flicker").frame(width: 90, alignment: .leading)
                Picker("", selection: $enforcer.target) {
                    ForEach(PowerLine.allCases.filter { $0.rawValue >= (enforcer.supportedMin ?? 0) && $0.rawValue <= (enforcer.supportedMax ?? 3) }) {
                        Text($0.label).tag($0)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
            }
            Text("Use 50 Hz where mains power is 50 Hz (India, Europe, most of Asia and Africa).")
                .font(.caption).foregroundColor(.secondary)

            Toggle("Keep this setting (put it back whenever the camera resets)", isOn: $enforcer.enforce)
            if enforcer.enforce {
                HStack {
                    Text("Check every").padding(.leading, 20)
                    Picker("", selection: $enforcer.interval) {
                        Text("1 s").tag(1.0)
                        Text("3 s").tag(3.0)
                        Text("10 s").tag(10.0)
                        Text("30 s").tag(30.0)
                    }
                    .labelsHidden()
                    .frame(width: 80)
                    Text("plus right after wake, replug or another app opening the camera")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            Toggle("Start at login", isOn: Binding(get: { enforcer.launchAtLogin },
                                                   set: { enforcer.setLaunchAtLogin($0) }))
            if enforcer.resetCount > 0, let last = enforcer.lastReset {
                Text("The camera lost the setting \(enforcer.resetCount) time\(enforcer.resetCount == 1 ? "" : "s") and it was put back (last at \(last.formatted(date: .omitted, time: .standard))).")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
    }

    // MARK: Preview & test

    private var previewSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Show camera preview", isOn: $ui.showPreview)
                .onChange(of: ui.showPreview) { on in
                    if on { grabber.start(deviceID: enforcer.selectedID) } else { grabber.stop() }
                }
            if ui.showPreview {
                PreviewView(session: grabber.session, mirrored: ui.mirror)
                    .frame(height: 270)
                    .background(Color.black)
                    .cornerRadius(8)
                Toggle("Mirror preview (like Photo Booth)", isOn: $ui.mirror)
                Text("Only changes this preview. Snapshots and what others see on calls are not affected.")
                    .font(.caption).foregroundColor(.secondary)
                if let error = grabber.lastError {
                    Text(error).font(.caption).foregroundColor(.red)
                }
                HStack {
                    Button("Take snapshot") { snapshot() }
                        .disabled(!grabber.running || ui.busy)
                    Button("Compare 60 Hz vs 50 Hz") { abTest() }
                        .disabled(!grabber.running || ui.busy || enforcer.problem != nil)
                        .help("Switches the camera to 60 Hz, then 50 Hz, measures the flicker and saves a photo of each")
                    Spacer()
                    Button("Open snapshots") {
                        try? FileManager.default.createDirectory(at: FrameGrabber.snapshotFolder,
                                                                 withIntermediateDirectories: true)
                        NSWorkspace.shared.open(FrameGrabber.snapshotFolder)
                    }
                }
                if ui.busy { ProgressView().controlSize(.small) }
                if let result = ui.result {
                    Text(result).font(.callout).textSelection(.enabled)
                }
            }
        }
    }

    private func snapshot() {
        let label = PowerLine.label(for: enforcer.reportedRaw ?? -1).replacingOccurrences(of: " ", with: "")
        if let url = grabber.snapshot(label: label) {
            ui.result = "Saved \(url.lastPathComponent)"
            enforcer.log("Snapshot saved: \(url.path)")
        } else {
            ui.result = "No frame yet – wait a second and try again"
        }
    }

    private func abTest() {
        ui.busy = true
        ui.result = nil
        enforcer.paused = true
        enforcer.log("Comparison started")
        var scores: [PowerLine: Double] = [:]

        func finish(_ message: String) {
            enforcer.paused = false
            enforcer.check(reason: "comparison finished", countAsReset: false)
            ui.busy = false
            ui.result = message
            enforcer.log(message)
        }

        func measure(_ value: PowerLine, then next: @escaping () -> Void) {
            guard enforcer.writeTemporarily(value) else {
                finish("Could not switch the camera to \(value.label)")
                return
            }
            // Let auto-exposure settle on the new setting before measuring.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                grabber.measureFlicker { score in
                    scores[value] = score
                    let url = grabber.snapshot(label: "test-" + value.label.replacingOccurrences(of: " ", with: ""))
                    enforcer.log(String(format: "%@: flicker score %.2f%@", value.label, score ?? -1,
                                        url.map { " – saved \($0.lastPathComponent)" } ?? ""))
                    next()
                }
            }
        }

        measure(.hz60) {
            measure(.hz50) {
                guard let s60 = scores[.hz60], let s50 = scores[.hz50] else {
                    finish("Could not measure – is the preview running?")
                    return
                }
                let verdict: String
                if s50 < s60 * 0.7 {
                    verdict = "50 Hz clearly reduces the flicker."
                } else if s60 < s50 * 0.7 {
                    verdict = "60 Hz flickers less here – your lights may run on 60 Hz."
                } else {
                    verdict = "No clear difference – flicker may be low with these lights."
                }
                finish(String(format: "Flicker score  60 Hz: %.2f   50 Hz: %.2f  (lower is better). %@ Photos are in the snapshots folder.",
                              s60, s50, verdict))
            }
        }
    }

    // MARK: Log

    private var logSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Activity").font(.headline)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(enforcer.logLines.enumerated()), id: \.offset) { index, line in
                            Text(line)
                                .font(.system(size: 11, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(index)
                        }
                    }
                    .textSelection(.enabled)
                }
                .frame(height: 140)
                .background(Color(NSColor.textBackgroundColor))
                .cornerRadius(6)
                .onChange(of: enforcer.logLines.count) { count in
                    proxy.scrollTo(count - 1, anchor: .bottom)
                }
            }
        }
    }
}

/// UI state kept in an object instead of @State, so the app builds with the
/// Command Line Tools alone (SwiftUI's @State macro needs Xcode's plugin).
final class ViewState: ObservableObject {
    @Published var showPreview = false
    @Published var busy = false
    @Published var result: String?
    @Published var mirror: Bool = UserDefaults.standard.object(forKey: "mirrorPreview") as? Bool ?? true {
        didSet { UserDefaults.standard.set(mirror, forKey: "mirrorPreview") }
    }
}

struct PreviewView: NSViewRepresentable {
    let session: AVCaptureSession
    let mirrored: Bool

    func makeNSView(context: Context) -> PreviewNSView {
        PreviewNSView(session: session)
    }

    func updateNSView(_ view: PreviewNSView, context: Context) {
        view.mirrored = mirrored
    }
}

/// Hosts the preview layer as a sublayer, so the mirror transform is not reset by AppKit.
final class PreviewNSView: NSView {
    private let previewLayer: AVCaptureVideoPreviewLayer
    var mirrored = false { didSet { applyMirror() } }

    init(session: AVCaptureSession) {
        previewLayer = AVCaptureVideoPreviewLayer(session: session)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        previewLayer.videoGravity = .resizeAspect
        layer?.addSublayer(previewLayer)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // frame is undefined on a transformed layer, so set bounds and position instead
        previewLayer.bounds = CGRect(origin: .zero, size: bounds.size)
        previewLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        applyMirror()
        CATransaction.commit()
    }

    private func applyMirror() {
        previewLayer.setAffineTransform(mirrored ? CGAffineTransform(scaleX: -1, y: 1) : .identity)
    }
}
