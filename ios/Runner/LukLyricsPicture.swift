import AVKit
import CoreMedia
import CoreText
import UIKit

private final class LukLyricsCanvas: UIView {
  override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
  var videoLayer: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }
}

final class LukLyricsPicture: NSObject, AVPictureInPictureControllerDelegate, AVPictureInPictureSampleBufferPlaybackDelegate {
  private let canvas = LukLyricsCanvas()
  private var layer: AVSampleBufferDisplayLayer { canvas.videoLayer }
  private var controller: AVPictureInPictureController?
  private weak var preview: UIViewController?
  private var observation: NSKeyValueObservation?
  private var timebase: CMTimebase?
  private var starting = false
  private var stopping = false
  var changed: ((String?) -> Void)?
  var command: ((String, Double?, @escaping (Bool) -> Void) -> Void)?
  var timeline: (() -> LukLyricsTimeline)?
  private(set) var active = false
  var prepared: Bool { controller != nil }
  var possible: Bool { controller?.isPictureInPicturePossible == true }
  var phase: String {
    if stopping { return "stopping" }
    if active { return "active" }
    if starting { return "starting" }
    if prepared { return possible ? "ready" : "preparing" }
    return "idle"
  }
  private(set) var frames = 0
  private struct Frame: Equatable {
    let title: String
    let row: LukLyricsDisplay
    let style: LukLyricsStyle
  }
  private var lastImage: Frame?
  private var fontPath: String?
  private var graphicsFont: CGFont?

