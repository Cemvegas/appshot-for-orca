import AppKit
import ApplicationServices
// Keep the operating system calls at the boundary. A test can supply a delayed
// accessibility tree without taking focus or sending any keystrokes.
import notify
import SQLite3
import ScreenCaptureKit
import VideoToolbox

let cache = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
  "Library/Caches/local.pencere")
let session = ListenerSession(directory: cache,
  disabled: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
    "Library/Application Support/local.pencere/shortcut-disabled"))
let orcaID = "com.stablyai.orca"
let mode = CommandLine.arguments.dropFirst().first ?? "status"
let wm = NSWorkspace.shared
var orca: NSRunningApplication? {
  NSRunningApplication.runningApplications(withBundleIdentifier: orcaID).first
}
func options() -> [String: Any] {
  guard let data = try? Data(contentsOf: cache.appendingPathComponent("settings.json")) else {
    return [:]
  }
  return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
}
// Keep the PID file compatible with older helpers, which stop when they lose it.
// A live PID alone might belong to another build, a dev load or a recycled process.
struct ListenerSession {
  let directory: URL
  let disabled: URL
  var file: URL { directory.appendingPathComponent("session") }
  var origin: URL { directory.appendingPathComponent("session-source") }
  // A failed read is safe for a negative status probe, never for a mutation.
  private func readOwner() throws -> String? {
    do { return try String(contentsOf: file, encoding: .utf8) }
    catch CocoaError.fileReadNoSuchFile { return nil }
  }
  var owner: String? { try? readOwner() }
  var mine: Bool { owner == String(getpid()) }

  // Every writer (including the worker's CLI requests) takes this same lock.
  private func withLock<T>(_ body: () throws -> T) throws -> T {
    let lock = open(directory.appendingPathComponent("session.lock").path,
      O_CREAT | O_RDWR | O_EXLOCK, 0o600)
    guard lock >= 0 else { throw POSIXError(.EIO) }
    defer { close(lock) }
    return try body()
  }
  @discardableResult
  func claim(_ source: String, worker: pid_t, expectedOwner: String? = nil) throws -> Bool {
    try withLock {
      if let expectedOwner, (try readOwner() ?? "") != expectedOwner { return false }
      // Only a missing marker permits startup. An unreadable preference is
      // a transient failure that the worker can retry.
      if access(disabled.path, F_OK) == 0 { return false }
      guard errno == ENOENT else { throw POSIXError(.EIO) }
      try "\(getpid())\n\(worker)\n\(source)".write(to: origin, atomically: true, encoding: .utf8)
      try String(getpid()).write(to: file, atomically: true, encoding: .utf8)
      return true
    }
  }
  private func removeIfPresent(_ url: URL) throws {
    guard unlink(url.path) == 0 || errno == ENOENT else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
  }
  func enable() throws {
    try withLock { try removeIfPresent(disabled) }
  }
  enum Control { case menu, worker }
  func disable(from control: Control) throws {
    try withLock {
      // A stale menu belongs to its old process. A panel or command applies
      // to the shortcut even when a replacement just completed its claim.
      if control == .menu, try readOwner() != String(getpid()) { return }
      try FileManager.default.createDirectory(
        at: disabled.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data().write(to: disabled, options: .atomic)
      try removeIfPresent(file)
    }
  }
  func release() throws {
    try withLock {
      if try readOwner() == String(getpid()) { try removeIfPresent(file) }
    }
  }
  func current(_ source: String?, worker: pid_t = getppid()) -> Bool {
    // A replacement worker can arrive before the previous child notices parent
    // exit. A status probe from the CLI (no source) has no worker to match.
    guard let owner, let pid = Int32(owner), pid > 1,
      let path = Bundle.main.executableURL,
      let record = try? String(contentsOf: origin, encoding: .utf8)
        .split(separator: "\n", maxSplits: 2), record.count == 3, record[0] == owner,
      source == nil || (record[1] == String(worker) && String(record[2]) == source),
      FileManager.default.fileExists(atPath: String(record[2]))
    else { return false }
    var buffer = [CChar](repeating: 0, count: Int(4 * MAXPATHLEN))
    guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return false }
    // proc_pidpath reports /private/var even if Foundation kept a /var alias.
    var actual = stat(), expected = stat()
    return stat(buffer, &actual) == 0 && stat(path.path, &expected) == 0
      && actual.st_dev == expected.st_dev && actual.st_ino == expected.st_ino
  }
}
func ax(_ e: AXUIElement, _ key: String) -> CFTypeRef? {
  var obj: CFTypeRef?
  AXUIElementCopyAttributeValue(e, key as CFString, &obj)
  return obj
}
func element(_ e: AXUIElement, _ key: String) -> AXUIElement? {
  guard let v = ax(e, key), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
  return (v as! AXUIElement)
}
func field(_ e: AXUIElement, _ key: String) -> String { ax(e, key) as? String ?? "" }
func appRoot(_ app: NSRunningApplication) -> AXUIElement {
  let e = AXUIElementCreateApplication(app.processIdentifier)
  AXUIElementSetMessagingTimeout(e, 0.45)
  return e
}
func isComposer(_ e: AXUIElement) -> Bool {
  guard ["AXTextField", "AXTextArea"].contains(field(e, "AXRole")),
    ax(e, "AXEnabled") as? Bool != false
  else { return false }
  let labels = [
    "Ask anything, @ to mention files, / for commands",
    "Bir şey sorun; dosyalara başvurmak için @, komutlar için / kullanın",
    "Queue a message to run after the stop", "Send a message to run after the stop",
    "Durduktan sonra işlenecek bir mesajı sıraya alın",
    "Durduktan sonra işlenecek bir mesaj gönderin",
  ]
  let knownLabel = ["AXDescription", "AXTitle", "AXPlaceholderValue"].contains {
    labels.contains(field(e, $0))
  }
  guard
    (ax(e, "AXDOMClassList") as? [String])?.contains("ProseMirror") == true,
    let renderer = orca?.bundleURL?.appendingPathComponent(
      "Contents/Resources/app.asar/out/renderer/index.html")
  else { return false }
  // A browser tab in Orca can present a look-alike editable field.
  var suggestion = false
  var nativeComposer = false
  var parent = element(e, "AXParent")
  for _ in 0..<32 {
    guard let node = parent else { return false }
    let classes = ax(node, "AXDOMClassList") as? [String] ?? []
    if classes.contains("group/suggestion") { suggestion = true }
    if suggestion && classes.contains("native-chat-appearance") { nativeComposer = true }
    if field(node, "AXRole") == "AXWebArea" {
      guard knownLabel || nativeComposer, let url = ax(node, "AXURL") as? URL else { return false }
      return url.isFileURL && url.standardizedFileURL.path == renderer.standardizedFileURL.path
    }
    parent = element(node, "AXParent")
  }
  return false
}
func isEmptyDraft(_ value: String, _ placeholder: String) -> Bool {
  let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
  return clean.isEmpty || clean == placeholder

}
func focused(_ root: AXUIElement) -> AXUIElement? {
  guard let e = element(root, "AXFocusedUIElement"), isComposer(e) else { return nil }
  return e
}
func composer(_ root: AXUIElement) -> AXUIElement? {
  if let e = focused(root) { return e }
  guard let win = element(root, "AXFocusedWindow") else { return nil }
  var queue = [win]
  var found = [AXUIElement]()
  var i = 0
  let deadline = Date().addingTimeInterval(1.6)
  while i < queue.count && i < 3500 && Date() < deadline {
    let e = queue[i]
    i += 1
    let role = field(e, "AXRole")
    if role == "AXTextArea" || role == "AXTextField" {
      if isComposer(e) { found.append(e) }
      continue
    }
    if ["AXStaticText", "AXImage", "AXButton", "AXLink", "AXMenu", "AXMenuBar"].contains(role) {
      continue
    }
    if role == "AXWebArea", let url = ax(e, "AXURL") as? URL,
      ["https", "http"].contains(url.scheme ?? "")
    {
      continue
    }
    let children = ax(e, "AXChildren") as? [AXUIElement] ?? []
    // In native chat the draft and the entire transcript are sibling branches.
    // Inspect only the draft branch when its direct suggestion container is present.
    if (ax(e, "AXDOMClassList") as? [String] ?? []).contains("native-chat-appearance") {
      let drafts = children.flatMap { ax($0, "AXChildren") as? [AXUIElement] ?? [] }.filter {
        (ax($0, "AXDOMClassList") as? [String] ?? []).contains("group/suggestion")
      }
      if !drafts.isEmpty {
        queue.append(contentsOf: drafts)
        continue
      }
    }
    queue.append(contentsOf: children)
  }
  return i == queue.count && found.count == 1 ? found.first : nil
}
func shortcut(_ code: CGKeyCode, _ flags: CGEventFlags, _ app: NSRunningApplication) -> Bool {
  guard app.isActive, app.bundleIdentifier == orcaID, AXIsProcessTrusted(),
    let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true),
    let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false)
  else { return false }
  down.flags = flags
  up.flags = flags
  down.postToPid(app.processIdentifier)
  up.postToPid(app.processIdentifier)
  return true
}
func pause(_ ms: UInt64) async { try? await Task.sleep(nanoseconds: ms * 1_000_000) }
enum PasteMode: String { case current, auto, new, copy }
func wantsNew(_ target: PasteMode, _ last: Date?, _ series: Date?, _ now: Date) -> Bool {
  if let date = series, now.timeIntervalSince(date) < 60 { return false }
  return target == .new || (target == .auto && now.timeIntervalSince(last ?? .distantPast) >= 60)
}
var lastChat: Date?
var lastShot: Date?
var lastField: AXUIElement?

struct ChatTarget: Equatable {
  let workspace: String
  let group: String
  let orcaSessionId: String
}
struct LayoutTab: Decodable {
  let id, entityId, contentType, groupId: String
  let label, customLabel: String?

