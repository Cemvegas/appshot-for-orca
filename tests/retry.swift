@MainActor func testRouting() async -> Int {
  let original = AXUIElementCreateApplication(10)
  let other = AXUIElementCreateApplication(11)
  let window = AXUIElementCreateApplication(12)
  var failures = 0
  for name in [
    "ready", "late-count", "late-metadata", "late-box", "late-focus", "late-window", "held-keys",
    "no-box", "clipboard-changed",
    "app-left", "window-changed", "different-field", "session-changed", "new-tab", "copy-only",
    "auto-recent",
    "auto-expired", "failed-paste", "no-new-field",
    "new-existing", "auto-existing", "final-window", "unconfirmed", "auto-changed", "new-reused",
  ] {
    lastField = nil
    lastChat = nil
    lastShot = nil
    var switched = false
    var ms = 0
    var pastes = 0
    var tabs = 0
    var focuses = 0
    if ["auto-recent", "auto-changed"].contains(name) {
      lastChat = Date()
      lastField = original
    }
    let visibility =
      ["late-box", "auto-recent"].contains(name) ? 1250 : name == "no-box" ? 9999 : 0
    let focus =
      ["window-changed", "late-focus", "clipboard-changed", "app-left", "different-field"].contains(
        name) ? 1100 : 0
    let ui = PasteUI(
      active: { name != "app-left" || ms < 250 },
      unchanged: { name != "clipboard-changed" || ms < 250 },
      released: { name != "held-keys" || ms >= 700 },
      window: {
        if name == "late-window" && ms < 500 { return nil }
        return switched || name == "window-changed" && ms >= 250 ? other : window
      },
      find: { ms >= visibility ? original : nil },
      focusedField: {
        if name == "different-field" && ms >= 250 { return other }
        if ["new-tab", "auto-expired", "new-existing", "auto-existing"].contains(name) && tabs > 0
          && ms >= 1000
        {
          return other
        }
        return ms >= max(focus, visibility) ? original : nil
      },
      requestFocus: { _ in focuses += 1 }, isEmpty: { _ in true },
      openTab: {
        tabs += 1
        return true
      },
      sendPaste: {
        pastes += 1
        return name != "failed-paste"
      },
      sessionValid: {
        if name == "late-metadata" && ms < 400 { return nil }
        switched = name == "final-window"
        return !["session-changed", "auto-changed"].contains(name)
      }, newSession: { ["new-tab", "auto-expired", "new-reused"].contains(name) && ms >= 1000 },
      images: { _ in name == "late-count" && ms < 300 ? nil : (name == "unconfirmed" ? 0 : pastes)
      }, now: { Double(ms) / 1000 },
      sleep: { ms += Int($0) })
    let target =
      name.hasPrefix("auto-")
      ? "auto"
      : ["new-tab", "no-new-field", "new-existing", "new-reused"].contains(name)
        ? "new" : name == "copy-only" ? "copy" : "current"
    let attachment = await routePaste(PasteMode(rawValue: target)!, ui)
    let expected = [
      "ready", "late-count", "late-metadata", "late-box", "late-focus", "late-window", "held-keys",
      "new-tab", "auto-expired",
      "auto-recent", "new-reused",
    ]
    .contains(name)
    let passed =
      attachment == (expected ? .attached : (name == "unconfirmed" ? .unconfirmed : .failed))
      && pastes == (expected || ["failed-paste", "unconfirmed"].contains(name) ? 1 : 0)
      && focuses <= 1
      && tabs
        == ([
          "new-tab", "auto-expired", "no-new-field", "new-existing", "auto-existing", "new-reused",
        ].contains(name) ? 1 : 0)
      && ms <= 4000
      && (name != "late-window" || ms >= 500)
    print(passed ? "PASS" : "FAIL", name, "\(ms)ms", "pastes=\(pastes) tabs=\(tabs)")
    if !passed { failures += 1 }
  }
  return failures
}

@MainActor final class FeedbackDesktop {
  var now = 0.0
  var results = [CaptureResult]()
  var notifications: String?
  var visible: CaptureNotice?
  var screens = [FeedbackScreen]()
  private var pending = [(TimeInterval, () -> Void)]()

  func advance(to time: TimeInterval) {
    now = time
    while let i = pending.firstIndex(where: { $0.0 <= now }) {
      pending.remove(at: i).1()
    }
  }

