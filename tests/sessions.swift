func verifySessions() {
  let a = "11111111-1111-4111-8111-111111111111"
  let b = "22222222-2222-4222-8222-222222222222"
  func tab(_ id: String, _ name: String) -> LayoutTab {
    LayoutTab(
      id: "structured-agent-session-" + id, entityId: id, contentType: "agent-session",
      groupId: "group", label: name, customLabel: nil)
  }
  let first = tab(a, "One")
  let second = tab(b, "Two")
  let file = LayoutTab(
    id: "readme", entityId: "readme", contentType: "editor", groupId: "group", label: "README",
    customLabel: nil)
  func layout(_ active: LayoutTab, _ history: [LayoutTab], _ workspace: String = "work")
    -> ChatLayout
  {
    ChatLayout(
      workspace: workspace,
      group: LayoutGroup(
        id: "group", activeTabId: active.id, tabOrder: [first.id, second.id, file.id],
        recentTabIds: history.map { $0.id }), tabs: [first, second, file])
  }
  func screen(_ selected: Int, _ titles: [String] = ["One", "Two", "README"]) -> [VisibleTab] {
    titles.enumerated().map {
      VisibleTab(
        node: AXUIElementCreateApplication(12), title: $0.element, selected: $0.offset == selected)
    }
  }
  let aa = layout(first, [second, first])
  let bb = layout(second, [first, second])
  let editor = layout(file, [first, second, file])
  let pin = bb.last!
  precondition(aa.last?.orcaSessionId == a && pin.orcaSessionId == b)
  precondition(editor.last == pin)
  precondition(ChatIdentity.resolve(pin, editor, screen(2), requested: false) == .select(1))
  precondition(ChatIdentity.resolve(pin, editor, screen(2), requested: true) == .waiting)
  precondition(ChatIdentity.resolve(pin, bb, screen(1), requested: true) == .ready)
  precondition(ChatIdentity.resolve(pin, aa, screen(0), requested: false) == .wrong)
  precondition(ChatIdentity.resolve(pin, bb, screen(0), requested: false) == .waiting)
  precondition(
    ChatIdentity.resolve(pin, bb, screen(1, ["Two", "Two", "README"]), requested: false) == .waiting)
  precondition(
    ChatIdentity.resolve(
      pin, layout(second, [second], "other"), screen(1), requested: false) == .wrong)
  precondition(layout(file, [file]).last == nil)
  let nodes = (20...23).map { AXUIElementCreateApplication(Int32($0)) }
  let anchor = ChatIdentity.Anchor(window: nodes[0], layout: bb, nodes: Array(nodes.prefix(3)))
  func visible(_ titles: [String], _ selected: Int) -> [VisibleTab] {
    titles.enumerated().map {
      VisibleTab(node: nodes[$0.offset], title: $0.element, selected: $0.offset == selected)
    }
  }
  let translated = visible(["One", "İki", "README"], 1)
  let localized = ChatIdentity.pin(window: nodes[0], tabs: translated, layout: bb, input: nodes[1])!
  precondition(localized.anchor == nil)
  precondition(localized.verify(bb, translated, nodes[1]) == .confirmed)
  precondition(localized.verify(bb, translated, nodes[2]) == .lost)
  precondition(localized.verify(aa, translated, nodes[1]) != .confirmed)
  precondition(
    localized.verify(layout(second, [second], "other"), translated, nodes[1]) != .confirmed)
  print("PASS: localized current chat title requires stable composer and session")
  // A fork of the active chat is displayed as "Fork: <title>" while the database
  // stores the plain title; identity checks must still match the decorated tab.
  let forked = visible(["One", "Fork: Two", "README"], 1)
  precondition(ChatIdentity.resolve(pin, bb, forked, requested: true) == .ready)
  precondition(ChatIdentity.agrees(bb, forked))
  let forkAnchor = ChatIdentity.Anchor(window: nodes[0], layout: bb, nodes: Array(nodes.prefix(3)))
  precondition(forkAnchor.matches(bb, forked))
  precondition(
    ChatIdentity.resolve(pin, bb, visible(["One", "Forked Two", "README"], 1), requested: true)
      == .waiting)
  precondition(!ChatIdentity.agrees(bb, visible(["One", "Forked Two", "README"], 1)))
  print("PASS: fork-decorated chat title stays verifiable, other prefixes do not")
  let old = visible(["One", "Two", "README"], 1)
  precondition(anchor.matches(bb, old))
  precondition(!anchor.matches(bb, screen(1)))  // same titles, replaced AX objects
  precondition(anchor.addedChat(bb, old) == nil)
  let third = tab("33333333-3333-4333-8333-333333333333", "Two")
  let added = ChatLayout(
    workspace: "work",
    group: LayoutGroup(
      id: "group", activeTabId: third.id,
      tabOrder: bb.group.tabOrder + [third.id], recentTabIds: nil), tabs: bb.tabs + [third])
  let fresh = visible(["One", "Two", "README", "Two"], 3)
  let pending = ChatIdentity.pin(window: nodes[0], tabs: fresh, layout: bb, input: nodes[1])!
  precondition(pending.anchor == nil)
  precondition(pending.verify(bb, fresh, nodes[1]) == .undetermined)
  precondition(pending.verify(added, fresh, nodes[1]) == .confirmed)
  precondition(pending.verify(added, fresh, nodes[2]) == .lost)
  precondition(
    pending.verify(added, visible(["One", "Two", "README", "Two"], 1), nodes[1]) == .lost)
  precondition(
    pending.verify(
      added, screen(3, ["One", "Two", "README", "Two"]), nodes[1]) == .lost)
  let loading = ChatIdentity.pin(window: nodes[0], tabs: fresh, layout: nil, input: nil)!
  precondition(loading.verify(nil, fresh, nodes[1]) == .undetermined)
  precondition(loading.verify(added, fresh, nodes[1]) == .confirmed)
  print("PASS: delayed workspace state and late composer without retargeting")
  let duplicateAnchor = ChatIdentity.Anchor(window: nodes[0], layout: added, nodes: nodes)
  let direct = ChatIdentity.Pinned(
    window: nodes[0], anchor: duplicateAnchor, selected: nodes[3], input: nodes[1], nodes: nodes)
  precondition(direct.verify(added, fresh, nil) == .confirmed)
  var redrawn = fresh
  redrawn[0] = VisibleTab(node: AXUIElementCreateApplication(44), title: "One", selected: false)
  precondition(direct.verify(added, redrawn, nil) == .confirmed)
  precondition(direct.verify(nil, redrawn, nodes[1]) == .lost)
  precondition(direct.verify(added, visible(["Changed", "Two", "README", "Two"], 3), nil) == .confirmed)
  precondition(
    direct.verify(added, visible(["One", "Two", "README", "Other"], 3), nil) == .lost)
  precondition(direct.verify(nil, fresh, nodes[1]) == .confirmed)
  precondition(direct.verify(nil, fresh, nodes[2]) == .lost)
  precondition(direct.verify(nil, visible(["One", "Two", "README", "Two"], 1), nodes[1]) == .lost)
  precondition(direct.verify(added, screen(3, ["One", "Two", "README", "Two"]), nodes[1]) == .lost)
  let offline = ChatIdentity.Pinned(
    window: nodes[0], anchor: nil, selected: nodes[3], input: nodes[1], nodes: nodes)
  precondition(offline.verify(nil, fresh, nodes[1]) == .confirmed)
  // No anchor means the UI-only path: a missing composer is "undetermined"
  // (retry), not a hard loss. This is the path production uses for offline pins.
  precondition(offline.verify(nil, fresh, nil) == .undetermined)
  print("PASS: selected same-title chat, unavailable layout, changed selection and composer")
  precondition(duplicateAnchor.matches(added, fresh))
  precondition(ChatIdentity.resolve(added.last!, added, fresh, requested: false) == .ready)
  precondition(
    ChatIdentity.resolve(
      added.last!, added, visible(["One", "Two", "README", "Two"], 1), requested: true)
      == .waiting)
  precondition(ChatIdentity.resolve(pin, added, fresh, requested: true) == .wrong)
  precondition(anchor.addedChat(added, fresh)?.orcaSessionId == third.entityId)
  precondition(anchor.addedChat(added, visible(["One", "Two", "README", "Two"], 1)) == nil)
  precondition(anchor.addedChat(added, screen(3, ["One", "Two", "README", "Two"])) == nil)
  print("PASS: new session delta, stale AX replacement, duplicate new title")
  print(
    "PASS: session routing, history, tab restore, duplicate titles, stale selection, workspace change"
  )
}
verifySessions()