  var title: String { customLabel ?? label ?? "" }
  var chat: Bool {
    contentType == "agent-session" && id == "structured-agent-session-" + entityId
      && UUID(uuidString: entityId) != nil
  }
}
struct LayoutGroup: Decodable {
  let id, activeTabId: String
  let tabOrder: [String]
  let recentTabIds: [String]?
}
struct ChatLayout {
  let workspace: String
  let group: LayoutGroup
  let tabs: [LayoutTab]
  // A split view keeps several tab groups side by side. `group` is the active one;
  // the rest are carried so the selection of every group can be verified.
  var otherGroups: [LayoutGroup] = []
  var groups: [LayoutGroup] { [group] + otherGroups }
  func group(id: String) -> LayoutGroup? { groups.first { $0.id == id } }
  var active: LayoutTab? { tabs.first { $0.id == group.activeTabId } }
  var last: ChatTarget? {
    guard let current = active else { return nil }
    let recent = group.recentTabIds ?? []
    let chat =
      current.chat
      ? current : recent.reversed().compactMap { id in tabs.first { $0.chat && $0.id == id } }.first
    guard let chat else { return nil }
    return ChatTarget(workspace: workspace, group: group.id, orcaSessionId: chat.entityId)
  }
  func index(_ target: ChatTarget) -> Int? {
    guard workspace == target.workspace, group.id == target.group else { return nil }
    return tabs.firstIndex { $0.chat && $0.entityId == target.orcaSessionId }
  }

  // Orca maintains tab selection and focus history even while the helper is stopped.
  // Read only the current workspace layout in a single snapshot, never the transcript.
  static func read() -> ChatLayout? {
    let profiles = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
      "Library/Application Support/orca/profiles")
    let databases =
      (try? FileManager.default.contentsOfDirectory(at: profiles, includingPropertiesForKeys: nil))?
      .map { $0.appendingPathComponent("profile-state.db") }.filter {
        FileManager.default.fileExists(atPath: $0.path)
      }
    guard let databases, databases.count == 1 else { return nil }
    var db: OpaquePointer?
    defer { sqlite3_close(db) }
    guard sqlite3_open_v2(databases[0].path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
      return nil
    }
    sqlite3_busy_timeout(db, 50)
    guard sqlite3_exec(db, "BEGIN", nil, nil, nil) == SQLITE_OK else { return nil }
    func part<T: Decodable>(_ keys: [String]) -> T? {
      var stmt: OpaquePointer?
      defer { sqlite3_finalize(stmt) }
      guard let key = try? JSONEncoder().encode(keys), let str = String(data: key, encoding: .utf8),
        sqlite3_prepare_v2(
          db,
          "SELECT payload FROM profile_state_document_parts WHERE domain='workspaceSession' AND part_key=?",
          -1, &stmt, nil) == SQLITE_OK,
        sqlite3_bind_text(
          stmt, 1, str.replacingOccurrences(of: "\\/", with: "/"), -1,
          unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK,
        sqlite3_step(stmt) == SQLITE_ROW, let bytes = sqlite3_column_blob(stmt, 0)
      else { return nil }
      return try? JSONDecoder().decode(
        T.self, from: Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0))))
    }
    guard let work: String = part(["activeWorktreeId"]),
      let selected: String = part(["activeGroupIdByWorktree", work]),
      let groups: [LayoutGroup] = part(["tabGroups", work]),
      let all: [LayoutTab] = part(["unifiedTabs", work])
    else { return nil }
    // Flatten every group's tabs in database order so the list lines up with the
    // visible tab strip. A single group produces exactly the previous ordering.
    // Orca also keeps empty-title previews (e.g. branch-diff tabs) in the tab
    // order without rendering them in the strip; drop those so the layout stays
    // aligned with what is visible. Chats and titled tabs are always kept.
    var order = [LayoutTab]()
    var shown = [LayoutGroup]()
    for group in groups {
      let inGroup =
        group.tabOrder.compactMap { id in all.first { $0.id == id && $0.groupId == group.id } }
      guard inGroup.count == group.tabOrder.count else { return nil }
      let rendered = inGroup.filter { !$0.title.isEmpty || $0.chat }
      let renderedIds = Set(rendered.map { $0.id })
      shown.append(
        LayoutGroup(
          id: group.id, activeTabId: group.activeTabId,
          tabOrder: group.tabOrder.filter { renderedIds.contains($0) },
          recentTabIds: group.recentTabIds))
      order.append(contentsOf: rendered)
    }
    guard let g = shown.first(where: { $0.id == selected }) else { return nil }
    return ChatLayout(
      workspace: work, group: g, tabs: order,
      otherGroups: shown.filter { $0.id != g.id })
  }
}

struct VisibleTab {
  let node: AXUIElement
  let title: String
  let selected: Bool
}
func visibleTabs(_ root: AXUIElement) -> [VisibleTab] {
  guard let win = element(root, "AXFocusedWindow") else { return [] }
  var results = [VisibleTab]()
  var budget = 450
  func scan(_ e: AXUIElement, _ depth: Int) {
    guard budget > 0, depth < 32 else { return }
    budget -= 1
    let role = field(e, "AXRole")
    if [
      "AXStaticText", "AXImage", "AXTextArea", "AXTextField", "AXToolbar", "AXList", "AXListBox",
      "AXMenu", "AXPopUpButton",
    ].contains(role) {
      return
    }
    if role == "AXWebArea", let url = ax(e, "AXURL") as? URL, !url.isFileURL { return }
    let classes = ax(e, "AXDOMClassList") as? [String] ?? []
    if classes.contains("monaco-editor") || classes.contains("xterm")
      || classes.contains("native-chat-appearance")
      || field(e, "AXDOMIdentifier") == "workspace-list-region"
    {
      return
    }
    if role == "AXButton" {
      let chosen = classes.contains("text-tab-active-foreground")
      guard field(e, "AXRoleDescription") == "sortable",
        chosen || classes.contains("text-tab-inactive-foreground")
      else { return }
      let title =
        (ax(e, "AXChildren") as? [AXUIElement] ?? []).first {
          field($0, "AXRole") == "AXStaticText"
        }.map { field($0, "AXValue") } ?? ""
      results.append(VisibleTab(node: e, title: title, selected: chosen))
      return
    }
    for child in ax(e, "AXChildren") as? [AXUIElement] ?? [] { scan(child, depth + 1) }
  }
  scan(win, 0)
  return budget > 0 ? results : []
}
enum SessionMatch: Equatable {
  case ready, waiting, wrong
  case select(Int)
}

// ChatIdentity owns a single concept: "is the selected tab really the target
// chat?" It resolves a target to a visible tab, pins the identity at capture
// time, and verifies that the pinned identity still holds. The title rule
// ("Fork: " decoration), per-group selection alignment, AX node identity and
// localized-title subtleties all live here, behind a small interface.
enum ChatIdentity {
  // MARK: Interface

  // Routing: where is the target, and can it be reached?
  static func resolve(
    _ target: ChatTarget, _ layout: ChatLayout, _ tabs: [VisibleTab], requested: Bool
  ) -> SessionMatch {
    guard let i = layout.index(target), let active = layout.active else { return .wrong }
    guard tabs.count == layout.tabs.count,
      !layout.tabs[i].title.isEmpty, titleMatches(layout.tabs[i].title, tabs[i].title),
      aligned(layout, tabs)
    else { return .waiting }
    if active.chat {
      guard active.entityId == target.orcaSessionId else { return .wrong }
      return tabs[i].selected ? .ready : .waiting
    }
    guard tabs.filter({ $0.title == tabs[i].title }).count == 1, layout.last == target,
      let j = layout.tabs.firstIndex(where: { $0.id == active.id }),
      tabs[j].selected, !requested
    else { return .waiting }
    return .select(i)
  }

  // Capture: bind the persisted identity and the live AX objects before leaving
  // the source app. A stale database snapshot alone cannot identify a
  // same-title replacement tab.
  static func pin(
    window: AXUIElement, tabs: [VisibleTab], layout: ChatLayout?, input: AXUIElement?
  ) -> Pinned? {
    guard let chosen = targetTab(tabs, layout) else { return nil }
    let nodes = tabs.map { $0.node }
    // The workspace database can still describe the previous window. Never restore from it.
    let anchor = layout.flatMap { l -> Anchor? in
      guard agrees(l, tabs), !(input != nil && l.active?.chat != true) else { return nil }
      return Anchor(window: window, layout: l, nodes: nodes)
    }
    return Pinned(
      window: window, anchor: anchor, selected: chosen.node, input: input, nodes: nodes,
      initialLayout: layout)
  }

  // Capture adapter: read the live accessibility tree and the workspace layout,
  // then pin the identity. Kept apart from the pure identity decisions above.
  static func capture(layoutReader: () -> ChatLayout? = ChatLayout.read) -> Pinned? {
    guard AXIsProcessTrusted(), let app = orca else { return nil }
    let root = appRoot(app)
    AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    guard let win = element(root, "AXFocusedWindow") else { return nil }
    var tabs = visibleTabs(root)
    // Electron may still be exposing its accessibility tree after AX is enabled.
    for _ in 0..<3 where tabs.isEmpty {
      guard element(root, "AXFocusedWindow") == win else { return nil }
      Thread.sleep(forTimeInterval: 0.05)
      tabs = visibleTabs(root)
    }
    let l = layoutReader()
    guard targetTab(tabs, l) != nil else { return nil }
    let input = composer(root)
    guard element(root, "AXFocusedWindow") == win else { return nil }
    return pin(window: win, tabs: tabs, layout: l, input: input)
  }

  // The verification result for a pinned identity. `undetermined` means the live
  // state is still settling (for example the workspace database lags behind);
  // the caller should retry the observation, not treat it as a failure.
  enum Outcome: Equatable {
    case confirmed, undetermined, lost
  }