  func presenter(peer: FeedbackPeer? = nil) -> Feedback {
    Feedback(
      record: { self.results.append($0) },
      notifications: { self.notifications },
      show: { self.visible = $0 }, hide: { self.visible = nil },
      screens: { self.screens }, peer: peer,
      now: { Date(timeIntervalSince1970: self.now) },
      after: { self.pending.append((self.now + $0, $1)) })
  }
}

@MainActor func testDisplayFeedback() async {
  let desktop = FeedbackDesktop()
  let feedback = desktop.presenter()
  let primary = FeedbackScreen(id: 1, bounds: CGRect(x: 0, y: 0, width: 1200, height: 900),
    visible: CGRect(x: 0, y: 80, width: 1200, height: 790))
  let left = FeedbackScreen(id: 2, bounds: CGRect(x: -900, y: 0, width: 900, height: 900),
    visible: CGRect(x: -900, y: 0, width: 900, height: 870))
  let above = FeedbackScreen(id: 3, bounds: CGRect(x: 0, y: -800, width: 900, height: 800),
    visible: CGRect(x: 0, y: 940, width: 900, height: 730))
  desktop.screens = [primary, left, above]
  let source = feedback.sourceDisplay(for: CGRect(x: 20, y: -350, width: 400, height: 400))
  await routeDelivery(.current, feedback: feedback, display: source,
    copy: { 1 }, unchanged: { _ in true }) { _ in .attached }
  precondition(desktop.visible?.placement(for: CGSize(width: 68, height: 60)) ==
    CGRect(x: 416, y: 960, width: 68, height: 60))
  print("PASS: attachment feedback stays above the source display's Dock after delivery")

  await routeDelivery(.copy, feedback: feedback, display: source,
    copy: { throw Failure("Unavailable") }, unchanged: { _ in false }) { _ in
    preconditionFailure("No copy to attach")
  }
  precondition(desktop.visible?.outcome == .operationFailed && desktop.visible?.visibleFrame == above.visible)
  print("PASS: clipboard errors remain on the capture display")
  feedback.reportFailure(CaptureProblem.png, display: source)
  precondition(desktop.visible?.message == CaptureProblem.png.rawValue && desktop.visible?.visibleFrame == above.visible)
  print("PASS: a capture failure uses the same display when the window is known")

  let other = feedback.sourceDisplay(for: CGRect(x: -120, y: 0, width: 150, height: 100))
  feedback.report(.copied, display: other)
  precondition(desktop.visible?.visibleFrame == left.visible)
  desktop.screens = [primary, above]
  feedback.report(.copied, display: other)
  precondition(desktop.visible?.visibleFrame == primary.visible)
  feedback.report(.copied, display: feedback.sourceDisplay(for: .zero))
  precondition(desktop.visible?.visibleFrame == primary.visible)
  print("PASS: disconnected and unknown capture displays fall back to the primary screen")

  desktop.advance(to: 2)
  feedback.report(.attached, display: primary.id)
  desktop.advance(to: 2.5)
  feedback.report(.permissionRequired, display: above.id)
  desktop.advance(to: 8.499)
  precondition(desktop.visible?.outcome == .permissionRequired && desktop.visible?.visibleFrame == above.visible)
  desktop.advance(to: 8.5)
  precondition(desktop.visible == nil)
  feedback.report(.permissionRequired)
  var firstDone = false, latestDone = false
  feedback.whenDismissed { firstDone = true }
  desktop.advance(to: 14)
  precondition(!firstDone)
  feedback.report(.attached)
  feedback.whenDismissed { latestDone = true }
  desktop.advance(to: 14.999)
  precondition(firstDone && !latestDone && desktop.visible?.outcome == .attached)
  desktop.advance(to: 15)
  precondition(latestDone && desktop.visible == nil)
  print("PASS: long and short replacements get their full duration and finish the previous notice")
}

@MainActor func withTemporaryDirectory(_ run: (URL) async throws -> Void) async throws {
  let fs = FileManager.default
  let directory = fs.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try fs.createDirectory(at: directory, withIntermediateDirectories: false)
  defer { try? fs.removeItem(at: directory) }
  try await run(directory)
}

