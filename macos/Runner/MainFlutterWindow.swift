import ApplicationServices
import Carbon.HIToolbox
import Cocoa
import FlutterMacOS
import ImageIO

class MainFlutterWindow: NSWindow {
  private var desktopDeviceChannel: FlutterMethodChannel?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    let channel = FlutterMethodChannel(
      name: "dev.ensemble.ensemble_client/desktop_device",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    let handler = DesktopDeviceChannelHandler()
    channel.setMethodCallHandler { call, result in
      handler.handle(call, result: result)
    }
    self.desktopDeviceChannel = channel

    #if DEBUG
    logDisplayRefreshRate()
    NotificationCenter.default.addObserver(
      forName: NSWindow.didChangeScreenNotification,
      object: self,
      queue: .main
    ) { [weak self] _ in
      self?.logDisplayRefreshRate()
    }
    #endif

    super.awakeFromNib()
  }

  #if DEBUG
  private func logDisplayRefreshRate() {
    if #available(macOS 12.0, *), let screen = self.screen {
      NSLog("[Ensemble] macOS display maxFPS=%ld", screen.maximumFramesPerSecond)
    }
  }
  #endif
}

private final class NativeOpToken {
  private let lock = NSLock()
  private var cancelled = false
  private var process: Process?
  private var waitSemaphore: DispatchSemaphore?

  var isCancelled: Bool {
    lock.lock()
    defer { lock.unlock() }
    return cancelled
  }

  func setProcess(_ proc: Process?) {
    lock.lock()
    process = proc
    let shouldTerminate = cancelled
    lock.unlock()
    if shouldTerminate, let proc = proc, proc.isRunning {
      proc.terminate()
    }
  }

  func setWaitSemaphore(_ sem: DispatchSemaphore?) {
    lock.lock()
    waitSemaphore = sem
    let shouldSignal = cancelled
    lock.unlock()
    if shouldSignal {
      sem?.signal()
    }
  }

  func cancel() {
    lock.lock()
    cancelled = true
    let proc = process
    let sem = waitSemaphore
    lock.unlock()
    if let proc = proc, proc.isRunning {
      proc.terminate()
    }
    sem?.signal()
  }
}

private final class DesktopDeviceChannelHandler {
  private let workerQueue = DispatchQueue(
    label: "dev.ensemble.ensemble_client.desktop_device",
    qos: .userInitiated
  )
  private let opsLock = NSLock()
  private var activeOps = [String: NativeOpToken]()

  private func registerOp(args: [String: Any]) -> (opId: String?, token: NativeOpToken) {
    let token = NativeOpToken()
    guard let opId = args["opId"] as? String, !opId.isEmpty else {
      return (nil, token)
    }
    opsLock.lock()
    activeOps[opId] = token
    opsLock.unlock()
    return (opId, token)
  }

  private func unregisterOp(_ opId: String?) {
    guard let opId = opId, !opId.isEmpty else { return }
    opsLock.lock()
    activeOps.removeValue(forKey: opId)
    opsLock.unlock()
  }