  // A validated identity binding: the database layout and the live AX nodes
  // pinned together.
  struct Anchor {
    let window: AXUIElement
    let layout: ChatLayout
    let nodes: [AXUIElement]

    func matches(_ l: ChatLayout, _ tabs: [VisibleTab]) -> Bool {
      layout.workspace == l.workspace && layout.group.id == l.group.id
        && layout.group.tabOrder == l.group.tabOrder && nodes == tabs.map { $0.node }
        && ChatIdentity.aligned(l, tabs)
    }

    // Exactly one new chat tab appeared and it is the active chat.
    func addedChat(_ l: ChatLayout, _ tabs: [VisibleTab]) -> ChatTarget? {
      guard l.workspace == layout.workspace, l.group.id == layout.group.id,
        l.tabs.count == layout.tabs.count + 1, ChatIdentity.aligned(l, tabs),
        let active = l.active, active.chat, !layout.tabs.contains(where: { $0.id == active.id }),
        let target = l.last, let i = l.index(target),
        !nodes.contains(tabs[i].node),
        resolve(target, l, tabs, requested: true) == .ready
      else { return nil }
      var ids = l.group.tabOrder
      var live = tabs.map { $0.node }
      ids.remove(at: i)
      live.remove(at: i)
      guard ids == layout.group.tabOrder, live == nodes else { return nil }
      return target
    }
  }

  // The state pinned at capture time. `verify` answers whether the pinned
  // identity still holds, absorbing the difference between the no-anchor
  // (UI-only) path and the anchored path.
  struct Pinned {
    let window: AXUIElement
    let anchor: Anchor?
    let selected: AXUIElement
    let input: AXUIElement?
    let nodes: [AXUIElement]
    var initialLayout: ChatLayout? = nil

    var last: ChatTarget? { anchor?.layout.last }

    func verify(_ layout: ChatLayout?, _ tabs: [VisibleTab], _ composer: AXUIElement?) -> Outcome {
      // Pin the visible selection before the picker or source application can
      // change focus.
      guard tabs.contains(where: { $0.selected && $0.node == selected }) else { return .lost }
      if let anchor {
        // Anchored: the database binding verifies the selection. With no layout
        // available, fall back to node identity and composer stability. It never
        // presses a tab or opens a new conversation.
        guard let layout else {
          return nodes == tabs.map({ $0.node }) && input != nil && input == composer
            ? .confirmed : .lost
        }
        guard layout.active?.chat == true, ChatIdentity.agrees(layout, tabs) else { return .lost }
        return anchor.layout.last == layout.last
          && anchor.layout.group.tabOrder == layout.group.tabOrder ? .confirmed : .lost
      }
      // No anchor: the UI-only path. A stable, already visible composer and an
      // unchanged node list are required.
      guard tabs.map({ $0.node }) == nodes else { return .lost }
      if let input, let composer, input != composer { return .lost }
      guard let composer else { return .undetermined }
      guard let layout else { return input == composer ? .confirmed : .undetermined }
      guard layout.active?.chat == true else { return .undetermined }
      // Current chat only. Orca can display a localized title while persisting
      // another. Require the original composer, tab nodes, selection and session
      // throughout.
      if let initialLayout, input == composer, initialLayout.last == layout.last,
        initialLayout.active?.chat == true, initialLayout.group.tabOrder == layout.group.tabOrder,
        layout.tabs.count == tabs.count, let target = layout.last,
        let index = layout.index(target), tabs[index].selected
      {
        return .confirmed
      }
      return ChatIdentity.agrees(layout, tabs) ? .confirmed : .undetermined
    }
  }

  // MARK: Internal implementation

  // Orca decorates some tab titles in the UI while storing the plain title: a
  // fork of a chat is shown as "Fork: <title>". Identity checks compare titles
  // through this rule so decorated tabs stay verifiable.
  static func titleMatches(_ stored: String, _ visible: String) -> Bool {
    stored == visible || visible == "Fork: " + stored
  }

  // Each group contributes one active tab. A visible tab is selected exactly when
  // it is the active tab of its own group, so split views stay verifiable.
  static func aligned(_ l: ChatLayout, _ tabs: [VisibleTab]) -> Bool {
    guard !tabs.isEmpty, tabs.count == l.tabs.count else { return false }
    return zip(l.tabs, tabs).allSatisfy { t, v in
      let activeId = l.group(id: t.groupId)?.activeTabId
      return v.selected == (activeId != nil && t.id == activeId)
        && (!t.chat || titleMatches(t.title, v.title))
    }
  }

  // An unrelated tab can be renamed while a chat is streaming. Its title is not
  // part of the identity of the selected chat.
  static func agrees(_ layout: ChatLayout, _ tabs: [VisibleTab]) -> Bool {
    guard let active = layout.active, active.chat else {
      return aligned(layout, tabs)
    }
    guard layout.tabs.count == tabs.count, let pin = layout.last, let i = layout.index(pin),
      tabs[i].selected
    else { return false }
    return active.title.isEmpty || titleMatches(active.title, tabs[i].title)
  }

  // The capture target is the selected tab of the active group. A single visible
  // selection is used as-is. Several selections mean a split view, where each group
  // selects one tab; only the database can say which group is active, so it fixes
  // the target's position in the flattened tab list.
  static func targetTab(_ tabs: [VisibleTab], _ layout: ChatLayout?) -> VisibleTab? {
    let selected = tabs.filter { $0.selected }
    guard let first = selected.first else { return nil }
    if selected.count == 1 { return first }
    guard let layout, let last = layout.last, let i = layout.index(last), i < tabs.count else {
      return nil
    }
    let candidate = tabs[i]
    return candidate.selected ? candidate : nil
  }
}

// Pin the visible selection before the picker or source application can change focus.
// SQLite can be temporarily unavailable. Only a stable, already visible composer may
// use the UI-only path. It never presses a tab or opens a new conversation.
enum DeliveryStage: String {
  case snapshot = "Couldn’t identify the Orca window or selected tab."
  case activation = "The Orca window changed or didn’t come to the front."
  case restore = "Couldn’t reopen the last chat tab."
  case composer = "Couldn’t find the Orca message box."
  case focus = "Couldn’t focus the Orca message box."
  case selection = "The selected tab or chat changed."
  case metadata = "Orca’s tabs took too long to load."
  case draft = "Couldn’t check the draft attachments."
  case keys = "The shortcut keys are still pressed."
  case window = "Orca lost focus or the window changed."
  case newTab = "Couldn’t verify the new chat tab."
  case paste = "Couldn’t send the paste command."
  case unconfirmed = "Couldn’t verify the attachment."
  case attached = "Screenshot attached."
  func record() {
    // Overwrite one local outcome code. No session IDs, titles, images or draft contents.
    try? String(describing: self).write(
      to: cache.appendingPathComponent("last-result"), atomically: true, encoding: .utf8)
  }
}

enum CaptureOutcome: String, CaseIterable {
  case attached, copied, deliveryFailed, unconfirmed, clipboardChanged, operationFailed, permissionRequired

  var isProblem: Bool { self != .attached && self != .copied }
  var guidance: String? {
    switch self {
    case .deliveryFailed: return "Couldn’t attach. Capture the window again."
    case .clipboardChanged: return "Clipboard changed. Capture the window again."
    case .unconfirmed: return "Check the draft before pasting again."
    default: return nil
    }
  }
  var duration: TimeInterval {
    switch self {
    case .attached: return 1
    case .copied: return 1.5
    case .deliveryFailed, .unconfirmed, .clipboardChanged, .operationFailed: return 4
    case .permissionRequired: return 6
    }
  }
}

enum CaptureProblem: String, LocalizedError {
  case screenPermission = "Allow AppShot in System Settings → Privacy & Security → Screen & System Audio Recording."
  case capture = "Couldn’t capture the window. Select it again and retry."
  case picker = "Couldn’t open the window picker. Choose a window again."
  case windowMissing = "Window not found. Bring it to the front and try again."
  case windowChanged = "The window changed. Select it again and retry."
  case png = "Couldn’t create a PNG. Capture a smaller window."
  case text = "The text didn’t fit. Try again with Image only."

  var errorDescription: String? { rawValue }
}

struct CaptureResult {
  let outcome: CaptureOutcome
  let timestamp: Date

  func save(in directory: URL) throws {
    // Keep this separate from the existing last-result diagnostic stage.
    let data = try JSONSerialization.data(withJSONObject: [
      "outcome": outcome.rawValue, "timestamp": Int64(timestamp.timeIntervalSince1970 * 1000)
    ])
    try data.write(to: directory.appendingPathComponent("last-capture.json"), options: .atomic)
  }
}

// ScreenCaptureKit reports global Quartz points. AppKit places the panel in
// bottom-up screen coordinates. Only the display ID survives delivery.
struct FeedbackScreen {
  let id: CGDirectDisplayID
  let bounds: CGRect
  let visible: CGRect

  @MainActor static func current() -> [FeedbackScreen] {
    NSScreen.screens.compactMap { screen in
      guard let id = screen.deviceDescription[.init("NSScreenNumber")] as? CGDirectDisplayID
      else { return nil }
      return FeedbackScreen(id: id, bounds: CGDisplayBounds(id), visible: screen.visibleFrame)
    }
  }
}

struct PasteAdvice {
  let unchanged: () -> Bool
  let needsAccessibility: Bool

  func message(available: Bool) -> String {
    if needsAccessibility {
      let recovery = available ? "Press ⌘V in the intended chat." : "Clipboard changed. Capture again."
      return "Allow AppShot in System Settings → Privacy & Security → Accessibility. " + recovery
    }
    return available ? "Couldn’t attach. Press ⌘V in the intended chat."
      : "Clipboard changed. Capture the window again."
  }
}

struct CaptureNotice {
  let outcome: CaptureOutcome
  let message: String?
  let visibleFrame: CGRect?