@MainActor func testPeerFeedback(in temp: URL) async {
  let unavailable = FeedbackDesktop().presenter(peer: FeedbackPeer(directory: temp, window: 0))
  precondition(unavailable.beginPicker()?.excludedWindowIDs.isEmpty == true,
    "A missing feedback panel must not make an invalid window ID a picker exclusion")
  unavailable.endPicker()
  let first = FeedbackDesktop(), next = FeedbackDesktop()
  let original = first.presenter(peer: FeedbackPeer(directory: temp, window: 101))
  let replacement = next.presenter(peer: FeedbackPeer(directory: temp, window: 102))
  original.report(.permissionRequired)
  precondition(first.visible?.outcome == .permissionRequired)
  let picker = replacement.beginPicker()
  precondition(picker?.allowedPickerModes == .singleWindow && picker?.excludedWindowIDs.contains(101) == true)
  precondition(original.beginPicker() == nil)
  var finished = false
  original.whenDismissed { finished = true }
  first.notifications = "errors"
  original.report(.copied)
  next.notifications = "errors"
  replacement.report(.attached)
  precondition(!finished && first.visible?.outcome == .permissionRequired && next.visible == nil)
  precondition(replacement.excludedWindows.contains(101))
  print("PASS: filtered successes leave an existing warning visible across helpers")
  next.notifications = "all"
  replacement.report(.attached)
  for _ in 0..<100 where next.visible == nil { await pause(5) }
  precondition(finished && first.visible == nil)
  replacement.endPicker()
  precondition(next.visible?.outcome == .attached)
  precondition(original.beginPicker()?.excludedWindowIDs.contains(102) == true)
  original.endPicker()
  first.advance(to: 6)
  next.advance(to: 0.999)
  precondition(next.visible?.outcome == .attached)
  next.advance(to: 1)
  precondition(next.visible == nil)
  print("PASS: a second picker excludes the first panel and replaces it before showing its own")

  original.report(.permissionRequired)
  finished = false
  original.whenDismissed { finished = true }
  var generation = 7
  replacement.report(.deliveryFailed, advice: PasteAdvice(unchanged: { generation == 7 }, needsAccessibility: false))
  // Keep the old helper busy for over a second before it processes replacement.
  for step in 1...50 { next.advance(to: 1.1 + Double(step) * 0.03) }
  generation += 1
  for _ in 0..<100 where next.visible == nil { await pause(5) }
  precondition(finished && first.visible == nil)
  precondition(next.visible?.message == "Clipboard changed. Capture the window again.",
    "A delayed handoff should show the latest warning with current clipboard guidance")
  next.advance(to: 6.599)
  precondition(next.visible?.outcome == .deliveryFailed && next.results.last?.outcome == .deliveryFailed)
  next.advance(to: 6.6)
  precondition(next.visible == nil)
  print("PASS: a delayed owner gives its replacement full duration with rechecked paste advice")

  original.report(.permissionRequired)
  replacement.report(.attached)
  let pickerHost = FeedbackDesktop()
  let chooser = pickerHost.presenter(peer: FeedbackPeer(directory: temp, window: 103))
  let selection = chooser.beginPicker()
  precondition(selection?.excludedWindowIDs.contains(101) == true, "The retiring panel is still on screen")
  let late = FeedbackDesktop()
  let listener = late.presenter(peer: FeedbackPeer(directory: temp, window: 104))
  listener.report(.attached)
  var terminated = false
  listener.whenDismissed { terminated = true }
  for _ in 0..<100 where first.visible != nil { await pause(5) }
  precondition(first.visible == nil)
  for step in 1...120 { late.advance(to: Double(step) / 5) }
  precondition(!terminated && late.visible == nil, "An active picker should delay another standalone helper")
  chooser.endPicker()
  for _ in 0..<100 where late.visible == nil { await pause(5) }
  precondition(late.visible?.outcome == .attached)
  late.advance(to: 24.999)
  precondition(late.visible?.outcome == .attached)
  late.advance(to: 25)
  precondition(terminated && late.visible == nil)
  print("PASS: the picker excludes retiring panels and a new helper waits until selection ends")

  precondition(chooser.beginPicker() != nil)
  listener.report(.permissionRequired)
  pickerHost.notifications = "errors"
  chooser.report(.copied)
  chooser.endPicker()
  late.advance(to: 26)
  precondition(late.visible == nil && pickerHost.results.last?.outcome == .copied,
    "A queued warning cannot appear for the first time after a newer muted result")
  print("PASS: a filtered result invalidates an older presentation still waiting for the picker")

  var latest: CaptureOutcome?
  let newer = Feedback(record: { latest = $0.outcome }, show: { late.visible = $0 },
    hide: { late.visible = nil }, peer: FeedbackPeer(directory: temp, window: 105))
  let older = Feedback(record: {
    latest = $0.outcome
    // A second helper finishes between the atomic write and presentation.
    newer.report(.copied)
  }, show: { first.visible = $0 }, hide: { first.visible = nil },
    peer: FeedbackPeer(directory: temp, window: 106))
  older.report(.attached)
  await pause(50) // Allow queued ownership changes to reach both helpers.
  for _ in 0..<100 where latest != .copied || first.visible != nil || late.visible == nil { await pause(5) }
  precondition(latest == .copied && first.visible == nil && late.visible?.outcome == latest,
    "Concurrent capture publication must leave Last capture and the visible result in agreement")
  print("PASS: overlapping capture publication keeps Last capture and the newest notice in agreement")
}

