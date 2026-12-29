// Copyright (C) 2026 wynneceles. GNU GPL v3.
import AppKit
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

// 预览和导出都用已转正的画面，坐标从左上起算。
struct Crop16 {
    let size: CGSize
    var zoom: CGFloat = 1
    var center = CGPoint(x: 0.5, y: 0.5)
    var needsCrop: Bool { abs(size.width * 9 - size.height * 16) > 0.01 }
    var rect: CGRect {
        let w = min(size.width, size.height * 16 / 9) / zoom, h = w * 9 / 16
        return CGRect(x: max(0, min(size.width - w, center.x * size.width - w / 2)),
                      y: max(0, min(size.height - h, center.y * size.height - h / 2)), width: w, height: h)
    }
    mutating func drag(_ delta: CGPoint, frameWidth: CGFloat) {
        let r = rect, scale = r.width / frameWidth
        center = CGPoint(x: (r.midX - delta.x * scale) / size.width, y: (r.midY - delta.y * scale) / size.height)
        clamp()
    }
    mutating func clamp() {
        let r = rect
        center = CGPoint(x: r.midX / size.width, y: r.midY / size.height)
    }
    var output: CGSize {
        let unit = max(1, min(120, (rect.width / 32).rounded()))
        return CGSize(width: unit * 32, height: unit * 18)
    }
}

enum ImportFailure: LocalizedError {
    case video, image, export, file, catalog
    var errorDescription: String? {
        switch self {
        case .video: return "请选择 Mac 能播放、时长至少 1 秒的 MP4 或 MOV 视频。"
        case .image: return "读不到图片，请选择 PNG 或 JPEG。"
        case .export: return "裁剪没有完成，请检查磁盘空间和视频格式。"
        case .file: return "请选择本机上的普通文件。"
        case .catalog: return "素材列表无法读取。为保留已有素材，已暂停写入。"
        }
    }
}

struct ImportSource {
    let url: URL
    let preview: CGImage
    let size: CGSize
    let video: AVURLAsset?
    var isImage: Bool { video == nil }