func verifyListenerSession() throws {
  let fs = FileManager.default
  let root = fs.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try fs.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? fs.removeItem(at: root) }
  let marker = root.appendingPathComponent("preferences/shortcut-disabled")
  let listener = ListenerSession(directory: root, disabled: marker)
  let source = root.appendingPathComponent("Pencere.swift")
  try Data().write(to: source)
  // Simulate an old listener with just a PID, then a listener of this build.
  try String(getpid()).write(to: listener.file, atomically: true, encoding: .utf8)
  precondition(!listener.current(source.path))
  try listener.claim(source.path, worker: getppid())
  precondition(listener.mine && listener.current(source.path) && listener.current(nil))
  precondition(!listener.current(source.path, worker: getpid()))
  precondition(!listener.current("/other/plugin/Pencere.swift"))
  try fs.removeItem(at: source)
  precondition(!listener.current(source.path))
  try Data().write(to: source)
  try String(getppid()).write(to: listener.file, atomically: true, encoding: .utf8)
  precondition(!listener.current(source.path))
  try "\(getppid())\n\(getppid())\n\(source.path)".write(
    to: listener.origin, atomically: true, encoding: .utf8)
  precondition(!listener.current(source.path))
  let staleClaim = try listener.claim(source.path, worker: getppid(), expectedOwner: String(getpid()))
  precondition(!staleClaim && listener.owner == String(getppid()))
  try listener.disable(from: .menu)
  precondition(!fs.fileExists(atPath: marker.path))
  try listener.release()
  precondition(listener.owner == String(getppid()))
  try listener.claim(source.path, worker: getppid())
  try listener.release()
  precondition(listener.owner == nil && !fs.fileExists(atPath: marker.path))
  try listener.claim(source.path, worker: getppid())
  try listener.disable(from: .menu)
  precondition(listener.owner == nil && fs.fileExists(atPath: marker.path))
  let lateClaim = try listener.claim(source.path, worker: getppid(), expectedOwner: "")
  precondition(!lateClaim && listener.owner == nil)
  try listener.enable()
  let enabled = try listener.claim(source.path, worker: getppid(), expectedOwner: "")
  precondition(enabled && listener.mine)
  try listener.release()
  print("PASS: listener requires the same executable and plugin source, and releases only its own PID")

  // An unreadable owner must not look like an empty session or a successful menu action.
  try Data([0xff]).write(to: listener.file)
  do {
    try listener.disable(from: .menu)
    preconditionFailure("menu silently ignored an unreadable session")
  } catch {
    precondition(!fs.fileExists(atPath: marker.path))
  }
  do {
    try listener.claim(source.path, worker: getppid(), expectedOwner: "")
    preconditionFailure("claim ignored an unreadable session")
  } catch {
    let data = try Data(contentsOf: listener.file)
    precondition(data == Data([0xff]))
  }
  print("PASS: unreadable ownership fails explicitly without changing the preference or PID")

  // With either lock order the user wins: reject the claim, or revoke it.
  try listener.disable(from: .worker)
  for _ in 0..<32 {
    try listener.enable()
    DispatchQueue.concurrentPerform(iterations: 2) { index in
      if index == 0 {
        try! listener.claim(source.path, worker: getppid(), expectedOwner: "")
      } else {
        try! listener.disable(from: .worker)
      }
    }
    precondition(fs.fileExists(atPath: marker.path) && !fs.fileExists(atPath: listener.file.path))
    let restart = try listener.claim(source.path, worker: getppid(), expectedOwner: "")
    precondition(!restart)
  }
  print("PASS: concurrent worker disable and native claim always leave the shortcut disabled")
}
try verifyListenerSession()