@MainActor func testSuccessFeedback() async {
  let desktop = FeedbackDesktop()
  let feedback = desktop.presenter()
  let box = AXUIElementCreateApplication(10)
  let window = AXUIElementCreateApplication(12)
  var pastes = 0
  let ui = PasteUI(
    active: { true }, unchanged: { true }, released: { true }, window: { window },
    find: { box }, focusedField: { box }, requestFocus: { _ in }, isEmpty: { _ in true },
    openTab: { false }, sendPaste: { pastes += 1; return true }, sessionValid: { true },
    newSession: { false }, images: { _ in desktop.now >= 0.16 ? pastes : 0 },
    now: { desktop.now }, sleep: { ms in
      precondition(desktop.visible == nil && desktop.results.isEmpty)
      desktop.advance(to: desktop.now + Double(ms) / 1000)
    })
  await routeDelivery(.current, feedback: feedback, copy: { 1 }, unchanged: { _ in true }) {
    _ in await routePaste(.current, ui)
  }
  precondition(pastes == 1 && desktop.results.count == 1)
  precondition(desktop.results[0].outcome == .attached)
  precondition(desktop.results[0].timestamp == Date(timeIntervalSince1970: 0.16))
  precondition(desktop.visible?.icon.name == "checkmark.circle.fill" && desktop.visible?.icon.color == .systemGreen)
  precondition(desktop.visible?.icon.description == "Screenshot attached" && desktop.visible?.message == nil)
  desktop.advance(to: 1.159)
  precondition(desktop.visible != nil)
  desktop.advance(to: 1.16)
  precondition(desktop.visible == nil)
  print("PASS: green check for one second only after draft confirmation")

  let clipboard = FeedbackDesktop()
  var copies = 0
  await routeDelivery(.copy, feedback: clipboard.presenter(), copy: {
    copies += 1
    return 2
  }, unchanged: { _ in true }) { _ in
    preconditionFailure("Clipboard only must never attempt delivery to Orca")
  }
  precondition(copies == 1 && clipboard.results.map(\.outcome) == [.copied])
  precondition(clipboard.visible?.icon.name == "doc.on.clipboard.fill" && clipboard.visible?.icon.color == .systemBlue)
  precondition(clipboard.visible?.icon.description == "Screenshot copied")
  clipboard.advance(to: 1.499)
  precondition(clipboard.visible != nil)
  clipboard.advance(to: 1.5)
  precondition(clipboard.visible == nil)
  print("PASS: Clipboard only shows a blue clipboard for 1.5 seconds and skips Orca")

  let noCopy = FeedbackDesktop()
  await routeDelivery(.copy, feedback: noCopy.presenter(),
    copy: { throw Failure("Clipboard unavailable") }, unchanged: { _ in true }
  ) { _ in preconditionFailure("No image to paste") }
  precondition(noCopy.results.map(\.outcome) == [.operationFailed], "report the clipboard failure")
  noCopy.advance(to: 3.999)
  precondition(noCopy.visible?.message == "Couldn’t copy to the clipboard. Capture the window again.")
  noCopy.advance(to: 4)
  precondition(noCopy.visible == nil)

  for outcome in [CaptureOutcome.deliveryFailed, .unconfirmed, .clipboardChanged] {
    let failed = FeedbackDesktop()
    await routeDelivery(.current, feedback: failed.presenter(), copy: { 3 },
      unchanged: { _ in outcome != .clipboardChanged }
    ) { _ in outcome == .unconfirmed ? .unconfirmed : .failed
    }
    precondition(failed.results.map(\.outcome) == [outcome])
    precondition(failed.visible?.outcome != .attached && failed.visible?.outcome != .copied)
  }
  precondition(!CaptureOutcome.attached.isProblem && !CaptureOutcome.copied.isProblem)
  for problem in [CaptureOutcome.deliveryFailed, .unconfirmed, .clipboardChanged, .operationFailed, .permissionRequired] {
    precondition(problem.isProblem)
    precondition(problem.duration == (problem == .permissionRequired ? 6 : 4))
  }
  print("PASS: failed and uncertain deliveries never signal success")

  var retained: CaptureResult?
  let unavailable = Feedback(
    record: { retained = $0 },
    show: { _ in throw Failure("No display") }, hide: {})
  copies = 0
  pastes = 0
  let outcome = await routeDelivery(.current, feedback: unavailable, copy: {
    copies += 1
    return 4
  }, unchanged: { _ in true }) { _ in
    pastes += 1
    return .attached
  }
  precondition(copies == 1 && pastes == 1 && outcome == .attached && retained?.outcome == outcome)
  print("PASS: a failed overlay preserves the result without repeating delivery")
}

