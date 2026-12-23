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
  precondition(matchSession(pin, editor, screen(2), requested: false) == .select(1))
  precondition(matchSession(pin, editor, screen(2), requested: true) == .waiting)
  precondition(matchSession(pin, bb, screen(1), requested: true) == .ready)
  precondition(matchSession(pin, aa, screen(0), requested: false) == .wrong)
  precondition(matchSession(pin, bb, screen(0), requested: false) == .waiting)
  precondition(
    matchSession(pin, bb, screen(1, ["Two", "Two", "README"]), requested: false) == .waiting)
  precondition(
    matchSession(pin, layout(second, [second], "other"), screen(1), requested: false) == .wrong)
  precondition(layout(file, [file]).last == nil)
  let nodes = (20...23).map { AXUIElementCreateApplication(Int32($0)) }
  let anchor = CaptureAnchor(window: nodes[0], layout: bb, nodes: Array(nodes.prefix(3)))
  func visible(_ titles: [String], _ selected: Int) -> [VisibleTab] {
    titles.enumerated().map {
      VisibleTab(node: nodes[$0.offset], title: $0.element, selected: $0.offset == selected)
    }
  }
  let translated = visible(["One", "İki", "README"], 1)
  let localized = CaptureSnapshot.pin(window: nodes[0], tabs: translated, layout: bb, input: nodes[1])!
  precondition(localized.anchor == nil)
  precondition(localized.pendingSelection(translated, bb, nodes[1]) == true)
  precondition(localized.pendingSelection(translated, bb, nodes[2]) == false)
  precondition(localized.pendingSelection(translated, aa, nodes[1]) != true)
  precondition(localized.pendingSelection(translated, layout(second, [second], "other"), nodes[1]) != true)
  print("PASS: localized current chat title requires stable composer and session")
  // A fork of the active chat is displayed as "Fork: <title>" while the database
  // stores the plain title; identity checks must still match the decorated tab.
  let forked = visible(["One", "Fork: Two", "README"], 1)
  precondition(matchSession(pin, bb, forked, requested: true) == .ready)
  precondition(CaptureSnapshot.agrees(bb, forked))
  let forkAnchor = CaptureAnchor(window: nodes[0], layout: bb, nodes: Array(nodes.prefix(3)))
  precondition(forkAnchor.matches(bb, forked))
  precondition(matchSession(pin, bb, visible(["One", "Forked Two", "README"], 1), requested: true)
    == .waiting)
  precondition(!CaptureSnapshot.agrees(bb, visible(["One", "Forked Two", "README"], 1)))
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
  let pending = CaptureSnapshot.pin(window: nodes[0], tabs: fresh, layout: bb, input: nodes[1])!
  precondition(pending.anchor == nil)
  precondition(pending.pendingSelection(fresh, bb, nodes[1]) == nil)
  precondition(pending.pendingSelection(fresh, added, nodes[1]) == true)
  precondition(pending.pendingSelection(fresh, added, nodes[2]) == false)
  precondition(
    pending.pendingSelection(visible(["One", "Two", "README", "Two"], 1), added, nodes[1]) == false)
  precondition(
    pending.pendingSelection(screen(3, ["One", "Two", "README", "Two"]), added, nodes[1]) == false)
  let loading = CaptureSnapshot.pin(window: nodes[0], tabs: fresh, layout: nil, input: nil)!
  precondition(loading.pendingSelection(fresh, nil, nodes[1]) == nil)
  precondition(loading.pendingSelection(fresh, added, nodes[1]) == true)
  print("PASS: delayed workspace state and late composer without retargeting")
  let duplicateAnchor = CaptureAnchor(window: nodes[0], layout: added, nodes: nodes)
  let direct = CaptureSnapshot(
    window: nodes[0], anchor: duplicateAnchor, selected: nodes[3], input: nodes[1], nodes: nodes)
  precondition(direct.stillSelected(fresh, added, nil))
  var redrawn = fresh
  redrawn[0] = VisibleTab(node: AXUIElementCreateApplication(44), title: "One", selected: false)
  precondition(direct.stillSelected(redrawn, added, nil))
  precondition(!direct.stillSelected(redrawn, nil, nodes[1]))
  precondition(direct.stillSelected(visible(["Changed", "Two", "README", "Two"], 3), added, nil))
  precondition(!direct.stillSelected(visible(["One", "Two", "README", "Other"], 3), added, nil))
  precondition(direct.stillSelected(fresh, nil, nodes[1]))
  precondition(!direct.stillSelected(fresh, nil, nodes[2]))
  precondition(!direct.stillSelected(visible(["One", "Two", "README", "Two"], 1), nil, nodes[1]))
  precondition(!direct.stillSelected(screen(3, ["One", "Two", "README", "Two"]), added, nodes[1]))
  let offline = CaptureSnapshot(
    window: nodes[0], anchor: nil, selected: nodes[3], input: nodes[1], nodes: nodes)
  precondition(offline.stillSelected(fresh, nil, nodes[1]))
  precondition(!offline.stillSelected(fresh, nil, nil))
  print("PASS: selected same-title chat, unavailable layout, changed selection and composer")
  precondition(duplicateAnchor.matches(added, fresh))
  precondition(matchSession(added.last!, added, fresh, requested: false) == .ready)
  precondition(
    matchSession(added.last!, added, visible(["One", "Two", "README", "Two"], 1), requested: true)
      == .waiting)
  precondition(matchSession(pin, added, fresh, requested: true) == .wrong)
  precondition(anchor.addedChat(added, fresh)?.orcaSessionId == third.entityId)
  precondition(anchor.addedChat(added, visible(["One", "Two", "README", "Two"], 1)) == nil)
  precondition(anchor.addedChat(added, screen(3, ["One", "Two", "README", "Two"])) == nil)
  print("PASS: new session delta, stale AX replacement, duplicate new title")
  print(
    "PASS: session routing, history, tab restore, duplicate titles, stale selection, workspace change"
  )
}
verifySessions()