  func show(from parent: UIViewController) -> Bool {
    guard AVPictureInPictureController.isPictureInPictureSupported(), controller == nil else { return false }
    let panel = UIViewController()
    panel.view.backgroundColor = .systemBackground
    layer.videoGravity = .resizeAspect
    let start = UIButton(type: .system, primaryAction: UIAction(title: "开启画中画歌词") { [weak self] _ in
      guard let self, self.possible, !self.starting else { return }
      self.starting = true
      self.changed?(nil)
      self.controller?.startPictureInPicture()
    })
    let close = UIButton(type: .system, primaryAction: UIAction(title: "返回播放器") { [weak self] _ in self?.stop() })
    let stack = UIStackView(arrangedSubviews: [canvas, start, close])
    stack.axis = .vertical; stack.spacing = 14; stack.translatesAutoresizingMaskIntoConstraints = false
    panel.view.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: panel.view.safeAreaLayoutGuide.leadingAnchor, constant: 20),
      stack.trailingAnchor.constraint(equalTo: panel.view.safeAreaLayoutGuide.trailingAnchor, constant: -20),
      stack.centerYAnchor.constraint(equalTo: panel.view.centerYAnchor),
      canvas.heightAnchor.constraint(equalTo: canvas.widthAnchor, multiplier: 0.42),
    ])
    panel.modalPresentationStyle = .formSheet
    panel.isModalInPresentation = true
    var base: CMTimebase?
    guard CMTimebaseCreateWithSourceClock(allocator: kCFAllocatorDefault,
          sourceClock: CMClockGetHostTimeClock(), timebaseOut: &base) == noErr, let base else { return false }
    timebase = base
    preview = panel
    frames = 0
    layer.controlTimebase = base
    let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: layer, playbackDelegate: self)
    let picture = AVPictureInPictureController(contentSource: source)
    picture.delegate = self
    controller = picture
    start.isEnabled = false
    observation = picture.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self, weak start] picture, _ in
      DispatchQueue.main.async {
        start?.isEnabled = picture.isPictureInPicturePossible
        start?.setTitle(picture.isPictureInPicturePossible ? "开启画中画歌词" : "系统暂时无法开启画中画", for: .normal)
        self?.changed?(nil)
      }
    }
    parent.present(panel, animated: true) { [weak self] in self?.refresh(force: true) }
    return true
  }

  func stop() {
    guard !stopping else { return }
    if active || starting {
      stopping = true
      changed?(nil)
      if active { controller?.stopPictureInPicture() }
    } else { releasePreview() }
  }

  private func releasePreview() {
    starting = false; stopping = false; active = false
    observation = nil; controller?.delegate = nil; controller = nil
    preview?.dismiss(animated: true); preview = nil
    layer.flushAndRemoveImage(); canvas.removeFromSuperview(); layer.controlTimebase = nil
    timebase = nil; lastImage = nil; graphicsFont = nil; fontPath = nil; changed?(nil)
  }

  func refresh(force: Bool = false) {
    guard let controller, let timebase, let timeline = timeline?() else { return }
    let now = ProcessInfo.processInfo.systemUptime
    let pos = CMTime(seconds: timeline.seconds(at: now), preferredTimescale: 600)
    if force || abs(CMTimebaseGetTime(timebase).seconds - pos.seconds) > 0.15 {
      CMTimebaseSetTime(timebase, time: pos)
    }
    if CMTimebaseGetRate(timebase) != timeline.speed {
      CMTimebaseSetRate(timebase, rate: timeline.speed)
    }
    let image = Frame(title: timeline.title, row: timeline.display(at: now), style: timeline.style)
    if force { controller.invalidatePlaybackState() }
    guard force || lastImage != image || layer.status == .failed else { return }
    if force || layer.status == .failed { layer.flush() }
    guard let sample = makeFrame(image, at: pos) else { return }
    layer.enqueue(sample)
    frames += 1
    lastImage = image
  }

  private func color(_ argb: UInt32?, fallback: UIColor) -> UIColor {
    guard let argb else { return fallback }
    func channel(_ shift: UInt32) -> CGFloat { CGFloat((argb >> shift) & 255) / 255 }
    return UIColor(red: channel(16), green: channel(8), blue: channel(0), alpha: channel(24))
  }

  private func font(_ style: LukLyricsStyle, size: CGFloat, bold: Bool) -> UIFont {
    if style.fontFile != fontPath {
      fontPath = style.fontFile
      graphicsFont = fontPath.flatMap { CGDataProvider(url: URL(fileURLWithPath: $0) as CFURL) }.flatMap { CGFont($0) }
    }
    if let graphicsFont { return CTFontCreateWithGraphicsFont(graphicsFont, size, nil, nil) as UIFont }
    if let family = style.fontFamily,
       let selected = UIFont(name: family == "IkPingFangSC" ? "PingFangSC-Regular" : family, size: size) { return selected }
    return .systemFont(ofSize: size, weight: bold ? .bold : .regular)
  }

  private func makeFrame(_ frame: Frame, at position: CMTime) -> CMSampleBuffer? {
    let w = 720, h = 304
    var buffer: CVPixelBuffer?
    let attrs = [kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]]
    guard CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &buffer) == kCVReturnSuccess,
          let buffer else { return nil }
    CVPixelBufferLockBaseAddress(buffer, [])
    guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: w, height: h,
      bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue) else {
      CVPixelBufferUnlockBaseAddress(buffer, []); return nil
    }
    let rect = CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h))
    context.setFillColor(UIColor.black.cgColor)
    context.fill(rect)
    context.setFillColor(color(frame.style.background, fallback: UIColor(white: 0.08, alpha: 1)).cgColor)
    context.fill(rect)
    context.translateBy(x: 0, y: CGFloat(h)); context.scaleBy(x: 1, y: -1)
    UIGraphicsPushContext(context)
    let paragraph = NSMutableParagraphStyle(); paragraph.alignment = .center; paragraph.lineBreakMode = .byTruncatingTail
    let primary = color(frame.style.current, fallback: .white)
    let secondary = color(frame.style.other, fallback: UIColor(white: 0.68, alpha: 1))
    let size = CGFloat(max(14, min(48, frame.style.fontSize ?? 24))) * 2
    let shadow = NSShadow()
    shadow.shadowColor = UIColor.black.withAlphaComponent(CGFloat(frame.style.shadow))
    shadow.shadowBlurRadius = 3
    shadow.shadowOffset = CGSize(width: 0, height: 1)
    let strings = [frame.title, frame.row.line, frame.row.detail]
    for (i, rect) in [CGRect(x: 20, y: 17, width: 680, height: 35),
                      CGRect(x: 20, y: 68, width: 680, height: 140),
                      CGRect(x: 20, y: 223, width: 680, height: 65)].enumerated() {
      let style: [NSAttributedString.Key: Any] = [
        .font: font(frame.style, size: [26, size, min(40, size * 0.65)][i], bold: i == 1),
        .foregroundColor: i == 1 && frame.row.highlightedLength == nil ? primary : secondary,
        .paragraphStyle: paragraph,
        .shadow: shadow,
      ]
      let text = NSMutableAttributedString(string: strings[i], attributes: style)
      if i == 1, let length = frame.row.highlightedLength, length > 0 {
        text.addAttribute(.foregroundColor, value: primary, range: NSRange(location: 0, length: length))
      }
      text.draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
    }
    UIGraphicsPopContext(); CVPixelBufferUnlockBaseAddress(buffer, [])
    var format: CMVideoFormatDescription?
    guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: buffer, formatDescriptionOut: &format) == noErr,
          let format else { return nil }
    var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: position, decodeTimeStamp: .invalid)
    var sample: CMSampleBuffer?
    guard CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: buffer, formatDescription: format,
          sampleTiming: &timing, sampleBufferOut: &sample) == noErr, let sample else { return nil }
    if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) {
      let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
      CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                           Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
    }
    return sample
  }

  func pictureInPictureControllerDidStartPictureInPicture(_ picture: AVPictureInPictureController) {
    starting = false; active = true
    if stopping { picture.stopPictureInPicture() }
    changed?(nil)
  }
  func pictureInPictureControllerDidStopPictureInPicture(_ picture: AVPictureInPictureController) { releasePreview() }
  func pictureInPictureController(_ picture: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
    releasePreview(); changed?(error.localizedDescription)
  }
  func pictureInPictureController(_ picture: AVPictureInPictureController,
      restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completion: @escaping (Bool) -> Void) {
    preview?.dismiss(animated: false)
    guard let command else { completion(false); return }
    command("open", nil, completion)
  }
  func pictureInPictureController(_ picture: AVPictureInPictureController, setPlaying playing: Bool) {
    command?(playing ? "play" : "pause", nil, { _ in })
  }
  func pictureInPictureControllerTimeRangeForPlayback(_ picture: AVPictureInPictureController) -> CMTimeRange {
    guard let duration = timeline?().duration, duration > 0 else { return CMTimeRange(start: .zero, duration: .positiveInfinity) }
    return CMTimeRange(start: .zero, duration: CMTime(seconds: duration, preferredTimescale: 600))
  }
  func pictureInPictureControllerIsPlaybackPaused(_ picture: AVPictureInPictureController) -> Bool { (timeline?().speed ?? 0) == 0 }
  func pictureInPictureController(_ picture: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}
  func pictureInPictureController(_ picture: AVPictureInPictureController, skipByInterval interval: CMTime,
                                  completion completionHandler: @escaping () -> Void) {
    guard let command, let timeline = timeline?(), interval.seconds.isFinite else { completionHandler(); return }
    let position = max(0, timeline.seconds(at: ProcessInfo.processInfo.systemUptime) + interval.seconds)
    command("seek", timeline.duration > 0 ? min(timeline.duration, position) : position) { _ in completionHandler() }
  }
}