@MainActor func testLastCapture(in dir: URL) async throws {
  let fs = FileManager.default
  var now = Date(timeIntervalSince1970: 1_760_000_000)
  let feedback = Feedback(
    record: { try $0.save(in: dir) }, show: { _ in }, hide: {}, now: { now },
    after: { _, _ in })
  feedback.report(.attached)
  now.addTimeInterval(1.25)
  feedback.report(.unconfirmed)
  let files = try fs.contentsOfDirectory(atPath: dir.path)
  precondition(files == ["last-capture.json"])
  let data = try Data(contentsOf: dir.appendingPathComponent(files[0]))
  let record = try JSONSerialization.jsonObject(with: data) as? NSDictionary
  precondition(record == ["outcome": "unconfirmed", "timestamp": 1_760_000_001_250])
  print("PASS: only the latest capture code and time are retained")

  try fs.removeItem(at: dir)
  var copies = 0, pastes = 0
  let result = await routeDelivery(.current, feedback: feedback, copy: {
    copies += 1
    return 4
  }, unchanged: { _ in true }) { _ in
    pastes += 1
    return .unconfirmed
  }
  precondition(copies == 1 && pastes == 1 && result == .unconfirmed)
  print("PASS: a failed save cannot retry or promote an unconfirmed delivery")
}

@MainActor func testClipboardReplacement() async {
  for mode in [PasteMode.current, .copy] {
    let desktop = FeedbackDesktop()
    var attempts = 0
    await routeDelivery(mode, feedback: desktop.presenter(), copy: { 7 }, unchanged: { $0 == 8 }) {
      _ in attempts += 1; return .attached
    }
    precondition(attempts == 0 && desktop.results.map(\.outcome) == [.clipboardChanged],
      "Replacement after writing the image must stop delivery")
    precondition(desktop.visible?.message == "Clipboard changed. Capture the window again.")
  }
  print("PASS: a new generation after the write prevents delivery and manual paste advice")
}

@MainActor func testStalePasteAdvice() async {
  for authorized in [true, false] {
    let desktop = FeedbackDesktop()
    desktop.notifications = "errors"
    let feedback = desktop.presenter()
    var generation = 1
    var attempts = 0
    await routeDelivery(.current, feedback: feedback, copy: { generation },
      unchanged: { $0 == generation }, hasAccessibility: { authorized }
    ) { _ in attempts += 1; return .failed }
    precondition(desktop.visible?.message?.contains("⌘V") == true)
    desktop.advance(to: 1)
    await routeDelivery(.copy, feedback: feedback, copy: { generation += 1; return generation },
      unchanged: { $0 == generation }
    ) { _ in preconditionFailure("Unexpected paste") }
    desktop.advance(to: 1.2)
    let updated = desktop.visible?.message ?? ""
    precondition(!updated.contains("⌘V") && updated.contains("Clipboard changed"), "Stale paste advice")
    precondition(authorized || updated.contains("Accessibility"))
    let duration = authorized ? 4.0 : 6.0
    desktop.advance(to: duration - 0.001)
    precondition(desktop.visible?.message == updated)
    desktop.advance(to: duration)
    precondition(desktop.visible == nil && attempts == 1 && generation == 2)
    precondition(desktop.results.map(\.outcome) == [authorized ? .deliveryFailed : .permissionRequired, .copied])
  }
  print("PASS: filtered copies invalidate paste advice without restarting feedback or repeating delivery")
}

