// Compile together with the plugin functions, replacing only its CLI entry point.
@MainActor func integration(_ pasteToDraft: Bool) async throws {
  let testApp = NSRunningApplication.current
  let anchor = ChatIdentity.capture()
  let pinned = anchor?.last
  let restore = CommandLine.arguments.contains("--restore")
  if pasteToDraft {
    guard
      let id = ProcessInfo.processInfo.environment["TEST_SESSION_ID"]
        ?? ProcessInfo.processInfo.environment["ORCA_AGENT_SESSION_ID"],
      pinned?.orcaSessionId == id
    else { throw Failure("Oturum kimliği uyuşmuyor.") }
  }
  let window = NSWindow(
    contentRect: NSRect(x: 100, y: 100, width: 360, height: 204), styleMask: .titled,
    backing: .buffered, defer: false)
  let other = NSWindow(
    contentRect: NSRect(x: 130, y: 130, width: 360, height: 204), styleMask: .titled,
    backing: .buffered, defer: false)
  for w in [other, window] {
    w.isReleasedWhenClosed = false
    w.hasShadow = false
  }
  other.title = "Pencere • arka"
  other.backgroundColor = .green
  window.title = "Pencere • TEST"
  window.backgroundColor = .systemRed
  let panel = NSView(frame: NSRect(x: 180, y: 0, width: 180, height: 204))
  panel.wantsLayer = true
  panel.layer?.backgroundColor = NSColor.systemBlue.cgColor
  window.contentView!.addSubview(panel)
  let text = NSTextField(labelWithString: "PENCERE   /   TEST")
  text.frame = NSRect(x: 50, y: 80, width: 260, height: 45)
  text.alignment = .center
  text.font = NSFont.boldSystemFont(ofSize: 24)
  text.textColor = .white
  window.contentView!.addSubview(text)
  guard let o = orca else { throw Failure("Orca çalışmıyor.") }
  if pasteToDraft {
    guard AXIsProcessTrusted(), CGPreflightPostEventAccess(), restore || composer(appRoot(o)) != nil
    else {
      throw Failure("Sohbet kutusu yok.")
    }
  }
  NSApp.activate(ignoringOtherApps: true)
  other.orderFrontRegardless()
  window.makeKeyAndOrderFront(nil)
  window.orderFrontRegardless()
  defer {
    window.orderOut(nil)
    other.orderOut(nil)
  }
  await pause(500)
  guard let id = windowID(getpid()), id == CGWindowID(window.windowNumber), testApp.isActive else {
    throw Failure("Ön pencere seçilemedi.")
  }
  let filter = try await frontFilter(getpid(), id).filter
  let img = try await screenshot(filter)
  let data = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])!
  let pb = NSPasteboard.withUniqueName()
  defer { pb.releaseGlobally() }
  guard pb.setData(data, forType: .png), let png = pb.data(forType: .png),
    let rep = NSBitmapImageRep(data: png),
    let a = rep.colorAt(x: img.width / 8, y: img.height / 4)?.usingColorSpace(.sRGB),
    let b = rep.colorAt(x: 7 * img.width / 8, y: img.height / 4)?.usingColorSpace(.sRGB),
    a.redComponent > 0.75, a.greenComponent < 0.7, b.blueComponent > 0.75, b.greenComponent < 0.7
  else { throw Failure("PNG yanlış.") }
  print(
    "PASS: front window ID, isolated pixels, PNG pasteboard roundtrip, \(img.width)×\(img.height)")
  if pasteToDraft {
    let board = NSPasteboard.general
    let old = (board.pasteboardItems ?? []).map { item in
      item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
    }
    let target = appRoot(o)
    window.orderOut(nil)
    other.orderOut(nil)
    guard ChatLayout.read()?.last == pinned, restore || composer(target) != nil else {
      throw Failure("Orca hedefi değişti.")
    }
    let change = board.changeCount
    guard board.changeCount == change else { throw Failure("Pano değişti.") }
    board.clearContents()
    guard board.setData(data, forType: .png) else { throw Failure("Pano testi başarısız.") }
    var attempts = 0
    let start = ProcessInfo.processInfo.systemUptime
    let posted = await paste(
      .current, board.changeCount, anchor,
      configure: { ui in
        guard CommandLine.arguments.contains("--delay") else { return }
        let readRealBox = ui.find
        ui.find = {
          attempts += 1
          return ProcessInfo.processInfo.systemUptime - start < 1.25 ? nil : readRealBox()
        }
      }) == .attached
    print("Verified attachment:", posted, "lookups:", attempts)
    await pause(1700)
    if board.changeCount != change, board.data(forType: .png) == data {
      board.clearContents()
      if !old.isEmpty {
        board.writeObjects(
          old.map { pairs in
            let item = NSPasteboardItem()
            for (k, v) in pairs { item.setData(v, forType: k) }
            return item
          })
      }
    }
    guard posted else { throw Failure("Taslak eki doğrulanamadı.") }
    print("Image count increased: \(posted), focus still verified: \(focused(target) != nil)")
  }
}
let testHost = NSApplication.shared
testHost.setActivationPolicy(.accessory)
Task { @MainActor in
  do {
    try await integration(CommandLine.arguments.contains("--draft"))
    exit(0)
  } catch {
    print(error.localizedDescription)
    exit(1)
  }
}
testHost.run()