  func placement(for size: CGSize) -> CGRect? {
    guard let frame = visibleFrame, size.width <= frame.width, size.height <= frame.height
    else { return nil }
    return CGRect(x: round(frame.midX - size.width / 2),
      y: min(frame.minY + 20, frame.maxY - size.height), width: size.width, height: size.height)
  }

  init(outcome: CaptureOutcome, message: String? = nil, visibleFrame: CGRect? = nil) {
    self.visibleFrame = visibleFrame
    self.outcome = outcome
    self.message = message ?? outcome.guidance
  }

  var symbol: String {
    switch outcome {
    case .attached: return "checkmark.circle.fill"
    case .copied: return "doc.on.clipboard.fill"
    default: return "exclamationmark.triangle.fill"
    }
  }
  var color: NSColor {
    switch outcome {
    case .attached: return .systemGreen
    case .copied: return .systemBlue
    default: return .systemOrange
    }
  }
}

@MainActor private final class FeedbackPanel: NSPanel {
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }

  init() {
    super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    sharingType = .none
    isOpaque = false
    backgroundColor = .clear
    hasShadow = true
    ignoresMouseEvents = true
    hidesOnDeactivate = false
    level = .statusBar
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    animationBehavior = .none
  }

  func show(_ notice: CaptureNotice) throws {
    guard let frame = notice.visibleFrame,
      let symbol = NSImage(systemSymbolName: notice.symbol,
        accessibilityDescription: notice.outcome.isProblem ? "Warning"
          : notice.outcome == .attached ? "Screenshot attached" : "Screenshot copied")
    else { throw Failure("Feedback unavailable.") }

    let surface = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 68, height: 60))
    if let text = notice.message {
      let label = NSTextField(wrappingLabelWithString: text)
      label.font = .systemFont(ofSize: 14, weight: .medium)
      label.textColor = .labelColor
      label.preferredMaxLayoutWidth = max(1, min(300, frame.width - 100))
      let size = label.fittingSize
      let height = max(60, ceil(size.height) + 24)
      surface.setFrameSize(NSSize(width: 60 + ceil(size.width) + 16, height: height))
      label.frame = NSRect(x: 60, y: floor((height - size.height) / 2),
        width: ceil(size.width), height: ceil(size.height))
      surface.addSubview(label)
    }
    surface.material = .popover
    surface.blendingMode = .behindWindow
    surface.state = .active
    surface.wantsLayer = true
    surface.layer?.cornerRadius = 18
    surface.layer?.masksToBounds = true
    let icon = NSImageView(frame: NSRect(x: 0, y: 0,
      width: notice.message == nil ? 68 : 60, height: surface.bounds.height))
    icon.image = symbol
    icon.symbolConfiguration = .init(pointSize: notice.message == nil ? 32 : 24, weight: .semibold)
    icon.contentTintColor = notice.color
    surface.addSubview(icon)
    let size = surface.frame.size
    guard let placement = notice.placement(for: size) else { throw Failure("No space for feedback.") }
    setFrame(placement, display: false)
    contentView = surface
    orderFrontRegardless()
  }
}

// Each standalone picker is a separate process. Publish only its panel's
// window number, and hold an exclusive lock until the old panel is offscreen.
@MainActor final class FeedbackPeer {
  let window: Int
  private let name: String
  private let directory: URL
  private var pickerLockFD: Int32 = -1
  private var pickerToken: Int32 = -1
  private var visibleToken: Int32 = -1
  private var token: Int32 = -1
  private var feedbackLockFD: Int32 = -1
  var replaced: (() -> Void)?
  var resume: (() -> Void)?

  init(directory: URL, window: Int) {
    self.window = window
    name = "local.pencere.feedback.\(getuid()).\(directory.lastPathComponent)"
    self.directory = directory
    notify_register_check(name + ".picker", &pickerToken)
    notify_register_check(name + ".visible", &visibleToken)
    notify_register_dispatch(name, &token, .main) { [weak self] _ in
      guard let self else { return }
      let owner = self.current
      if owner == self.window { self.resume?() }
      else if owner != nil || self.resume != nil { self.replaced?() }
    }
  }
  deinit {
    notify_cancel(token)
    notify_cancel(visibleToken)
    notify_cancel(pickerToken)
    if feedbackLockFD >= 0 { close(feedbackLockFD) }
    if pickerLockFD >= 0 { close(pickerLockFD) }
  }

  var current: Int? { windowID(token) }
  private func windowID(_ token: Int32) -> Int? {
    var id: UInt64 = 0
    guard notify_get_state(token, &id) == NOTIFY_STATUS_OK, id > 0 else { return nil }
    return Int(exactly: id)
  }
  // Order the atomic result write and the presentation request together. Never
  // hold this lock while waiting for another panel or for the system picker.
  func publish(_ write: () -> Void, showing: Bool) -> Bool {
    let publication = lock("publication.lock")
    if publication < 0 && errno == EWOULDBLOCK { return false }
    defer { if publication >= 0 { close(publication) } }
    write()
    if showing {
      request()
    } else {
      // A muted capture preserves a visible warning, but an older request
      // must not be shown for the first time after this newer result.
      notify_set_state(token, 0)
      notify_post(name)
    }
    return true
  }
  func request() {
    guard window > 0 else { return }
    notify_set_state(token, UInt64(window))
    notify_post(name)
  }
  private func lock(_ file: String) -> Int32 {
    open(directory.appendingPathComponent(file).path, O_CREAT | O_RDWR | O_EXLOCK | O_NONBLOCK, 0o600)
  }
  var excludedWindows: [Int] {
    // A replacement can already own the request while the previous panel is visible.
    Array(Set([window, current, windowID(visibleToken)].compactMap { $0 }))
  }

  static func configuration(excluding windows: [Int]) -> SCContentSharingPickerConfiguration {
    var config = SCContentSharingPickerConfiguration()
    config.allowedPickerModes = [.singleWindow]
    config.excludedWindowIDs = windows
    return config
  }

  func beginPicker() -> SCContentSharingPickerConfiguration? {
    guard pickerLockFD < 0 else { return nil }
    pickerLockFD = lock("picker.lock")
    // A cache error must not disable capture. Only defer to an actual competing picker.
    guard pickerLockFD >= 0 || errno != EWOULDBLOCK else { return nil }
    notify_set_state(pickerToken, UInt64(window))
    return Self.configuration(excluding: excludedWindows)
  }
  func endPicker() {
    notify_set_state(pickerToken, 0)
    if pickerLockFD >= 0 { close(pickerLockFD) }
    pickerLockFD = -1
    notify_post(name)
  }
  enum Admission { case ready, busy, selecting, unavailable }
  func acquire() -> Admission {
    feedbackLockFD = lock("feedback.lock")
    guard feedbackLockFD >= 0 else { return errno == EWOULDBLOCK ? .busy : .unavailable }
    // Publish before checking for selection. Either the picker snapshots this
    // window, or we wait until selection ends. The picker excludes its own panel.
    notify_set_state(visibleToken, UInt64(window))
    if pickerLockFD < 0, windowID(pickerToken) != nil {
      // Only probe a registered picker, so presentation never prevents a new
      // picker from starting. An exited helper no longer holds its file lock.
      let check = lock("picker.lock")
      guard check >= 0 else {
        let selecting = errno == EWOULDBLOCK
        release(wake: false)
        return selecting ? .selecting : .unavailable
      }
      notify_set_state(pickerToken, 0)
      close(check)
    }
    return .ready
  }
  func release(wake: Bool = true) {
    guard feedbackLockFD >= 0 else { return }
    notify_set_state(visibleToken, 0)
    close(feedbackLockFD)
    feedbackLockFD = -1
    if wake { notify_post(name) }
  }
}

enum NotificationMode: String {
  case all, errors, off

  func allows(_ outcome: CaptureOutcome) -> Bool {
    switch self {
    case .all: return true
    case .errors: return outcome.isProblem
    case .off: return false
    }
  }
}

@MainActor final class Feedback {
  static let shared: Feedback = {
    let panel = FeedbackPanel()
    return Feedback(record: { try $0.save(in: cache) },
      notifications: { options()["notifications"] as? String },
      show: panel.show, hide: { panel.orderOut(nil) }, screens: FeedbackScreen.current,
      peer: FeedbackPeer(directory: cache, window: panel.windowNumber))
  }()

  private let record: (CaptureResult) throws -> Void
  private let notifications: () -> NotificationMode
  private let show: (CaptureNotice) throws -> Void
  private let hide: () -> Void
  private let peer: FeedbackPeer?
  private let screens: () -> [FeedbackScreen]
  private let now: () -> Date
  private let after: (TimeInterval, @escaping () -> Void) -> Void

  init(
    record: @escaping (CaptureResult) throws -> Void = { _ in },
    notifications: @escaping () -> String? = { nil },
    show: @escaping (CaptureNotice) throws -> Void, hide: @escaping () -> Void,
    screens: @escaping () -> [FeedbackScreen] = { [] }, peer: FeedbackPeer? = nil,
    now: @escaping () -> Date = Date.init,
    after: @escaping (TimeInterval, @escaping () -> Void) -> Void = { delay, dismiss in
      DispatchQueue.main.asyncAfter(deadline: .now() + delay) { dismiss() }
    }
  ) {
    self.record = record
    self.notifications = { notifications().flatMap(NotificationMode.init(rawValue:)) ?? .all }
    self.show = show
    self.hide = hide
    self.screens = screens
    self.now = now
    self.after = after
    self.peer = peer
    peer?.replaced = { [weak self] in self?.dismiss() }
  }

  func beginPicker() -> SCContentSharingPickerConfiguration? {
    guard let peer else { return FeedbackPeer.configuration(excluding: []) }
    return peer.beginPicker()
  }
  func endPicker() { peer?.endPicker() }
  var excludedWindows: [Int] { peer?.excludedWindows ?? [] }