@MainActor func testDeliveryWarnings() async {
  let box = AXUIElementCreateApplication(10)
  let window = AXUIElementCreateApplication(12)
  struct Conditions {
    var pastePosted = true
    var sameChat = true
    var clipboardChangesAtPaste: Int?
    var accessibility = true
  }
  let cases: [(String, Conditions, CaptureOutcome, String, Int)] = [
    ("failed-paste", Conditions(pastePosted: false), .deliveryFailed,
      "Couldn’t attach. Press ⌘V in the intended chat.", 1),
    ("chat-changed", Conditions(sameChat: false), .deliveryFailed,
      "Couldn’t attach. Press ⌘V in the intended chat.", 0),
    ("clipboard-changed", Conditions(clipboardChangesAtPaste: 0), .clipboardChanged,
      "Clipboard changed. Capture the window again.", 0),
    ("unconfirmed", Conditions(), .unconfirmed, "Check the draft before pasting again.", 1),
    ("changed-after-paste", Conditions(clipboardChangesAtPaste: 1, accessibility: false), .unconfirmed,
      "Check the draft before pasting again.", 1),
  ]
  for (name, input, expected, message, attempts) in cases {
    let desktop = FeedbackDesktop()
    var pastes = 0
    func unchanged(_ change: Int) -> Bool {
      change == 7 && pastes < (input.clipboardChangesAtPaste ?? .max)
    }
    await routeDelivery(.current, feedback: desktop.presenter(), copy: { 7 },
      unchanged: unchanged, hasAccessibility: { input.accessibility }
    ) { change in
      let ui = PasteUI(
        active: { true }, unchanged: { unchanged(change) }, released: { true }, window: { window },
        find: { box }, focusedField: { box }, requestFocus: { _ in }, isEmpty: { _ in true },
        openTab: { false }, sendPaste: { pastes += 1; return input.pastePosted },
        sessionValid: { input.sameChat }, newSession: { false }, images: { _ in 0 },
        now: { desktop.now },
        sleep: { desktop.advance(to: desktop.now + Double($0) / 1000) })
      return await routePaste(.current, ui)
    }
    precondition(pastes == attempts && desktop.results.map(\.outcome) == [expected], name)
    precondition(desktop.visible?.icon.name == "exclamationmark.triangle.fill", name)
    precondition(desktop.visible?.icon.description == "Warning", name)
    precondition(desktop.visible?.outcome == expected && expected.isProblem, name)
    let reported = desktop.now
    desktop.advance(to: reported + 3.999)
    precondition(desktop.visible?.message == message, name)
    desktop.advance(to: reported + 4)
    precondition(desktop.visible == nil, name)
    print("PASS:", name, "shows one four-second warning:", message)
  }
}

@MainActor func testNotificationModes() {
  let problems: [CaptureOutcome] = [
    .deliveryFailed, .unconfirmed, .clipboardChanged, .operationFailed, .permissionRequired
  ]
  let all = CaptureOutcome.allCases
  let modes: [(String?, [CaptureOutcome])] = [
    (nil, all), ("errors", problems), ("off", []), ("all", all), ("legacy", all)
  ]
  let desktop = FeedbackDesktop()
  let feedback = desktop.presenter()
  for (mode, shown) in modes {
    desktop.notifications = mode
    for outcome in all {
      let previous = desktop.results.count
      feedback.report(outcome)
      precondition(desktop.results.count == previous + 1 && desktop.results.last?.outcome == outcome)
      precondition(desktop.visible?.outcome == (shown.contains(outcome) ? outcome : nil),
        "Unexpected notification for \(outcome) with \(mode ?? "missing") setting")
      desktop.advance(to: desktop.now + 6)
    }
  }
  for mode in ["errors", "off", "all"] {
    desktop.notifications = mode
    let previous = desktop.results.count
    feedback.shortcutDisableFailed()
    precondition(desktop.results.count == previous)
    precondition(desktop.visible?.outcome == (mode == "off" ? nil : .operationFailed),
      "Unexpected shortcut warning with \(mode) setting")
    desktop.advance(to: desktop.now + 4)
  }
  print("PASS: non-capture errors respect notification settings without updating Last capture")
  print("PASS: live notification modes filter all outcomes without skipping Last capture")
}

@MainActor func testDeniedAccessibility() async {
  for sameImage in [true, false] {
    let desktop = FeedbackDesktop()
    await routeDelivery(.current, feedback: desktop.presenter(),
      copy: { 72 }, unchanged: { sameImage && $0 == 72 }, hasAccessibility: { false }
    ) { _ in .failed }
    precondition(desktop.results.map(\.outcome) == [.permissionRequired])
    desktop.advance(to: 5.999)
    let message = desktop.visible?.message ?? ""
    precondition(message.contains("System Settings → Privacy & Security → Accessibility"))
    precondition(message.contains("⌘V in the intended chat") == sameImage)
    precondition(message.contains("Clipboard changed") != sameImage)
    desktop.advance(to: 6)
    precondition(desktop.visible == nil)
  }
  print("PASS: denied Accessibility shows one six-second warning with safe recovery")
}