    static func image(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let type = CGImageSourceGetType(source) as String?,
              [UTType.png.identifier, UTType.jpeg.identifier].contains(type) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 4096]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary)
    }

    init(_ source: URL) throws {
        guard source.isFileURL else { throw ImportFailure.file }
        let info = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true else { throw ImportFailure.file }
        url = source
        let ext = source.pathExtension.lowercased()
        if ["jpg", "jpeg", "png"].contains(ext) {
            guard let img = Self.image(source) else { throw ImportFailure.image }
            video = nil; preview = img; size = CGSize(width: img.width, height: img.height)
            return
        }
        let asset = AVURLAsset(url: source, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard ["mp4", "mov"].contains(ext), asset.isPlayable, asset.isComposable, !asset.hasProtectedContent,
              let track = asset.tracks(withMediaType: .video).first, track.timeRange.duration.seconds.isFinite,
              track.timeRange.duration.seconds >= 1 else { throw ImportFailure.video }
        let bounds = CGRect(origin: .zero, size: track.naturalSize).applying(track.preferredTransform)
        let gen = Self.generator(asset)
        guard bounds.width > 0, bounds.height > 0,
              let frame = try? gen.copyCGImage(at: track.timeRange.start + CMTime(seconds: 0.25, preferredTimescale: 600), actualTime: nil)
        else { throw ImportFailure.video }
        video = asset; preview = frame; size = bounds.size
    }

    static func generator(_ asset: AVAsset) -> AVAssetImageGenerator {
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 1600, height: 1600)
        gen.requestedTimeToleranceBefore = CMTime(seconds: 0.06, preferredTimescale: 600)
        gen.requestedTimeToleranceAfter = gen.requestedTimeToleranceBefore
        return gen
    }

    // 只在后台队列运行。旧素材和用户的源文件始终不参与写入。
    func save(to dest: URL, crop: Crop16) throws {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: dest.path) else { throw CocoaError(.fileWriteFileExists) }
        do {
            if let video {
                guard let track = video.tracks(withMediaType: .video).first else { throw ImportFailure.video }
                if !crop.needsCrop && crop.zoom == 1 && track.preferredTransform.isIdentity && url.pathExtension.lowercased() == "mp4" {
                    try fm.copyItem(at: url, to: dest)
                } else {
                    try export(video, track: track, crop: crop, to: dest)
                }
                let result = AVURLAsset(url: dest)
                guard result.isPlayable, result.isComposable, let v = result.tracks(withMediaType: .video).first,
                      v.preferredTransform.isIdentity, !Crop16(size: v.naturalSize).needsCrop,
                      (try? Self.generator(result).copyCGImage(at: v.timeRange.start, actualTime: nil)) != nil
                else { throw ImportFailure.export }
            } else {
                let r = crop.rect, out = crop.output
                guard let ctx = CGContext(data: nil, width: Int(out.width), height: Int(out.height), bitsPerComponent: 8,
                    bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                else { throw ImportFailure.image }
                ctx.interpolationQuality = .high
                ctx.scaleBy(x: out.width / r.width, y: out.height / r.height)
                ctx.draw(preview, in: CGRect(x: -r.minX, y: r.maxY - size.height, width: size.width, height: size.height))
                guard let img = ctx.makeImage(), let data = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])
                else { throw ImportFailure.image }
                try data.write(to: dest, options: .withoutOverwriting)
            }
        } catch {
            try? fm.removeItem(at: dest)
            throw error
        }
    }

    private func export(_ asset: AVAsset, track: AVAssetTrack, crop: Crop16, to dest: URL) throws {
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality),
              session.supportedFileTypes.contains(.mp4) else { throw ImportFailure.export }
        let vc = AVMutableVideoComposition(), ins = AVMutableVideoCompositionInstruction()
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
        let origin = CGRect(origin: .zero, size: track.naturalSize).applying(track.preferredTransform).origin
        let r = crop.rect, scale = crop.output.width / r.width
        let transform = track.preferredTransform
            .concatenating(CGAffineTransform(translationX: -origin.x - r.minX, y: -origin.y - r.minY))
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
        layer.setTransform(transform, at: .zero)
        ins.layerInstructions = [layer]
        ins.timeRange = CMTimeRange(start: .zero, duration: asset.duration)
        vc.instructions = [ins]; vc.renderSize = crop.output
        let rate = Double(track.nominalFrameRate)
        vc.frameDuration = CMTime(seconds: 1 / (rate > 0 ? min(60, rate) : 30), preferredTimescale: 60000)
        session.videoComposition = vc; session.outputURL = dest; session.outputFileType = .mp4
        session.timeRange = track.timeRange
        let done = DispatchSemaphore(value: 0)
        session.exportAsynchronously { done.signal() }
        done.wait()
        guard session.status == .completed else { throw session.error ?? ImportFailure.export }
    }
}

final class CropCanvas: NSView {
    var crop: Crop16 { didSet { needsDisplay = true } }
    var frameImage: CGImage { didSet { needsDisplay = true } }
    var anchor: CGPoint?
    override var isFlipped: Bool { true }
    var aperture: CGRect { bounds.insetBy(dx: 32, dy: 24) }