  func sourceDisplay(for window: CGRect) -> CGDirectDisplayID? {
    var best: CGDirectDisplayID?
    var area: CGFloat = 0
    for screen in screens() {
      let overlap = screen.bounds.intersection(window)
      if overlap.width * overlap.height > area {
        best = screen.id
        area = overlap.width * overlap.height
      }
    }
    return best
  }

  private var pendingPublication: UUID?
  private var active: UUID?
  private var onDismiss: (() -> Void)?

  func whenDismissed(_ completion: @escaping () -> Void) {
    guard active != nil || pendingPublication != nil else { completion(); return }
    onDismiss = completion
  }

  private func dismiss() {
    guard active != nil else { return }
    active = nil
    peer?.resume = nil
    hide()
    peer?.release()
    finishIfIdle()
  }

  private func finishIfIdle() {
    guard active == nil && pendingPublication == nil else { return }
    let completion = onDismiss
    onDismiss = nil
    completion?()
  }

  func reportFailure(_ error: Error, fallback: CaptureProblem = .capture, display: CGDirectDisplayID? = nil) {
    guard !(error is CancellationError) else { return }
    let denied = (error as? SCStreamError)?.code == .userDeclined
    let problem: CaptureProblem = denied ? .screenPermission : (error as? CaptureProblem ?? fallback)
    report(problem == .screenPermission ? .permissionRequired : .operationFailed,
      message: problem.rawValue, display: display)
  }

  func report(_ outcome: CaptureOutcome, message: String? = nil, display: CGDirectDisplayID? = nil,
    advice: PasteAdvice? = nil
  ) {
    let result = CaptureResult(outcome: outcome, timestamp: now())
    func write() { try? record(result) }
    let showing = notifications().allows(outcome)
    let id = UUID()
    pendingPublication = id
    func commit(_ retries: Int) {
      guard pendingPublication == id else { return }
      if let peer {
        if !peer.publish(write, showing: showing) {
          if retries > 0 { after(0.02) { commit(retries - 1) }; return }
          pendingPublication = nil
          finishIfIdle()
          return
        }
      } else { write() }
      pendingPublication = nil
      guard showing else { finishIfIdle(); return }
      present(outcome, message: message, display: display, advice: advice)
    }
    commit(100)
  }

  func shortcutDisableFailed() {
    guard notifications().allows(.operationFailed) else { return }
    peer?.request()
    present(.operationFailed, message: "Couldn’t disable the shortcut. Try again in the AppShot panel.",
      display: nil, advice: nil)
  }

  private func present(_ outcome: CaptureOutcome, message: String?, display: CGDirectDisplayID?,
    advice: PasteAdvice?
  ) {
    dismiss()
    let id = UUID()
    active = id
    func showWhenReady(waited: TimeInterval = 0) {
      guard active == id else { return }
      if let peer {
        guard peer.current == peer.window else { dismiss(); return }
        let admission = peer.acquire()
        switch admission {
        case .ready:
          guard peer.current == peer.window else { dismiss(); return }
        case .unavailable: dismiss(); return
        case .busy, .selecting:
          // Wake immediately on release. Check periodically in case a helper
          // exits without posting. User selection may legitimately take minutes,
          // but a standalone helper must not outlive a stuck peer indefinitely.
          let choosing = admission == .selecting && onDismiss == nil
          guard choosing || waited < CaptureOutcome.permissionRequired.duration + 2
          else { dismiss(); return }
          let delay = 0.2
          var resumed = false
          func resume() {
            guard !resumed, active == id else { return }
            resumed = true
            peer.resume = nil
            showWhenReady(waited: choosing ? waited : waited + delay)
          }
          peer.resume = resume
          after(delay, resume)
          return
        }
      }
      do {
        let available = screens()
        let frame = available.first { $0.id == display }?.visible ?? available.first?.visible
        func render(_ text: String?) throws {
          try show(CaptureNotice(outcome: outcome, message: text, visibleFrame: frame))
        }
        if let advice {
          // Only watch a visible paste suggestion. Revising it keeps the original
          // dismissal deadline and must never publish a second capture result.
          func checkClipboard() {
            after(0.1) {
              guard self.active == id else { return }
              if advice.unchanged() { checkClipboard(); return }
              do { try render(advice.message(available: false)) }
              catch { self.dismiss() }
            }
          }
          let available = advice.unchanged()
          try render(advice.message(available: available))
          if available { checkClipboard() }
        } else {
          try render(message)
        }
        after(outcome.duration) {
          if self.active == id { self.dismiss() }
        }
      } catch {
        // Feedback is best effort. Never propagate a display failure back to delivery.
        dismiss()
      }
    }
    showWhenReady()
  }
}

enum AttachmentResult { case attached, unconfirmed, failed }

@discardableResult @MainActor func routeDelivery(
  _ target: PasteMode, feedback: Feedback, display: CGDirectDisplayID? = nil,
  copy: () throws -> Int, unchanged: @escaping (Int) -> Bool,
  hasAccessibility: () -> Bool = { true },
  attach: (Int) async -> AttachmentResult
) async -> CaptureOutcome {
  let change: Int
  do { change = try copy() } catch {
    feedback.report(.operationFailed,
      message: "Couldn’t copy to the clipboard. Capture the window again.", display: display)
    return .operationFailed
  }
  let stillCopied = unchanged(change)
  let outcome: CaptureOutcome
  var advice: PasteAdvice?
  if target == .copy {
    outcome = stillCopied ? .copied : .clipboardChanged
  } else {
    let attachment = stillCopied ? await attach(change) : .failed
    switch attachment {
    case .attached: outcome = .attached
    case .unconfirmed: outcome = .unconfirmed
    case .failed:
      let needsAccessibility = !hasAccessibility()
      let available = stillCopied && unchanged(change)
      outcome = needsAccessibility ? .permissionRequired : (available ? .deliveryFailed : .clipboardChanged)
      if needsAccessibility || available {
        advice = PasteAdvice(unchanged: { available && unchanged(change) }, needsAccessibility: needsAccessibility)
      }
    }
  }
  feedback.report(outcome, display: display, advice: advice)
  return outcome
}

@MainActor func restoreSession(
  _ anchor: ChatIdentity.Anchor, _ root: AXUIElement, _ valid: () -> Bool
) async -> Bool {
  guard let target = anchor.layout.last else { return false }
  var requested = false
  let end = ProcessInfo.processInfo.systemUptime + 2.5
  while ProcessInfo.processInfo.systemUptime < end {
    guard valid() else { return false }
    if let layout = ChatLayout.read() {
      let tabs = visibleTabs(root)
      guard tabs.isEmpty || tabs.map({ $0.node }) == anchor.nodes else { return false }
      switch ChatIdentity.resolve(target, layout, tabs, requested: requested) {
      case .ready: return anchor.matches(layout, tabs) && valid()
      case .wrong: return false
      case .waiting: break
      case .select(let i):
        guard anchor.matches(layout, tabs),
          layout.group.activeTabId == anchor.layout.group.activeTabId, valid(),
          AXUIElementPerformAction(tabs[i].node, kAXPressAction as CFString) == .success
        else { return false }
        requested = true
      }
    }
    await pause(100)
  }
  return false
}

// Count only inline image references in this composer, never images in the conversation.
func imageCount(_ fieldNode: AXUIElement) -> Int? {
  var queue = [fieldNode]
  var count = 0
  while let node = queue.popLast() {
    if (ax(node, "AXDOMClassList") as? [String])?.contains("node-nativeChatImageReference") == true
    {
      count += 1
    } else if field(node, "AXRole") != "AXStaticText" {
      guard let children = ax(node, "AXChildren") as? [AXUIElement] else { return nil }
      queue.append(contentsOf: children)
    }
  }
  return count
}

struct PasteUI {
  let active: () -> Bool
  let unchanged: () -> Bool
  let released: () -> Bool
  let window: () -> AXUIElement?
  var find: () -> AXUIElement?
  let focusedField: () -> AXUIElement?
  let requestFocus: (AXUIElement) -> Void
  let isEmpty: (AXUIElement) -> Bool
  let openTab: () -> Bool
  let sendPaste: () -> Bool
  let sessionValid: () -> Bool?
  let newSession: () -> Bool
  let images: (AXUIElement) -> Int?
  var stage: (DeliveryStage) -> Void = { _ in }
  var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
  var sleep: (UInt64) async -> Void = pause
}

