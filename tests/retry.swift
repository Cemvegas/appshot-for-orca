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
    let ok = await routePaste(PasteMode(rawValue: target)!, ui)
    let expected = [
      "ready", "late-count", "late-metadata", "late-box", "late-focus", "late-window", "held-keys",
      "new-tab", "auto-expired",
      "auto-recent", "new-reused",
    ]
    .contains(name)
    let passed =
      ok == expected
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
Task { @MainActor in exit(await testRouting() == 0 ? 0 : 1) }
RunLoop.main.run()