    init(source: ImportSource) {
        crop = Crop16(size: source.size); frameImage = source.preview
        super.init(frame: NSRect(x: 0, y: 0, width: 640, height: 372))
    }
    required init?(coder: NSCoder) { fatalError() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func mouseDown(with e: NSEvent) { anchor = convert(e.locationInWindow, from: nil); NSCursor.closedHand.push() }
    override func mouseDragged(with e: NSEvent) {
        guard let anchor else { return }
        let point = convert(e.locationInWindow, from: nil)
        crop.drag(CGPoint(x: point.x - anchor.x, y: point.y - anchor.y), frameWidth: aperture.width)
        self.anchor = point
    }
    override func mouseUp(with e: NSEvent) { if anchor != nil { NSCursor.pop(); anchor = nil } }
    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(rect: bounds).addClip()
        NSColor.black.setFill(); bounds.fill()
        let r = crop.rect, box = aperture, scale = box.width / r.width
        let target = CGRect(x: box.minX - r.minX * scale, y: box.minY - r.minY * scale,
                            width: crop.size.width * scale, height: crop.size.height * scale)
        NSImage(cgImage: frameImage, size: crop.size).draw(in: target, from: .zero, operation: .sourceOver,
                                                         fraction: 1, respectFlipped: true, hints: nil)
        let mask = NSBezierPath(rect: bounds); mask.appendRect(box); mask.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.65).setFill(); mask.fill()
        NSColor.white.setStroke(); NSBezierPath(rect: box).stroke()
        let lines = NSBezierPath()
        for n: CGFloat in [1,2] {
            let x = box.minX + box.width * n / 3, y = box.minY + box.height * n / 3
            lines.move(to: CGPoint(x: x, y: box.minY)); lines.line(to: CGPoint(x: x, y: box.maxY))
            lines.move(to: CGPoint(x: box.minX, y: y)); lines.line(to: CGPoint(x: box.maxX, y: y))
        }
        NSColor.white.withAlphaComponent(0.4).setStroke(); lines.stroke()
    }
}

final class CropDialog: NSObject {
    let canvas: CropCanvas
    let source: ImportSource
    let zoom = NSSlider(value: 1, minValue: 1, maxValue: 5, target: nil, action: nil)
    let scrub = NSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    private var generation = 0
    private var generator: AVAssetImageGenerator?
    let alert = NSAlert()
    init(_ source: ImportSource) {
        self.source = source
        canvas = CropCanvas(source: source)
        super.init()
        alert.icon = NSImage(systemSymbolName: "crop", accessibilityDescription: "裁剪")
        alert.messageText = "裁剪为 16∶9"
        alert.informativeText = "拖动画面选取要保留的部分。白框内的画面会用于整份素材。"
        alert.addButton(withTitle: "完成裁剪")
        alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: source.isImage ? 414 : 446))
        canvas.setFrameOrigin(CGPoint(x: 0, y: content.bounds.height - 372))
        content.addSubview(canvas)
        func row(_ text: String, _ slider: NSSlider, _ y: CGFloat, _ action: Selector) {
            let label = NSTextField(labelWithString: text)
            label.frame = NSRect(x: 2, y: y + 2, width: 60, height: 20)
            slider.frame = NSRect(x: 65, y: y, width: 480, height: 24)
            slider.target = self; slider.action = action; slider.isContinuous = true
            slider.setAccessibilityLabel(text)
            content.addSubview(label); content.addSubview(slider)
        }
        row("缩放", zoom, 4, #selector(scale))
        if let video = source.video {
            generator = ImportSource.generator(video)
            scrub.doubleValue = 0.25 / video.duration.seconds
            row("预览帧", scrub, 36, #selector(seek))
        }
        let reset = NSButton(title: "重置", target: self, action: #selector(resetCrop))
        reset.frame = NSRect(x: 556, y: 0, width: 84, height: 30); content.addSubview(reset)
        alert.accessoryView = content
    }
    @objc func scale() { canvas.crop.zoom = CGFloat(zoom.doubleValue); canvas.crop.clamp() }
    @objc func resetCrop() { canvas.crop = Crop16(size: source.size); zoom.doubleValue = 1 }
    @objc func seek() {
        guard let track = source.video?.tracks(withMediaType: .video).first, let generator else { return }
        generation += 1
        let token = generation
        generator.cancelAllCGImageGeneration()
        let t = track.timeRange.start + CMTime(seconds: scrub.doubleValue * max(0, track.timeRange.duration.seconds - 0.05), preferredTimescale: 600)
        generator.generateCGImagesAsynchronously(forTimes: [NSValue(time: t)]) { [weak self] _, image, _, _, _ in
            guard let image else { return }
            DispatchQueue.main.async { if self?.generation == token { self?.canvas.frameImage = image } }
        }
    }
    func run() -> Crop16? {
        NSApp.activate(ignoringOtherApps: true)
        defer { generator?.cancelAllCGImageGeneration() }
        return alert.runModal() == .alertFirstButtonReturn ? canvas.crop : nil
    }
}