@MainActor func paste(
  _ target: PasteMode, _ change: Int, _ pinned: ChatIdentity.Pinned?,
  configure: (inout PasteUI) -> Void = { _ in },
  stage: @escaping (DeliveryStage) -> Void = { _ in }
) async -> AttachmentResult {
  guard target != .copy, let app = orca, let snapshot = pinned, AXIsProcessTrusted(),
    CGPreflightPostEventAccess()
  else { return .failed }
  let root = appRoot(app)
  func valid() -> Bool {
    app.isActive && NSPasteboard.general.changeCount == change
      && element(root, "AXFocusedWindow") == snapshot.window
  }
  stage(.activation)
  app.activate(options: [])
  for _ in 0..<24 {
    if app.isActive, let window = element(root, "AXFocusedWindow") {
      guard window == snapshot.window else { return .failed }
      break
    }
    await pause(50)
  }
  guard valid() else { return .failed }
  let anchor = snapshot.anchor
  let direct = target == .current && (anchor == nil || anchor?.layout.active?.chat == true)
  guard direct || anchor != nil else { return .failed }
  if lastMode != target || lastDestination != snapshot.last
    || Date().timeIntervalSince(lastShot ?? .distantPast) >= 60
  {
    lastShot = nil
  }
  if lastDestination != snapshot.last { lastChat = nil }
  let open = wantsNew(target, lastChat, lastShot, Date())
  if !open && !direct {
    stage(.restore)
    guard let anchor, await restoreSession(anchor, root, valid) else { return .failed }
  }
  var destination = anchor
  var ui = PasteUI(
    active: { app.isActive }, unchanged: { NSPasteboard.general.changeCount == change },
    released: { CGEventSource.flagsState(.combinedSessionState).rawValue & 0x1e0000 == 0 },
    window: { element(root, "AXFocusedWindow") },
    find: {
      if direct, let box = snapshot.input, element(box, "AXWindow") == snapshot.window,
        isComposer(box)
      {
        return box
      }
      return composer(root)
    },
    focusedField: { focused(root) },
    requestFocus: { AXUIElementSetAttributeValue($0, "AXFocused" as CFString, kCFBooleanTrue) },
    isEmpty: { isEmptyDraft(field($0, "AXValue"), field($0, "AXDescription")) },
    openTab: {
      guard let anchor, let l = ChatLayout.read(),
        l.group.activeTabId == anchor.layout.group.activeTabId,
        anchor.matches(l, visibleTabs(root)), valid()
      else { return false }
      return shortcut(17, [.maskCommand, .maskAlternate], app)
    },
    sendPaste: { shortcut(9, .maskCommand, app) },
    sessionValid: {
      let l = ChatLayout.read()
      let tabs = visibleTabs(root)
      if tabs.isEmpty || !tabs.contains(where: { $0.selected }) { return nil }
      if direct {
        // The composer is only read when the UI-only path or a missing layout needs it.
        let box = anchor == nil || l == nil ? composer(root) : nil
        let result = snapshot.verify(l, tabs, box)
        if result == .confirmed, let l {
          if let destination { return destination.layout.last == l.last }
          destination = ChatIdentity.Anchor(
            window: snapshot.window, layout: l, nodes: snapshot.nodes)
        }
        switch result {
        case .confirmed: return true
        case .undetermined: return nil
        case .lost: return false
        }
      }
      guard let destination, let pin = destination.layout.last, let l else { return false }
      return destination.matches(l, tabs)
        && ChatIdentity.resolve(pin, l, tabs, requested: true) == .ready
    },
    newSession: {
      guard let anchor, let l = ChatLayout.read() else { return false }
      let tabs = visibleTabs(root)
      guard anchor.addedChat(l, tabs) != nil, valid() else { return false }
      destination = ChatIdentity.Anchor(window: anchor.window, layout: l, nodes: tabs.map { $0.node })
      return true
    }, images: imageCount, stage: stage)
  configure(&ui)
  let result = await routePaste(target, ui, opening: open, window: snapshot.window)
  guard result == .attached else { return result }
  lastMode = target
  lastDestination = destination?.layout.last
  return .attached
}

var lastMode: PasteMode?
var lastDestination: ChatTarget?
@MainActor func routePaste(
  _ target: PasteMode, _ ui: PasteUI, opening: Bool? = nil, window: AXUIElement? = nil
) async -> AttachmentResult {
  guard target != .copy else { return .failed }
  let needsNew = opening ?? wantsNew(target, lastChat, lastShot, Date())
  func safe(_ win: AXUIElement) -> Bool {
    !Task.isCancelled && ui.active() && ui.window() == win && ui.unchanged() && ui.released()
  }
  let deadline = ui.now() + 4.0
  var pinnedWindow: AXUIElement? = window
  var destination: AXUIElement?
  var openingTab = false
  var requestedFocus = false
  func wait(_ ms: UInt64) async {
    let remaining = Int(((deadline - ui.now()) * 1000).rounded())
    await ui.sleep(min(ms, UInt64(max(1, remaining))))
  }

  // Retry only observations. Never replay a keystroke, switch windows or follow
  // a different editor once this capture has been bound to a destination.
  while ui.now() < deadline {
    guard !Task.isCancelled, ui.active(), ui.unchanged() else {
      ui.stage(.window)
      return .failed
    }
    guard let win = ui.window() else {
      ui.stage(.window)
      await wait(80)
      continue
    }
    if let pinnedWindow, win != pinnedWindow {
      ui.stage(.window)
      return .failed
    }
    pinnedWindow = win
    guard ui.released() else {
      ui.stage(.keys)
      await wait(80)
      continue
    }

    if openingTab {
      ui.stage(.newTab)
      if let next = ui.focusedField(), ui.isEmpty(next) {
        guard ui.newSession() else {
          await wait(80)
          continue
        }
        destination = next
        openingTab = false
      }
    } else if destination == nil {
      ui.stage(needsNew ? .newTab : .composer)
      let candidate = needsNew ? nil : ui.find()
      guard candidate != nil || needsNew else {
        await wait(120)
        continue
      }
      if needsNew {
        guard ui.now() < deadline, safe(win), ui.openTab() else { return .failed }
        openingTab = true
        await wait(100)
        continue
      }
      destination = candidate
    }
    if let field = destination {
      ui.stage(.focus)
      if let current = ui.focusedField() {
        guard current == field else { return .failed }
        if ui.released() {
          ui.stage(.draft)
          guard !needsNew || ui.isEmpty(field) else { return .failed }
          guard let before = ui.images(field) else {
            await wait(80)
            continue
          }
          guard !needsNew || before == 0 else { return .failed }
          guard let matches = ui.sessionValid() else {
            ui.stage(.metadata)
            await wait(80)
            continue
          }
          guard matches else {
            ui.stage(.selection)
            return .failed
          }
          guard ui.focusedField() == field else {
            ui.stage(.focus)
            return .failed
          }
          guard ui.now() < deadline, safe(win) else {
            ui.stage(.window)
            return .failed
          }
          ui.stage(.paste)
          guard ui.sendPaste() else { return .failed }
          // Never retry the paste itself. A posted event is not an acknowledgement.
          let until = ui.now() + 2
          while true {
            guard ui.active(), ui.window() == win, ui.unchanged(), ui.focusedField() == field else {
              return .unconfirmed
            }
            if let after = ui.images(field), after == before + 1, ui.sessionValid() == true,
              ui.active(),
              ui.window() == win
            {
              break
            }
            guard !Task.isCancelled, ui.now() < until else {
              return .unconfirmed
            }
            await ui.sleep(80)
          }
          lastField = field
          lastShot = Date()
          lastChat = lastShot
          return .attached
        }
      } else if !requestedFocus {
        guard let matches = ui.sessionValid() else {
          ui.stage(.metadata)
          await wait(80)
          continue
        }
        guard matches else {
          ui.stage(.selection)
          return .failed
        }
        guard ui.now() < deadline, safe(win) else {
          ui.stage(.window)
          return .failed
        }
        ui.requestFocus(field)
        requestedFocus = true
      }
    }
    await wait(80)
  }
  return .failed
}
struct Failure: LocalizedError {
  let message: String
  init(_ s: String) { message = s }
  var errorDescription: String? { message }
}
func windowID(_ pid: pid_t) -> CGWindowID? {
  guard
    let items = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], 0)
      as? [[String: Any]]
  else { return nil }
  for row in items
  where row[kCGWindowOwnerPID as String] as? pid_t == pid
    && row[kCGWindowLayer as String] as? Int == 0
  {
    guard let bounds = row[kCGWindowBounds as String] as? [String: CGFloat],
      (bounds["Width"] ?? 0) > 5, (bounds["Height"] ?? 0) > 5,
      (row[kCGWindowAlpha as String] as? Double ?? 1) > 0
    else { continue }
    return row[kCGWindowNumber as String] as? CGWindowID
  }
  return nil
}
func frontFilter(_ pid: pid_t, _ id: CGWindowID) async throws -> (filter: SCContentFilter, frame: CGRect) {
  let all = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
  guard
    let window = all.windows.first(where: {
      $0.windowID == id && $0.owningApplication?.processID == pid && $0.isOnScreen
        && $0.windowLayer == 0
    })
  else { throw CaptureProblem.windowMissing }
  return (SCContentFilter(desktopIndependentWindow: window), window.frame)
}
func configuration(_ filter: SCContentFilter) throws -> SCStreamConfiguration {
  guard filter.style == .window else { throw Failure("Choose a single window.") }
  let c = SCStreamConfiguration()
  let rect = filter.contentRect
  let factor = min(CGFloat(filter.pointPixelScale), 4096 / max(1, rect.width, rect.height))
  c.width = Int((rect.width * factor).rounded())
  c.height = Int((rect.height * factor).rounded())
  guard c.width > 1, c.height > 1 else { throw Failure("Couldn’t determine the window size.") }
  c.showsCursor = false
  c.ignoreShadowsSingleWindow = true
  c.captureResolution = .best
  return c
}
func screenshot(_ filter: SCContentFilter) async throws -> CGImage {
  try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration(filter))
}
@MainActor func pickedWindow(
  _ filter: SCContentFilter, display: inout CGDirectDisplayID?
) async throws -> CGImage {
  #if compiler(>=6.1)
    if #available(macOS 15.2, *), let window = filter.includedWindows.first {
      guard !Feedback.shared.excludedWindows.contains(Int(window.windowID)) else {
        throw CaptureProblem.windowMissing
      }
      display = Feedback.shared.sourceDisplay(for: window.frame)
      return try await screenshot(filter)
    }
  #endif
  // Older pickers don't expose the selected window. Use the onscreen location
  // from the same frame without requesting access to all shareable content.
  let sample = try await SCScreenshotManager.captureSampleBuffer(
    contentFilter: filter, configuration: configuration(filter))
  let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
    as? [[SCStreamFrameInfo: Any]]
  let rect = attachments?.first?[.screenRect] as? NSDictionary
  if let rect, let frame = CGRect(dictionaryRepresentation: rect) {
    display = Feedback.shared.sourceDisplay(for: frame)
  }
  var image: CGImage?
  guard let buffer = sample.imageBuffer,
    VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image) == noErr, let image
  else { throw Failure("Couldn’t capture the window.") }
  return image
}
func accessible(_ app: NSRunningApplication, _ id: CGWindowID) -> String? {
  guard AXIsProcessTrusted(), app.isActive, windowID(app.processIdentifier) == id,
    let win = element(appRoot(app), "AXFocusedWindow"),
    let rows = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]],
    let title = rows.first?[kCGWindowName as String] as? String, !title.isEmpty,
    field(win, "AXTitle") == title
  else { return nil }
  var parts = [String]()
  var total = 0
  var visited = 0
  let until = Date().addingTimeInterval(1)
  func visit(_ e: AXUIElement, _ depth: Int) {
    guard depth < 30, visited < 800, total < 10000, Date() < until else { return }
    visited += 1
    let role = field(e, "AXRole")
    if ["AXTextField", "AXTextArea", "AXComboBox", "AXSecureTextField"].contains(role)
      || field(e, "AXSubrole") == "AXSecureTextField"
    {
      return
    }
    if role == "AXStaticText" {
      let text = field(e, "AXValue").trimmingCharacters(in: .whitespacesAndNewlines)
      if !text.isEmpty {
        parts.append(String(text.prefix(10000 - total)))
        total += text.count
      }
    } else {
      for child in ax(e, "AXChildren") as? [AXUIElement] ?? [] { visit(child, depth + 1) }
    }
  }
  visit(win, 0)
  guard app.isActive, windowID(app.processIdentifier) == id,
    element(appRoot(app), "AXFocusedWindow") == win
  else { return nil }
  return parts.isEmpty ? nil : parts.joined(separator: "\n")
}
// A visible appendix travels with the screenshot even when the host re-encodes PNGs.
@MainActor func appendix(_ image: CGImage, _ text: String) -> CGImage? {
  let width = max(900, image.width)
  let paragraph = NSMutableParagraphStyle()
  paragraph.lineBreakMode = .byCharWrapping
  let content = NSAttributedString(
    string: text,
    attributes: [
      .font: NSFont.systemFont(ofSize: 20), .foregroundColor: NSColor.black,
      .paragraphStyle: paragraph,
    ])
  let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
  let size = NSSize(width: width - 48, height: 20000)
  let h = Int(ceil(content.boundingRect(with: size, options: options).height)) + 48
  guard h < 20000, width * (image.height + h) <= 32_000_000,
    let ctx = CGContext(
      data: nil, width: width, height: image.height + h, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
  else { return nil }
  ctx.setFillColor(CGColor(gray: 1, alpha: 1))
  ctx.fill(CGRect(x: 0, y: 0, width: width, height: h + image.height))
  ctx.draw(
    image, in: CGRect(x: (width - image.width) / 2, y: h, width: image.width, height: image.height))
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
  content.draw(with: NSRect(x: 24, y: 24, width: width - 48, height: h - 48), options: options)
  NSGraphicsContext.restoreGraphicsState()
  return ctx.makeImage()
}

@MainActor func preview(_ image: CGImage, _ text: String?) throws -> CGImage {
  guard let text else { return image }
  let a = NSAlert()
  a.messageText = "Window text"
  a.informativeText =
    "This may include offscreen information. If you approve it, the text will appear below the screenshot in the same image."
  let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 420, height: 220))
  let view = NSTextView(frame: scroll.bounds)
  view.isEditable = false
  view.string = text
  scroll.documentView = view
  scroll.hasVerticalScroller = true
  a.accessoryView = scroll
  a.addButton(withTitle: "Image only")
  a.addButton(withTitle: "Include text")
  a.addButton(withTitle: "Cancel")
  NSApp.activate(ignoringOtherApps: true)
  switch a.runModal() {
  case .alertFirstButtonReturn: return image
  case .alertSecondButtonReturn:
    guard let combined = appendix(image, text) else {
      throw CaptureProblem.text
    }
    return combined
  default: throw CancellationError()
  }
}
// Writes the validation state at the moment a delivery fails, so the exact cause
// can be read from ~/Library/Caches/local.pencere/last-failure.
@MainActor func captureFailure(_ reason: DeliveryStage, _ pinned: ChatIdentity.Pinned?) {
  guard let app = orca else { return }
  let root = appRoot(app)
  AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
  let layout = ChatLayout.read()
  let tabs = visibleTabs(root)
  let box = composer(root)
  var lines = [String]()
  lines.append("reason=\(reason)")
  lines.append(
    "pinned=\(pinned != nil) anchor=\(pinned?.anchor != nil) input=\(pinned?.input != nil) "
      + "last=\(pinned?.last.map { String($0.orcaSessionId.prefix(8)) } ?? "nil")")
  if let l = layout {
    lines.append(
      "layout=ok groups=\(l.groups.count) tabs=\(l.tabs.count) "
        + "active='\(l.active?.title ?? "?")' chat=\(l.active?.chat ?? false)")
    for (i, t) in l.tabs.enumerated() {
      lines.append(
        "  dbTab[\(i)] group=\(t.groupId.prefix(8)) chat=\(t.chat) "
          + "active=\(t.id == l.group.activeTabId) title='\(t.title.prefix(45))'")
    }
    lines.append("agrees=\(ChatIdentity.agrees(l, tabs))")
    if let pinned {
      lines.append("verify=\(pinned.verify(l, tabs, box))")
    }
  } else {
    lines.append("layout=nil")
  }
  lines.append("visibleTabs=\(tabs.count) selected=\(tabs.filter { $0.selected }.count) composer=\(box != nil)")
  for (i, t) in tabs.enumerated() {
    lines.append("  tab[\(i)] sel=\(t.selected) title='\(t.title.prefix(40))'")
  }
  try? lines.joined(separator: "\n").write(
    to: cache.appendingPathComponent("last-failure"), atomically: true, encoding: .utf8)
}
@MainActor struct DeliveryIO {
  let copy: (Data) throws -> Int
  let unchanged: (Int) -> Bool
  let hasAccessibility: () -> Bool
  let attach: (PasteMode, Int, ChatIdentity.Pinned?) async -> AttachmentResult