@MainActor func testCaptureFailures() {
  let cancelled = FeedbackDesktop()
  let feedback = cancelled.presenter()
  feedback.report(.attached)
  cancelled.advance(to: 2)
  feedback.reportFailure(CancellationError())
  precondition(cancelled.visible == nil && cancelled.results.map(\.outcome) == [.attached])
  print("PASS: cancelling text preview is silent and retains Last capture")

  feedback.shortcutDisableFailed()
  cancelled.advance(to: 5.999)
  precondition(cancelled.visible?.message == "Couldn’t disable the shortcut. Try again in the AppShot panel.")
  precondition(cancelled.results.map(\.outcome) == [.attached])
  cancelled.advance(to: 6)
  precondition(cancelled.visible == nil)
  print("PASS: failing to disable the shortcut warns for four seconds and retains Last capture")

  let unknown = Failure("Private title and draft text")
  let problems: [(Error, CaptureProblem, String)] = [
    (unknown, .capture, "Couldn’t capture the window. Select it again and retry."),
    (unknown, .picker, "Couldn’t open the window picker. Choose a window again."),
    (CaptureProblem.windowMissing, .capture, "Window not found. Bring it to the front and try again."),
    (CaptureProblem.windowChanged, .capture, "The window changed. Select it again and retry."),
    (CaptureProblem.png, .capture, "Couldn’t create a PNG. Capture a smaller window."),
    (CaptureProblem.text, .capture, "The text didn’t fit. Try again with Image only."),
  ]
  for (error, fallback, message) in problems {
    let desktop = FeedbackDesktop()
    desktop.presenter().reportFailure(error, fallback: fallback)
    precondition(desktop.results.map(\.outcome) == [.operationFailed])
    desktop.advance(to: 3.999)
    precondition(desktop.visible?.message == message)
    desktop.advance(to: 4)
    precondition(desktop.visible == nil)
  }
  print("PASS: picker, window and image failures give four seconds of guidance without raw diagnostics")

  let screen = FeedbackDesktop()
  screen.presenter().reportFailure(SCStreamError(.userDeclined))
  precondition(screen.results.map(\.outcome) == [.permissionRequired])
  screen.advance(to: 5.999)
  let notice = screen.visible?.message ?? ""
  precondition(notice.contains("System Settings → Privacy & Security → Screen & System Audio Recording"))
  precondition(!notice.contains("⌘V"))
  screen.advance(to: 6)
  precondition(screen.visible == nil)
  print("PASS: screen access denial names the permission for six seconds without suggesting paste")
}

@MainActor func testCaptureEntries() async {
  let cases: [(CaptureOutcome, TimeInterval)] = [
    (.attached, 1), (.copied, 1.5), (.deliveryFailed, 4), (.unconfirmed, 4),
    (.clipboardChanged, 4), (.operationFailed, 4), (.permissionRequired, 6),
  ]
  let image = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
  let node = AXUIElementCreateApplication(10)
  let pinned = ChatIdentity.Pinned(window: node, anchor: nil, selected: node, input: node, nodes: [node])
  enum Entry { case shortcut, picker, standalone }
  for entry in [Entry.shortcut, .picker, .standalone] {
    for (outcome, duration) in cases {
      let desktop = FeedbackDesktop()
      let source = CGRect(x: 100, y: 0, width: 100, height: 100)
      desktop.screens = [FeedbackScreen(id: 1, bounds: .zero, visible: .zero),
        FeedbackScreen(id: 2, bounds: source, visible: source)]
      let feedback = desktop.presenter()
      let settings: [String: Any] = ["target": outcome == .copied ? "copy" : "new", "text": true]
      var exited = false, copies = 0, attempts = 0
      let io = DeliveryIO(copy: { data in
        copies += 1
        precondition(NSBitmapImageRep(data: data)?.pixelsWide == 4)
        if outcome == .operationFailed { throw Failure("Copy failed") }
        return 7
      }, unchanged: { $0 == 7 && outcome != .clipboardChanged },
      hasAccessibility: { outcome != .permissionRequired }, attach: { target, change, destination in
        attempts += 1
        precondition(target == .new && change == 7 && destination?.selected == node)
        if outcome == .unconfirmed { return .unconfirmed }
        return outcome == .attached ? .attached : .failed
      })
      if entry == .shortcut {
        await Listener.captureShortcut(settings: settings, pinned: pinned, feedback: feedback, io: io) {
          display, includeText in
          precondition(includeText)
          display = feedback.sourceDisplay(for: source)
          return (image, nil)
        }
      } else {
        let picker = PickerSession(feedback: feedback, settings: settings, capture: { pinned },
          standalone: entry == .standalone, terminate: { exited = true })!
        await picker.selectedWindow(io: io) { display in
          display = feedback.sourceDisplay(for: source)
          return image
        }
      }
      let skip = [CaptureOutcome.copied, .operationFailed, .clipboardChanged].contains(outcome)
      precondition(copies == 1 && attempts == (skip ? 0 : 1))
      precondition(desktop.results.map(\.outcome) == [outcome])
      desktop.advance(to: duration - 0.001)
      precondition(!exited && desktop.visible?.outcome == outcome && desktop.visible?.visibleFrame == source)
      desktop.advance(to: duration)
      precondition(exited == (entry == .standalone) && desktop.visible == nil)
    }
  }
  print("PASS: shortcut and picker share delivery settings, source display and duration. Only standalone exits")
}