  private func cancelOp(_ opId: String) {
    opsLock.lock()
    let token = activeOps[opId]
    opsLock.unlock()
    token?.cancel()
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "checkCapabilities":
      let screenGranted = CGPreflightScreenCaptureAccess()
      let inputGranted = AXIsProcessTrusted()
      result([
        "screen": screenGranted,
        "input": inputGranted,
      ])

    case "requestCapability":
      let args = call.arguments as? [String: Any]
      let cap = args?["capability"] as? String
      if cap == "screen" {
        _ = CGRequestScreenCaptureAccess()
        if let url = URL(
          string:
            "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        ) {
          NSWorkspace.shared.open(url)
        }
      } else if cap == "input" {
        let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [promptKey: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if let url = URL(
          string:
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        ) {
          NSWorkspace.shared.open(url)
        }
      }
      result(nil)

    case "cancelOperation":
      let args = call.arguments as? [String: Any]
      if let opId = args?["opId"] as? String, !opId.isEmpty {
        cancelOp(opId)
      }
      result(nil)

    case "captureScreen":
      let args = call.arguments as? [String: Any] ?? [:]
      let display = (args["display"] as? NSNumber)?.intValue ?? 0
      let maxWidth = (args["maxWidth"] as? NSNumber)?.intValue ?? 1600
      let maxBytes = (args["maxBytes"] as? NSNumber)?.intValue ?? 1572864
      let (opId, token) = registerOp(args: args)
      workerQueue.async {
        defer { self.unregisterOp(opId) }
        self.captureScreen(
          display: display,
          maxWidth: maxWidth,
          maxBytes: maxBytes,
          token: token,
          result: result
        )
      }

    case "inputClick":
      let args = call.arguments as? [String: Any] ?? [:]
      let (opId, token) = registerOp(args: args)
      workerQueue.async {
        defer { self.unregisterOp(opId) }
        self.inputClick(args: args, token: token, result: result)
      }

    case "inputType":
      let args = call.arguments as? [String: Any] ?? [:]
      let (opId, token) = registerOp(args: args)
      workerQueue.async {
        defer { self.unregisterOp(opId) }
        self.inputType(args: args, token: token, result: result)
      }

    case "inputKey":
      let args = call.arguments as? [String: Any] ?? [:]
      let (opId, token) = registerOp(args: args)
      workerQueue.async {
        defer { self.unregisterOp(opId) }
        self.inputKey(args: args, token: token, result: result)
      }

    case "inputScroll":
      let args = call.arguments as? [String: Any] ?? [:]
      let (opId, token) = registerOp(args: args)
      workerQueue.async {
        defer { self.unregisterOp(opId) }
        self.inputScroll(args: args, token: token, result: result)
      }

    case "inputDrag":
      let args = call.arguments as? [String: Any] ?? [:]
      let (opId, token) = registerOp(args: args)
      workerQueue.async {
        defer { self.unregisterOp(opId) }
        self.inputDrag(args: args, token: token, result: result)
      }

    default:
      DispatchQueue.main.async {
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func reply(_ result: @escaping FlutterResult, _ value: Any?) {
    DispatchQueue.main.async {
      result(value)
    }
  }

  private func replyError(
    _ result: @escaping FlutterResult,
    code: String,
    message: String
  ) {
    DispatchQueue.main.async {
      result(FlutterError(code: code, message: message, details: nil))
    }
  }

  private func activeDisplays() -> [CGDirectDisplayID] {
    var count: UInt32 = 0
    guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else {
      return [CGMainDisplayID()]
    }
    var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
    guard CGGetActiveDisplayList(count, &ids, &count) == .success else {
      return [CGMainDisplayID()]
    }
    let mainId = CGMainDisplayID()
    var ordered = [CGDirectDisplayID]()
    if ids.contains(mainId) {
      ordered.append(mainId)
    }
    for id in ids where id != mainId {
      ordered.append(id)
    }
    return ordered
  }

  private func captureScreen(
    display: Int,
    maxWidth: Int,
    maxBytes: Int,
    token: NativeOpToken,
    result: @escaping FlutterResult
  ) {
    if token.isCancelled {
      replyError(result, code: "cancelled", message: "Screen capture was cancelled.")
      return
    }
    guard CGPreflightScreenCaptureAccess() else {
      replyError(
        result,
        code: "permission_denied",
        message:
          "Screen Recording permission is not granted. Enable it in System Settings -> Privacy & Security -> Screen Recording."
      )
      return
    }

    let displays = activeDisplays()
    guard display >= 0 && display < displays.count else {
      replyError(result, code: "invalid_args", message: "Display index out of range.")
      return
    }

    let displayId = displays[display]
    let bounds = CGDisplayBounds(displayId)
    let tempURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("ensemble_cap_\(UUID().uuidString).jpg")
    defer {
      try? FileManager.default.removeItem(at: tempURL)
    }

    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    let rx = Int(bounds.origin.x.rounded())
    let ry = Int(bounds.origin.y.rounded())
    let rw = max(1, Int(bounds.size.width.rounded()))
    let rh = max(1, Int(bounds.size.height.rounded()))
    process.arguments = ["-x", "-t", "jpg", "-R", "\(rx),\(ry),\(rw),\(rh)", tempURL.path]

    let stderrPipe = Pipe()
    process.standardOutput = FileHandle.nullDevice
    process.standardError = stderrPipe
    let stderrGroup = DispatchGroup()
    var errData = Data()
    stderrGroup.enter()
    DispatchQueue.global(qos: .utility).async {
      errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
      stderrGroup.leave()
    }

    let exitSemaphore = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in
      exitSemaphore.signal()
    }

    if token.isCancelled {
      replyError(result, code: "cancelled", message: "Screen capture was cancelled.")
      return
    }

    do {
      try process.run()
    } catch {
      replyError(
        result,
        code: "execution_failed",
        message: "Failed to run screencapture: \(error.localizedDescription)"
      )
      return
    }

    // Attach only after process.run() succeeds so cancel() never invokes
    // Process.terminate() on an unlaunched Process.
    token.setProcess(process)
    defer { token.setProcess(nil) }

    if exitSemaphore.wait(timeout: .now() + .seconds(15)) == .timedOut {
      if process.isRunning {
        process.terminate()
      }
      _ = exitSemaphore.wait(timeout: .now() + .seconds(2))
      if token.isCancelled {
        replyError(result, code: "cancelled", message: "Screen capture was cancelled.")
      } else {
        replyError(
          result,
          code: "timeout",
          message: "screencapture timed out."
        )
      }
      return
    }
    _ = stderrGroup.wait(timeout: .now() + .seconds(2))

    if token.isCancelled {
      replyError(result, code: "cancelled", message: "Screen capture was cancelled.")
      return
    }

    guard process.terminationStatus == 0 else {
      let errMsg = String(data: errData, encoding: .utf8)?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      replyError(
        result,
        code: "execution_failed",
        message: "screencapture exited with \(process.terminationStatus): \(errMsg)"
      )
      return
    }

    guard let rawData = try? Data(contentsOf: tempURL),
          let imageSource = CGImageSourceCreateWithData(rawData as CFData, nil),
          let cgImage = CGImageSourceCreateImageAtIndex(imageSource, 0, nil)
    else {
      replyError(
        result,
        code: "execution_failed",
        message: "Unable to decode screencapture JPEG output."
      )
      return
    }

    let origW = cgImage.width
    let origH = cgImage.height
    var outData = rawData
    var outW = origW
    var outH = origH

    if (maxWidth > 0 && origW > maxWidth) || (maxBytes > 0 && rawData.count > maxBytes) {
      let targetW = (maxWidth > 0 && origW > maxWidth) ? maxWidth : origW
      let targetH = max(1, Int((Double(origH) * Double(targetW) / Double(origW)).rounded()))

      guard let compressed = reencodeJpeg(
        cgImage: cgImage,
        initialWidth: targetW,
        initialHeight: targetH,
        maxBytes: maxBytes,
        token: token
      ) else {
        if token.isCancelled {
          replyError(result, code: "cancelled", message: "Screen capture was cancelled.")
          return
        }
        replyError(
          result,
          code: "execution_failed",
          message: "Failed to compress screenshot within JPEG byte limit."
        )
        return
      }
      outData = compressed.data
      outW = compressed.width
      outH = compressed.height
    }

    reply(result, [
      "bytes": FlutterStandardTypedData(bytes: outData),
      "width": outW,
      "height": outH,
      "nativeWidth": Double(bounds.size.width),
      "nativeHeight": Double(bounds.size.height),
      "originX": Double(bounds.origin.x),
      "originY": Double(bounds.origin.y),
      "display": display,
      "displayCount": displays.count,
    ])
  }

  private func reencodeJpeg(
    cgImage: CGImage,
    initialWidth: Int,
    initialHeight: Int,
    maxBytes: Int,
    token: NativeOpToken
  ) -> (data: Data, width: Int, height: Int)? {
    var scaleFactor = 1.0
    let qualities: [CGFloat] = [0.85, 0.70, 0.55, 0.40, 0.25]
    let colorSpace = CGColorSpaceCreateDeviceRGB()

    for _ in 0..<4 {
      if token.isCancelled { return nil }
      let targetW = max(1, Int((Double(initialWidth) * scaleFactor).rounded()))
      let targetH = max(1, Int((Double(initialHeight) * scaleFactor).rounded()))
      guard let ctx = CGContext(
        data: nil,
        width: targetW,
        height: targetH,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
      ) else {
        return nil
      }
      ctx.interpolationQuality = .high
      ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
      guard let scaled = ctx.makeImage() else { return nil }

      for q in qualities {
        if token.isCancelled { return nil }
        let encoded = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
          encoded,
          "public.jpeg" as CFString,
          1,
          nil
        ) else {
          return nil
        }
        let props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: q]
        CGImageDestinationAddImage(dest, scaled, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { continue }

        if maxBytes <= 0 || encoded.length <= maxBytes {
          return (encoded as Data, targetW, targetH)
        }
      }

      scaleFactor *= 0.75
      if Double(initialWidth) * scaleFactor < 16.0 ||
         Double(initialHeight) * scaleFactor < 16.0 {
        break
      }
    }
    return nil
  }

  private func ensureAccessibility(result: @escaping FlutterResult) -> Bool {
    if AXIsProcessTrusted() {
      return true
    }
    replyError(
      result,
      code: "permission_denied",
      message:
        "Accessibility permission is not granted. Enable it in System Settings -> Privacy & Security -> Accessibility."
    )
    return false
  }

  private func inputClick(args: [String: Any], token: NativeOpToken, result: @escaping FlutterResult) {
    if token.isCancelled {
      replyError(result, code: "cancelled", message: "Click was cancelled.")
      return
    }
    guard ensureAccessibility(result: result) else { return }
    guard let x = (args["x"] as? NSNumber)?.doubleValue,
          let y = (args["y"] as? NSNumber)?.doubleValue
    else {
      replyError(result, code: "invalid_args", message: "Missing x/y coordinates.")
      return
    }
    let button = (args["button"] as? String) ?? "left"
    let count = max(1, (args["count"] as? NSNumber)?.intValue ?? 1)
    let point = CGPoint(x: x, y: y)
    let source = CGEventSource(stateID: .hidSystemState)

    let downType: CGEventType
    let upType: CGEventType
    let cgButton: CGMouseButton
    switch button {
    case "right":
      downType = .rightMouseDown
      upType = .rightMouseUp
      cgButton = .right
    case "middle":
      downType = .otherMouseDown
      upType = .otherMouseUp
      cgButton = .center
    default:
      downType = .leftMouseDown
      upType = .leftMouseUp
      cgButton = .left
    }

    guard let moveEv = CGEvent(
      mouseEventSource: source,
      mouseType: .mouseMoved,
      mouseCursorPosition: point,
      mouseButton: .left
    ) else {
      replyError(result, code: "execution_failed", message: "Failed to create CGEvent for mouse move.")
      return
    }
    moveEv.post(tap: .cghidEventTap)

    for clickState in 1...count {
      if token.isCancelled {
        replyError(result, code: "cancelled", message: "Click was cancelled.")
        return
      }
      guard let down = CGEvent(
        mouseEventSource: source,
        mouseType: downType,
        mouseCursorPosition: point,
        mouseButton: cgButton
      ), let up = CGEvent(
        mouseEventSource: source,
        mouseType: upType,
        mouseCursorPosition: point,
        mouseButton: cgButton
      ) else {
        replyError(result, code: "execution_failed", message: "Failed to create CGEvent for click.")
        return
      }
      down.setIntegerValueField(.mouseEventClickState, value: Int64(clickState))
      down.post(tap: .cghidEventTap)
      up.setIntegerValueField(.mouseEventClickState, value: Int64(clickState))
      up.post(tap: .cghidEventTap)
    }

    reply(result, nil)
  }

  private func inputScroll(args: [String: Any], token: NativeOpToken, result: @escaping FlutterResult) {
    if token.isCancelled {
      replyError(result, code: "cancelled", message: "Scroll was cancelled.")
      return
    }
    guard ensureAccessibility(result: result) else { return }
    guard let x = (args["x"] as? NSNumber)?.doubleValue,
          let y = (args["y"] as? NSNumber)?.doubleValue,
          let dx = (args["dx"] as? NSNumber)?.doubleValue,
          let dy = (args["dy"] as? NSNumber)?.doubleValue
    else {
      replyError(result, code: "invalid_args", message: "Missing scroll coordinates/deltas.")
      return
    }

    let source = CGEventSource(stateID: .hidSystemState)
    let point = CGPoint(x: x, y: y)
    guard let moveEv = CGEvent(
      mouseEventSource: source,
      mouseType: .mouseMoved,
      mouseCursorPosition: point,
      mouseButton: .left
    ) else {
      replyError(result, code: "execution_failed", message: "Failed to create CGEvent for scroll move.")
      return
    }
    moveEv.post(tap: .cghidEventTap)

    let toLines: (Double) -> Int32 = { delta in
      if delta == 0 { return 0 }
      if abs(delta) < 20 {
        return Int32(delta > 0 ? ceil(delta) : floor(delta))
      }
      let lines = Int32((delta / 40.0).rounded())
      return lines == 0 ? (delta > 0 ? 1 : -1) : lines
    }

    // CoreGraphics scroll wheel: positive wheel1 scrolls up, negative scrolls down.
    let wheelY = -toLines(dy)
    let wheelX = -toLines(dx)
    if wheelY != 0 || wheelX != 0 {
      guard let scrollEv = CGEvent(
        scrollWheelEvent2Source: source,
        units: .line,
        wheelCount: 2,
        wheel1: wheelY,
        wheel2: wheelX,
        wheel3: 0
      ) else {
        replyError(result, code: "execution_failed", message: "Failed to create CGEvent for scroll.")
        return
      }
      scrollEv.post(tap: .cghidEventTap)
    }

    reply(result, nil)
  }

  private func inputDrag(args: [String: Any], token: NativeOpToken, result: @escaping FlutterResult) {
    if token.isCancelled {
      replyError(result, code: "cancelled", message: "Drag was cancelled.")
      return
    }
    guard ensureAccessibility(result: result) else { return }
    guard let x1 = (args["x1"] as? NSNumber)?.doubleValue,
          let y1 = (args["y1"] as? NSNumber)?.doubleValue,
          let x2 = (args["x2"] as? NSNumber)?.doubleValue,
          let y2 = (args["y2"] as? NSNumber)?.doubleValue
    else {
      replyError(result, code: "invalid_args", message: "Missing drag coordinates.")
      return
    }
    let durationMs = max(1, min(2000, (args["durationMs"] as? NSNumber)?.intValue ?? 300))
    let source = CGEventSource(stateID: .hidSystemState)
    let startPoint = CGPoint(x: x1, y: y1)

    guard let moveEv = CGEvent(
      mouseEventSource: source,
      mouseType: .mouseMoved,
      mouseCursorPosition: startPoint,
      mouseButton: .left
    ), let downEv = CGEvent(
      mouseEventSource: source,
      mouseType: .leftMouseDown,
      mouseCursorPosition: startPoint,
      mouseButton: .left
    ) else {
      replyError(result, code: "execution_failed", message: "Failed to create CGEvent for drag start.")
      return
    }
    moveEv.post(tap: .cghidEventTap)
    downEv.post(tap: .cghidEventTap)

    var completed = false
    var lastPoint = startPoint
    let waitSem = DispatchSemaphore(value: 0)
    token.setWaitSemaphore(waitSem)
    defer {
      token.setWaitSemaphore(nil)
      if !completed {
        CGEvent(
          mouseEventSource: source,
          mouseType: .leftMouseUp,
          mouseCursorPosition: lastPoint,
          mouseButton: .left
        )?.post(tap: .cghidEventTap)
      }
    }

    let steps = 12
    let stepDelaySec = Double(durationMs) / 1000.0 / Double(steps)
    for i in 1...steps {
      _ = waitSem.wait(timeout: .now() + stepDelaySec)
      if token.isCancelled {
        replyError(result, code: "cancelled", message: "Drag was cancelled.")
        return
      }
      let t = Double(i) / Double(steps)
      let cur = CGPoint(x: x1 + (x2 - x1) * t, y: y1 + (y2 - y1) * t)
      lastPoint = cur
      CGEvent(
        mouseEventSource: source,
        mouseType: .leftMouseDragged,
        mouseCursorPosition: cur,
        mouseButton: .left
      )?.post(tap: .cghidEventTap)
    }

    if token.isCancelled {
      replyError(result, code: "cancelled", message: "Drag was cancelled.")
      return
    }

    guard let upEv = CGEvent(
      mouseEventSource: source,
      mouseType: .leftMouseUp,
      mouseCursorPosition: CGPoint(x: x2, y: y2),
      mouseButton: .left
    ) else {
      replyError(result, code: "execution_failed", message: "Failed to create CGEvent for drag end.")
      return
    }
    upEv.post(tap: .cghidEventTap)
    completed = true

    reply(result, nil)
  }

  private func inputType(args: [String: Any], token: NativeOpToken, result: @escaping FlutterResult) {
    if token.isCancelled {
      replyError(result, code: "cancelled", message: "Text input was cancelled.")
      return
    }
    guard ensureAccessibility(result: result) else { return }
    guard let text = args["text"] as? String else {
      replyError(result, code: "invalid_args", message: "Missing text argument.")
      return
    }
    if text.isEmpty {
      reply(result, nil)
      return
    }

    let source = CGEventSource(stateID: .hidSystemState)
    let units = Array(text.utf16)
    var chunk = [UniChar]()
    chunk.reserveCapacity(20)

    func flushChunk() {
      guard !chunk.isEmpty else { return }
      var buffer = chunk
      if let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true) {
        down.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: &buffer)
        down.post(tap: .cghidEventTap)
      }
      if let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) {
        up.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: &buffer)
        up.post(tap: .cghidEventTap)
      }
      chunk.removeAll(keepingCapacity: true)
    }

    var idx = 0
    while idx < units.count {
      if token.isCancelled {
        replyError(result, code: "cancelled", message: "Text input was cancelled.")
        return
      }
      let u = units[idx]
      if u == 0x000D { // \r
        flushChunk()
        if idx + 1 < units.count && units[idx + 1] == 0x000A {
          idx += 1
        }
        postVirtualKey(source: source, keyCode: CGKeyCode(kVK_Return), flags: [])
      } else if u == 0x000A { // \n
        flushChunk()
        postVirtualKey(source: source, keyCode: CGKeyCode(kVK_Return), flags: [])
      } else if u == 0x0009 { // \t
        flushChunk()
        postVirtualKey(source: source, keyCode: CGKeyCode(kVK_Tab), flags: [])
      } else {
        if u >= 0xD800 && u <= 0xDBFF && chunk.count >= 19 {
          flushChunk()
        }
        chunk.append(u)
        if chunk.count >= 20 {
          flushChunk()
        }
      }
      idx += 1
    }
    flushChunk()
    reply(result, nil)
  }

  private func inputKey(args: [String: Any], token: NativeOpToken, result: @escaping FlutterResult) {
    if token.isCancelled {
      replyError(result, code: "cancelled", message: "Key input was cancelled.")
      return
    }
    guard ensureAccessibility(result: result) else { return }
    guard let key = args["key"] as? String else {
      replyError(result, code: "invalid_args", message: "Missing key argument.")
      return
    }
    let modifiers = (args["modifiers"] as? [String]) ?? []

    var flags: CGEventFlags = []
    for mod in modifiers {
      switch mod {
      case "ctrl":
        flags.insert(.maskControl)
      case "alt":
        flags.insert(.maskAlternate)
      case "shift":
        flags.insert(.maskShift)
      case "meta":
        flags.insert(.maskCommand)
      default:
        break
      }
    }

    guard let mapped = lookupMacKeyCode(key) else {
      replyError(result, code: "invalid_args", message: "Unsupported macOS key: \(key)")
      return
    }
    if mapped.needsShift {
      flags.insert(.maskShift)
    }

    let source = CGEventSource(stateID: .hidSystemState)
    postVirtualKey(source: source, keyCode: mapped.code, flags: flags)
    reply(result, nil)
  }

  private func postVirtualKey(
    source: CGEventSource?,
    keyCode: CGKeyCode,
    flags: CGEventFlags
  ) {
    if let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true) {
      down.flags = flags
      down.post(tap: .cghidEventTap)
    }
    if let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) {
      up.flags = flags
      up.post(tap: .cghidEventTap)
    }
  }

  private func lookupMacKeyCode(_ key: String) -> (code: CGKeyCode, needsShift: Bool)? {
    switch key {
    case "enter": return (CGKeyCode(kVK_Return), false)
    case "tab": return (CGKeyCode(kVK_Tab), false)
    case "esc": return (CGKeyCode(kVK_Escape), false)
    case "backspace": return (CGKeyCode(kVK_Delete), false)
    case "delete": return (CGKeyCode(kVK_ForwardDelete), false)
    case "up": return (CGKeyCode(kVK_UpArrow), false)
    case "down": return (CGKeyCode(kVK_DownArrow), false)
    case "left": return (CGKeyCode(kVK_LeftArrow), false)
    case "right": return (CGKeyCode(kVK_RightArrow), false)
    case "home": return (CGKeyCode(kVK_Home), false)
    case "end": return (CGKeyCode(kVK_End), false)
    case "pageup": return (CGKeyCode(kVK_PageUp), false)
    case "pagedown": return (CGKeyCode(kVK_PageDown), false)
    case "space": return (CGKeyCode(kVK_Space), false)
    case "f1": return (CGKeyCode(kVK_F1), false)
    case "f2": return (CGKeyCode(kVK_F2), false)
    case "f3": return (CGKeyCode(kVK_F3), false)
    case "f4": return (CGKeyCode(kVK_F4), false)
    case "f5": return (CGKeyCode(kVK_F5), false)
    case "f6": return (CGKeyCode(kVK_F6), false)
    case "f7": return (CGKeyCode(kVK_F7), false)
    case "f8": return (CGKeyCode(kVK_F8), false)
    case "f9": return (CGKeyCode(kVK_F9), false)
    case "f10": return (CGKeyCode(kVK_F10), false)
    case "f11": return (CGKeyCode(kVK_F11), false)
    case "f12": return (CGKeyCode(kVK_F12), false)
    case "a": return (CGKeyCode(kVK_ANSI_A), false)
    case "b": return (CGKeyCode(kVK_ANSI_B), false)
    case "c": return (CGKeyCode(kVK_ANSI_C), false)
    case "d": return (CGKeyCode(kVK_ANSI_D), false)
    case "e": return (CGKeyCode(kVK_ANSI_E), false)
    case "f": return (CGKeyCode(kVK_ANSI_F), false)
    case "g": return (CGKeyCode(kVK_ANSI_G), false)
    case "h": return (CGKeyCode(kVK_ANSI_H), false)
    case "i": return (CGKeyCode(kVK_ANSI_I), false)
    case "j": return (CGKeyCode(kVK_ANSI_J), false)
    case "k": return (CGKeyCode(kVK_ANSI_K), false)
    case "l": return (CGKeyCode(kVK_ANSI_L), false)
    case "m": return (CGKeyCode(kVK_ANSI_M), false)
    case "n": return (CGKeyCode(kVK_ANSI_N), false)
    case "o": return (CGKeyCode(kVK_ANSI_O), false)
    case "p": return (CGKeyCode(kVK_ANSI_P), false)
    case "q": return (CGKeyCode(kVK_ANSI_Q), false)
    case "r": return (CGKeyCode(kVK_ANSI_R), false)
    case "s": return (CGKeyCode(kVK_ANSI_S), false)
    case "t": return (CGKeyCode(kVK_ANSI_T), false)
    case "u": return (CGKeyCode(kVK_ANSI_U), false)
    case "v": return (CGKeyCode(kVK_ANSI_V), false)
    case "w": return (CGKeyCode(kVK_ANSI_W), false)
    case "x": return (CGKeyCode(kVK_ANSI_X), false)
    case "y": return (CGKeyCode(kVK_ANSI_Y), false)
    case "z": return (CGKeyCode(kVK_ANSI_Z), false)
    case "0": return (CGKeyCode(kVK_ANSI_0), false)
    case "1": return (CGKeyCode(kVK_ANSI_1), false)
    case "2": return (CGKeyCode(kVK_ANSI_2), false)
    case "3": return (CGKeyCode(kVK_ANSI_3), false)
    case "4": return (CGKeyCode(kVK_ANSI_4), false)
    case "5": return (CGKeyCode(kVK_ANSI_5), false)
    case "6": return (CGKeyCode(kVK_ANSI_6), false)
    case "7": return (CGKeyCode(kVK_ANSI_7), false)
    case "8": return (CGKeyCode(kVK_ANSI_8), false)
    case "9": return (CGKeyCode(kVK_ANSI_9), false)
    case "-": return (CGKeyCode(kVK_ANSI_Minus), false)
    case "=": return (CGKeyCode(kVK_ANSI_Equal), false)
    case "+": return (CGKeyCode(kVK_ANSI_Equal), true)
    case "[": return (CGKeyCode(kVK_ANSI_LeftBracket), false)
    case "]": return (CGKeyCode(kVK_ANSI_RightBracket), false)
    case "\\": return (CGKeyCode(kVK_ANSI_Backslash), false)
    case ";": return (CGKeyCode(kVK_ANSI_Semicolon), false)
    case "'": return (CGKeyCode(kVK_ANSI_Quote), false)
    case ",": return (CGKeyCode(kVK_ANSI_Comma), false)
    case ".": return (CGKeyCode(kVK_ANSI_Period), false)
    case "/": return (CGKeyCode(kVK_ANSI_Slash), false)
    case "`": return (CGKeyCode(kVK_ANSI_Grave), false)
    case "!": return (CGKeyCode(kVK_ANSI_1), true)
    case "@": return (CGKeyCode(kVK_ANSI_2), true)
    case "#": return (CGKeyCode(kVK_ANSI_3), true)
    case "$": return (CGKeyCode(kVK_ANSI_4), true)
    case "%": return (CGKeyCode(kVK_ANSI_5), true)
    case "^": return (CGKeyCode(kVK_ANSI_6), true)
    case "&": return (CGKeyCode(kVK_ANSI_7), true)
    case "*": return (CGKeyCode(kVK_ANSI_8), true)
    case "(": return (CGKeyCode(kVK_ANSI_9), true)
    case ")": return (CGKeyCode(kVK_ANSI_0), true)
    case "_": return (CGKeyCode(kVK_ANSI_Minus), true)
    case "{": return (CGKeyCode(kVK_ANSI_LeftBracket), true)
    case "}": return (CGKeyCode(kVK_ANSI_RightBracket), true)
    case "|": return (CGKeyCode(kVK_ANSI_Backslash), true)
    case ":": return (CGKeyCode(kVK_ANSI_Semicolon), true)
    case "\"": return (CGKeyCode(kVK_ANSI_Quote), true)
    case "<": return (CGKeyCode(kVK_ANSI_Comma), true)
    case ">": return (CGKeyCode(kVK_ANSI_Period), true)
    case "?": return (CGKeyCode(kVK_ANSI_Slash), true)
    case "~": return (CGKeyCode(kVK_ANSI_Grave), true)
    default: return nil
    }
  }
}