  static let live = DeliveryIO(copy: { data in
    let board = NSPasteboard.general
    // Keep our own generation. A later changeCount may already belong to another app.
    let generation = board.clearContents()
    guard board.setData(data, forType: .png) else {
      throw Failure("Couldn’t copy the screenshot to the clipboard.")
    }
    return generation
  }, unchanged: { NSPasteboard.general.changeCount == $0 },
  hasAccessibility: { AXIsProcessTrusted() && CGPreflightPostEventAccess() },
  attach: { target, change, pinned in
    var reason = DeliveryStage.snapshot
    let result = await paste(target, change, pinned, stage: { reason = $0 })
    switch result {
    case .attached: DeliveryStage.attached.record()
    case .unconfirmed: DeliveryStage.unconfirmed.record()
    case .failed:
      reason.record()
      captureFailure(reason, pinned)
    }
    return result
  })

  func capture(settings: [String: Any], pinned: ChatIdentity.Pinned?, feedback: Feedback,
    _ source: (inout CGDirectDisplayID?) async throws -> (CGImage, String?)
  ) async {
    var display: CGDirectDisplayID?
    do {
      let (image, text) = try await source(&display)
      let output = try preview(image, text)
      guard let data = NSBitmapImageRep(cgImage: output).representation(using: .png, properties: [:])
      else { throw CaptureProblem.png }
      let target = PasteMode(rawValue: settings["target"] as? String ?? "current") ?? .copy
      await routeDelivery(target, feedback: feedback, display: display,
        copy: { try copy(data) }, unchanged: unchanged, hasAccessibility: hasAccessibility
      ) { change in await attach(target, change, pinned) }
    } catch { feedback.reportFailure(error, display: display) }
  }
}
struct Trigger {
  var locked = false
  mutating func fire(_ flags: UInt64, _ alternate: Bool) -> Bool {
    // NX_DEVICELCMDKEYMASK and NX_DEVICERCMDKEYMASK. Never read typed keys.
    if flags & 0x1c0000 == 0 { locked = false }
    let match =
      alternate
      ? flags & 0x1e0000 == 0x1c0000 : flags & 0x18 == 0x18 && flags & 0x1e0000 == 0x100000
    if !match || locked { return false }
    locked = true
    return true
  }
}
@MainActor final class Listener: NSObject {
  // Ignore a chord already held when the worker starts or recovers.
  var trigger = Trigger(locked: true), busy = false, settings = options(), tick = 0
  var pickerSession: PickerSession?
  var item: NSStatusItem?
  let source = CommandLine.arguments.last!
  // Orca keeps this plugin's worker alive while its status bar item is enabled.
  let worker = getppid()
  func start() {
    guard worker > 1, !session.current(source), orca != nil, getppid() == worker else { exit(0) }
    let expectedOwner = CommandLine.arguments.count == 4 ? CommandLine.arguments[2] : nil
    do {
      guard try session.claim(source, worker: worker, expectedOwner: expectedOwner) else { exit(0) }
    } catch {
      exit(1)
    }
    let bar = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    bar.button?.image =
      NSImage(systemSymbolName: "macwindow.badge.plus", accessibilityDescription: "AppShot for Orca")
      ?? NSImage(systemSymbolName: "macwindow", accessibilityDescription: "AppShot for Orca")
    bar.button?.toolTip = "AppShot for Orca"
    let menu = NSMenu()
    for (name, action) in [("Choose window…", #selector(pick)), ("Disable shortcut", #selector(disableShortcut))]
    {
      menu.addItem(withTitle: name, action: action, keyEquivalent: "").target = self
    }
    bar.menu = menu
    item = bar
    Timer.scheduledTimer(withTimeInterval: 0.035, repeats: true) { _ in
      MainActor.assumeIsolated { self.poll() }
    }.tolerance = 0.008
  }
  @objc func disableShortcut() {
    do {
      try session.disable(from: .menu)
      exit(0)
    } catch {
      Feedback.shared.shortcutDisableFailed()
    }
  }
  func stop() {
    try? session.release()
    exit(0)
  }
  var ownsShortcut: Bool {
    getppid() == worker && session.mine && FileManager.default.fileExists(atPath: source)
      && FileManager.default.isExecutableFile(atPath: CommandLine.arguments[0]) && orca != nil
  }
  func poll() {
    tick += 1
    if tick % 8 == 0 {
      guard ownsShortcut else { stop(); return }
      let request = cache.appendingPathComponent("pick-request")
      if let token = try? String(contentsOf: request, encoding: .utf8) {
        try? FileManager.default.removeItem(at: request)
        if token == String(getpid()), !busy { pick() }
      }
      if tick % 32 == 0 {
        if !busy { settings = options() }
        if !busy, let a = orca, a.isActive, AXIsProcessTrusted(), let e = focused(appRoot(a)) {
          let id = ChatLayout.read()?.last
          if lastField != e || lastDestination != id {
            lastShot = nil
            lastChat = Date()
          } else if CGEventSource.secondsSinceLastEventType(
            .combinedSessionState, eventType: .keyDown) < 1.2
            || CGEventSource.secondsSinceLastEventType(
              .combinedSessionState, eventType: .leftMouseDown) < 1.2
          {
            lastChat = Date()
          }
          lastDestination = id
          lastField = e
        }
      }
    }
    let flags = CGEventSource.flagsState(.combinedSessionState).rawValue
    guard trigger.fire(flags, settings["shortcut"] as? String == "alternate"), !busy else { return }
    guard ownsShortcut else { stop(); return }
    guard let app = wm.frontmostApplication, app.processIdentifier != getpid() else {
      Feedback.shared.reportFailure(CaptureProblem.windowMissing)
      return
    }
    guard CGPreflightScreenCaptureAccess() else {
      if !CGRequestScreenCaptureAccess() {
        Feedback.shared.reportFailure(CaptureProblem.screenPermission)
      }
      return
    }
    let destination = ChatIdentity.capture()
    let pid = app.processIdentifier
    guard let id = windowID(pid) else {
      Feedback.shared.reportFailure(CaptureProblem.windowMissing)
      return
    }
    busy = true
    Task {
      defer { busy = false }
      await Self.captureShortcut(settings: settings, pinned: destination, feedback: .shared, io: .live) {
        display, includeText in
        let source = try await frontFilter(pid, id)
        display = Feedback.shared.sourceDisplay(for: source.frame)
        guard app.isActive, windowID(pid) == id else { throw CaptureProblem.windowChanged }
        let image = try await screenshot(source.filter)
        let text = includeText ? accessible(app, id) : nil
        for _ in 0..<100 {
          if CGEventSource.flagsState(.combinedSessionState).rawValue & 0x1c0000 == 0 { break }
          await pause(25)
        }
        guard app.isActive, windowID(pid) == id else {
          throw CaptureProblem.windowChanged
        }
        return (image, text)
      }
    }
  }
  static func captureShortcut(settings: [String: Any], pinned: ChatIdentity.Pinned?,
    feedback: Feedback, io: DeliveryIO,
    source: (inout CGDirectDisplayID?, Bool) async throws -> (CGImage, String?)
  ) async {
    await io.capture(settings: settings, pinned: pinned, feedback: feedback) { display in
      try await source(&display, settings["text"] as? Bool == true)
    }
  }
  @objc func pick() {
    guard !busy else { return }
    settings = options()
    guard let picker = PickerSession(
      feedback: .shared, settings: settings, capture: { ChatIdentity.capture() },
      standalone: mode == "pick", terminate: { exit(0) }, finished: { [weak self] in
        self?.pickerSession = nil
        self?.busy = false
      })
    else {
      if mode == "pick" { exit(0) }
      return
    }
    busy = true
    pickerSession = picker
    picker.present()
  }
}

@MainActor final class PickerSession: NSObject, SCContentSharingPickerObserver {
  private let feedback: Feedback
  private let configuration: SCContentSharingPickerConfiguration
  private let settings: [String: Any]
  private let pinned: ChatIdentity.Pinned?
  private let standaloneExit: (() -> Void)?
  private let finished: () -> Void
  private var picker: SCContentSharingPicker?
  private var resolved = false

  init?(feedback: Feedback, settings: [String: Any], capture: () -> ChatIdentity.Pinned?,
    standalone: Bool, terminate: @escaping () -> Void, finished: @escaping () -> Void = {}
  ) {
    guard let configuration = feedback.beginPicker() else { return nil }
    self.feedback = feedback
    self.configuration = configuration
    self.settings = settings
    pinned = capture()
    standaloneExit = standalone ? terminate : nil
    self.finished = finished
  }

  func present() {
    let picker = SCContentSharingPicker.shared
    self.picker = picker
    picker.defaultConfiguration = configuration
    picker.add(self)
    picker.isActive = true
    picker.present(using: .window)
  }

  func complete(_ delivery: (ChatIdentity.Pinned?) async -> Void = { _ in }) async {
    // The system may already have queued more events for this presentation.
    guard !resolved else { return }
    resolved = true
    picker?.remove(self)
    picker?.isActive = false
    await delivery(pinned)
    feedback.endPicker()
    finished()
    if let standaloneExit { feedback.whenDismissed(standaloneExit) }
  }

  nonisolated func contentSharingPicker(
    _ picker: SCContentSharingPicker, didCancelFor stream: SCStream?
  ) {
    Task { @MainActor in await self.complete() }
  }
  nonisolated func contentSharingPickerStartDidFailWithError(_ error: Error) {
    Task { @MainActor in
      await self.complete { _ in self.feedback.reportFailure(error, fallback: .picker) }
    }
  }
  func selectedWindow(io: DeliveryIO, source: (inout CGDirectDisplayID?) async throws -> CGImage) async {
    await complete { pinned in
      await io.capture(settings: settings, pinned: pinned, feedback: feedback) { display in
        (try await source(&display), nil)
      }
    }
  }
  nonisolated func contentSharingPicker(
    _ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?
  ) {
    Task { @MainActor in
      await self.selectedWindow(io: .live) { try await pickedWindow(filter, display: &$0) }
    }
  }
}
@MainActor func testWindow() async throws {
  guard CGPreflightScreenCaptureAccess() else {
    throw Failure("Allow screen recording to run the test.")
  }
  let w = NSWindow(
    contentRect: NSRect(x: 80, y: 80, width: 320, height: 180), styleMask: .borderless,
    backing: .buffered, defer: false)
  w.backgroundColor = NSColor.systemRed
  w.hasShadow = false
  w.isReleasedWhenClosed = false
  let block = NSView(frame: NSRect(x: 160, y: 0, width: 160, height: 180))
  block.wantsLayer = true
  block.layer?.backgroundColor = NSColor.systemBlue.cgColor
  w.contentView!.addSubview(block)
  w.orderFrontRegardless()
  w.display()
  defer { w.orderOut(nil) }
  await pause(450)
  let filter = try await frontFilter(getpid(), CGWindowID(w.windowNumber)).filter
  let img = try await screenshot(filter)
  guard let combined = appendix(img, "Window text test"), combined.height > img.height,
    combined.width >= img.width
  else { throw Failure("The image and text test failed.") }
  let rep = NSBitmapImageRep(cgImage: img)
  guard abs(Double(img.width) / Double(img.height) - 16 / 9.0) < 0.02,
    let a = rep.colorAt(x: img.width / 4, y: img.height / 2)?.usingColorSpace(.sRGB),
    let b = rep.colorAt(x: 3 * img.width / 4, y: img.height / 2)?.usingColorSpace(.sRGB),
    a.redComponent > a.blueComponent, b.blueComponent > b.redComponent
  else { throw Failure("The color or size test failed.") }
  print("Single-window test passed · \(img.width) × \(img.height) · both colors verified.")
}
func unitTests() {
  var t = Trigger()
  precondition(!t.fire(0x100008, false) && t.fire(0x100018, false))
  precondition(!t.fire(0x100018, false) && !t.fire(0x100010, false) && !t.fire(0x100018, false))
  precondition(!t.fire(0, false) && t.fire(0x1c0000, true))
  precondition(isEmptyDraft("Ask anything\n", "Ask anything"))
  precondition(!isEmptyDraft("Image #1", "Ask anything"))
  let now = Date()
  precondition(!wantsNew(.current, nil, nil, now))
  precondition(wantsNew(.auto, now.addingTimeInterval(-60), nil, now))
  precondition(!wantsNew(.auto, now.addingTimeInterval(-59), nil, now))
  precondition(!wantsNew(.new, nil, now.addingTimeInterval(-30), now))
  precondition(wantsNew(.new, now, nil, now))
  print("Shortcut and destination checks passed.")
}
// CLI entry point
if mode == "unit" {
  unitTests()
  exit(0)
}
if mode == "enable" || mode == "disable" {
  do {
    if mode == "enable" { try session.enable() }
    else { try session.disable(from: .worker) }
    exit(0)
  } catch {
    FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
    exit(1)
  }
}
if mode == "status" {
  let source = CommandLine.arguments.dropFirst(2).first
  var info: [String: Any] = [
    "running": session.current(source), "screen": CGPreflightScreenCaptureAccess(), "ax": AXIsProcessTrusted(),
    "post": CGPreflightPostEventAccess(),
  ]
  if let t = ChatLayout.read()?.last { info["targetID"] = String(t.orcaSessionId.prefix(8)) }
  print(String(data: try! JSONSerialization.data(withJSONObject: info), encoding: .utf8)!)
  exit(0)
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let listener = MainActor.assumeIsolated { Listener() }
Task { @MainActor in
  switch mode {
  case "test":
    do {
      try await testWindow()
      exit(0)
    } catch {
      print(error.localizedDescription)
      exit(1)
    }
  case "start": listener.start()
  case "pick": listener.pick()
  case "permissions":
    if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
    if !AXIsProcessTrusted() {
      _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }
    print("Refresh the status after changing permissions.")
    exit(0)
  default: exit(2)
  }
}
app.run()