@MainActor func testPickerStartFailure() async {
  for muted in [true, false] {
    let desktop = FeedbackDesktop()
    desktop.notifications = muted ? "off" : "all"
    var exited = false
    await withCheckedContinuation { done in
      let picker = PickerSession(feedback: desktop.presenter(), settings: [:], capture: { nil },
        standalone: true, terminate: { exited = true }, finished: { done.resume() })!
      picker.contentSharingPickerStartDidFailWithError(Failure("Picker failed"))
    }
    precondition(desktop.results.map(\.outcome) == [.operationFailed])
    if muted {
      precondition(exited && desktop.visible == nil)
    } else {
      desktop.advance(to: 3.999)
      precondition(!exited && desktop.visible?.message == "Couldn’t open the window picker. Choose a window again.")
      desktop.advance(to: 4)
      precondition(exited && desktop.visible == nil)
    }
  }
  print("PASS: standalone picker failure exits immediately when muted and after four seconds otherwise")
}

@MainActor func testPickerRetry(in temp: URL) async {
  let desktop = FeedbackDesktop()
  let feedback = desktop.presenter(peer: FeedbackPeer(directory: temp, window: 501))
  let retry = desktop.presenter(peer: FeedbackPeer(directory: temp, window: 502))
  let node = AXUIElementCreateApplication(10)
  let pinned = ChatIdentity.Pinned(window: node, anchor: nil, selected: node, input: node, nodes: [node])
  var exited = false
  let picker = PickerSession(feedback: feedback, settings: [:], capture: { pinned },
    standalone: true, terminate: { exited = true })!
  await picker.complete { destination in
    precondition(destination?.selected == node)
    await picker.complete()
    precondition(!exited && retry.beginPicker() == nil, "Late cancellation interrupted delivery")
    await routeDelivery(.copy, feedback: feedback, copy: { 1 }, unchanged: { _ in true }) {
      _ in preconditionFailure("Unexpected paste")
    }
  }
  var cancelled = false
  let second = PickerSession(feedback: retry, settings: [:], capture: { nil },
    standalone: true, terminate: { cancelled = true })!
  await second.complete()
  await picker.complete { _ in preconditionFailure("Duplicate selection") }
  precondition(cancelled && !exited && desktop.results.map(\.outcome) == [.copied])
  desktop.advance(to: 1.499)
  precondition(!exited && desktop.visible?.outcome == .copied)
  desktop.advance(to: 1.5)
  precondition(exited && desktop.visible == nil)
  print("PASS: a second picker can cancel silently during copy feedback, never during delivery")
}

Task { @MainActor in
  try! await withTemporaryDirectory(testPickerRetry)
  await testCaptureEntries()
  await testPickerStartFailure()
  await testDisplayFeedback()
  try! await withTemporaryDirectory(testPeerFeedback)
  testCaptureFailures()
  await testDeniedAccessibility()
  testNotificationModes()
  await testClipboardReplacement()
  await testStalePasteAdvice()
  await testDeliveryWarnings()
  try! await withTemporaryDirectory(testLastCapture)
  await testSuccessFeedback()
  exit(await testRouting() == 0 ? 0 : 1)
}
RunLoop.main.run()
