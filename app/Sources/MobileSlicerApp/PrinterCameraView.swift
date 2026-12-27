#if os(iOS)
import AVFoundation
import EngineClient
import PrinterKit
import SwiftUI

/// Receives and shows the live picture. Runs only while someone is looking.
@Observable @MainActor
final class PrinterCameraPlayer {
    enum Phase: Equatable { case connecting, playing, failed(String) }

    private(set) var phase = Phase.connecting
    private(set) var picture: UIImage?
    private(set) var orientation = PrinterCameraOrientation()
    private(set) var aspect: CGFloat = 16 / 9
    @ObservationIgnored let layer = AVSampleBufferDisplayLayer()
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var format: CMVideoFormatDescription?
    @ObservationIgnored private var sets: [[UInt8]] = []
    @ObservationIgnored private var needsComplete = false

    func start(_ store: PrinterSyncStore) {
        guard task == nil else { return }
        phase = .connecting
        task = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let (frames, orientation) = try await store.camera()
                    self?.orientation = orientation
                    for try await frame in frames { self?.show(frame) }
                    throw PrinterConnectionError.unreachable
                } catch {
                    guard !Task.isCancelled, let self else { return }
                    guard self.phase == .playing else {
                        self.phase = .failed(error.localizedDescription)
                        self.task = nil
                        return
                    }
                    // It worked before, so the network was probably just away for a moment.
                    self.phase = .connecting
                    try? await Task.sleep(for: .seconds(2))
                }
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        picture = nil
        sets = []
        layer.sampleBufferRenderer.flush(removingDisplayedImage: true)
        phase = .connecting
    }

    private func show(_ frame: PrinterCameraFrame) {
        guard task != nil else { return }
        switch frame {
        case .jpeg(let data):
            guard let image = UIImage(data: data), image.size.height > 0 else { return }
            let side: UIImage.Orientation = switch (orientation.degrees % 360 + 360) % 360 {
            case 90: .right
            case 180: .down
            case 270: .left
            default: .up
            }
            let turned = image.cgImage.map { UIImage(cgImage: $0, scale: 1, orientation: side) } ?? image
            picture = turned
            setAspect(turned.size.width / turned.size.height)
        case .h264(let video):
            guard let sample = sample(video) else { return }
            let renderer = layer.sampleBufferRenderer
            if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
                renderer.flush()
                needsComplete = true
            }
            guard video.isComplete || !needsComplete else { return }
            needsComplete = false
            renderer.enqueue(sample)
        }
        if phase != .playing { phase = .playing }
    }

    private func setAspect(_ value: CGFloat) {
        if abs(aspect - value) > 0.01, value > 0 { aspect = value }
    }

    private func sample(_ frame: H264Frame) -> CMSampleBuffer? {
        if sets != [frame.sequenceSet, frame.pictureSet] {
            format = nil
            _ = frame.sequenceSet.withUnsafeBufferPointer { sequence in
                frame.pictureSet.withUnsafeBufferPointer { picture in
                    guard let first = sequence.baseAddress, let second = picture.baseAddress else { return OSStatus(-1) }
                    return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                        allocator: nil, parameterSetCount: 2, parameterSetPointers: [first, second],
                        parameterSetSizes: [sequence.count, picture.count], nalUnitHeaderLength: 4, formatDescriptionOut: &format)
                }
            }
            guard let format else { return nil }
            sets = [frame.sequenceSet, frame.pictureSet]
            let size = CMVideoFormatDescriptionGetDimensions(format)
            if size.height > 0 { setAspect(CGFloat(size.width) / CGFloat(size.height)) }
        }
        var bytes: [UInt8] = []
        for unit in frame.units {
            withUnsafeBytes(of: UInt32(unit.count).bigEndian) { bytes += $0 }
            bytes += unit
        }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes.count, blockAllocator: nil,
                                                 customBlockSource: nil, offsetToData: 0, dataLength: bytes.count,
                                                 flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr,
              let block, CMBlockBufferReplaceDataBytes(with: bytes, blockBuffer: block, offsetIntoDestination: 0,
                                                       dataLength: bytes.count) == noErr else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        var size = bytes.count
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1,
                                        sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1,
                                        sampleSizeArray: &size, sampleBufferOut: &sample) == noErr, let sample else { return nil }
        // Live means: show it as soon as it is here.
        if let list = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true), CFArrayGetCount(list) > 0 {
            let entry = unsafeBitCast(CFArrayGetValueAtIndex(list, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(entry, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sample
    }
}

private struct VideoLayer: UIViewRepresentable {
    final class Host: UIView {
        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.sublayers?.forEach { $0.frame = bounds }
            CATransaction.commit()
        }
    }

    let layer: AVSampleBufferDisplayLayer

    func makeUIView(context: Context) -> Host {
        let view = Host()
        view.isUserInteractionEnabled = false
        layer.videoGravity = .resizeAspect
        view.layer.addSublayer(layer)
        return view
    }
    func updateUIView(_ view: Host, context: Context) { view.setNeedsLayout() }
}

struct PrinterCameraSurface: View {
    let player: PrinterCameraPlayer
    let retry: () -> Void

    var body: some View {
        ZStack {
            Color.black
            VideoLayer(layer: player.layer)
            if let picture = player.picture {
                Image(uiImage: picture).resizable().scaledToFit()
                    .scaleEffect(x: player.orientation.flipHorizontal ? -1 : 1, y: player.orientation.flipVertical ? -1 : 1)
            }
            switch player.phase {
            case .playing: EmptyView()
            case .connecting: ProgressView().tint(.white)
            case .failed(let text):
                VStack(spacing: 12) {
                    Text(text).font(.subheadline).multilineTextAlignment(.center).minimumScaleFactor(0.8)
                    Button(tr("Erneut versuchen"), action: retry).buttonStyle(.bordered).tint(.white)
                }
                .foregroundStyle(.white).padding(14)
            }
        }
        .accessibilityElement(children: .contain).accessibilityLabel(tr("Kamera"))
    }
}

/// The switch for the camera and, once it is on, the live picture.
@MainActor
struct PrinterCameraCard: View {
    let store: PrinterSyncStore
    let printer: SyncPrinter
    @State private var player = PrinterCameraPlayer()
    @State private var large = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scenePhase

    private var on: Bool { printer.camera == true }
    private var failed: Bool { if case .failed = player.phase { true } else { false } }

    var body: some View {
        let colors = Palette(scheme: scheme)
        VStack(alignment: .leading, spacing: 0) {
            Toggle(isOn: Binding(get: { on }, set: { store.setCamera($0, for: printer.id) })) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(tr("Kamera")).font(.headline)
                    if !on { Text(tr("Zeigt hier das Live-Bild des Druckers.")).font(.footnote).foregroundStyle(colors.secondary) }
                }
            }
            .tint(colors.accent).padding(.horizontal, 14).padding(.vertical, 10).frame(minHeight: 44)
            if on {
                Group {
                    // The video layer can only be in one place at a time.
                    if large { Color.black } else { PrinterCameraSurface(player: player) { player.start(store) } }
                }
                .aspectRatio(failed ? 16 / 9 : player.aspect, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .overlay(alignment: .bottomTrailing) {
                    if player.phase == .playing {
                        Button { large = true } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right").foregroundStyle(.white)
                                .frame(width: 44, height: 44).background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
                        }
                        .padding(8).accessibilityLabel(tr("Kamera groß anzeigen"))
                    }
                }
                .onAppear { player.start(store) }
                .onDisappear { if !large { player.stop() } }
            }
        }
        .settingsCard(colors)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .onChange(of: scenePhase) { _, phase in
            guard on else { return }
            if phase == .active { player.start(store) } else if phase == .background { player.stop() }
        }
        .fullScreenCover(isPresented: $large) {
            PrinterCameraSurface(player: player) { player.start(store) }
                .ignoresSafeArea()
                .overlay(alignment: .topTrailing) {
                    CloseButton { large = false }.font(.title3).foregroundStyle(.white).frame(width: 44, height: 44)
                        .background(.black.opacity(0.45), in: Circle()).padding(16)
                }
        }
    }
}
#endif
