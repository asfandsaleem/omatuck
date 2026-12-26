import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import qs.Commons
import "DockModel.js" as DockModel

// An app dock that shows on floating workspaces. A floating workspace has no
// tiles to hand the apps out, so the dock gives back a place to find them:
// pinned apps, running apps, and a grid of every app.
Item {
  id: root

  property var shell: null
  property var manifest: null
  property string omarchyPath: ""

  // Third-party plugins get a capability-scoped shell object with no
  // shellConfig, so the dock's settings are read from shell.json directly.
  // The shell rewrites the file on every settings save; the watch keeps the
  // dock in step either way.
  property var userShellConfig: ({})
  property var defaultShellConfig: ({})
  // False until the watched shell.json has been read once. Pin writes before
  // then would compute from an empty list and wipe the saved pins.
  property bool configReady: false

  readonly property string userShellConfigPath: {
    var configHome = Quickshell.env("XDG_CONFIG_HOME") || (Quickshell.env("HOME") + "/.config")
    return configHome + "/omarchy/shell.json"
  }
  readonly property string defaultShellConfigPath: root.omarchyPath + "/config/omarchy/shell.json"
  readonly property string socialBrowserStatePath: {
    var stateHome = Quickshell.env("XDG_STATE_HOME") || (Quickshell.env("HOME") + "/.local/state")
    return stateHome + "/social-listener/browser.json"
  }

  property var socialBrowserPids: ({})

  function parseSocialBrowserState(text) {
    var next = {}
    try {
      var parsed = JSON.parse(text)
      var pids = parsed && parsed.pids
      if (Array.isArray(pids)) {
        for (var i = 0; i < pids.length; i++) {
          var pid = Number(pids[i])
          if (pid > 0) next[String(pid)] = true
        }
      }
    } catch (e) {
      // A missing or half-written state file means no exclusions.
    }
    root.socialBrowserPids = next
  }

  function dockSection(config) {
    return config && typeof config === "object" && config.dock && typeof config.dock === "object" ? config.dock : ({})
  }

  readonly property var dockConfig: {
    // The file (watched below) is the source of truth: omarchy-dock writes
    // shell.json directly and the shell's live shellConfig does not pick the
    // change up, so preferring it leaves pins stale.
    var fromFile = dockSection(root.userShellConfig)
    if (fromFile && Object.keys(fromFile).length > 0) return fromFile
    var live = shell && shell.shellConfig
    return live ? dockSection(live) : ({})
  }
  readonly property var defaultDockConfig: dockSection(root.defaultShellConfig)

  // Live tile-setting overrides: the settings card writes omatuck's settings
  // file through dock-config for persistence, but that round-trip takes
  // seconds. Overrides apply the moment a control moves and are dropped once
  // the file watch delivers the saved values back.
  property var tileOverrides: ({})
  onDockConfigChanged: { pendingPins = null; tileOverrides = ({}) }

  function setTileLive(key, value) {
    var o = {}
    for (var k in tileOverrides) o[k] = tileOverrides[k]
    o[key] = value
    tileOverrides = o
  }

  // Tile settings persist in a file only dock-config writes, so settings
  // saves can never race the shell's or omarchy-dock's shell.json writes.
  // Values saved earlier under shell.json's dock.tiles still apply as a
  // fallback beneath this file's values.
  readonly property string tileSettingsPath: {
    var configHome = Quickshell.env("XDG_CONFIG_HOME") || (Quickshell.env("HOME") + "/.config")
    return configHome + "/omarchy/omatuck/settings.json"
  }
  property var tileFileSettings: ({})

  function parseTileSettings(text) {
    try {
      var parsed = JSON.parse(text)
      root.tileFileSettings = parsed && typeof parsed === "object" && !Array.isArray(parsed) ? parsed : ({})
    } catch (e) {
      root.tileFileSettings = ({})
    }
    // The file has caught up with whatever the settings card previewed.
    root.tileOverrides = ({})
  }

  // Minimized-tile appearance knobs: defaults, then legacy shell.json
  // dock.tiles, then the dock-config file, then live overrides on top.
  readonly property var tiles: {
    var t = dockConfig.tiles || {}
    var f = tileFileSettings || {}
    var o = tileOverrides || {}
    var src = {}
    for (var k in t) src[k] = t[k]
    for (var k in f) src[k] = f[k]
    for (var k in o) src[k] = o[k]
    function num(v, d) { var n = Number(v); return isNaN(n) ? d : n }
    function str(v, d) { return v === undefined || v === null ? d : String(v) }
    var style = str(src.style, "mono")
    return {
      iconScale: num(src.iconScale, 1),
      style: style === "color" ? "color" : "mono",
      tintMode: str(src.tintMode, "white"),
      tint: str(src.tint, "#ffffff"),
      width: num(src.width, 1.9),
      height: num(src.height, 0.62),
      animation: num(src.animation, 1),
      showTitle: src.showTitle !== false && src.showTitle !== "false",
    }
  }

  readonly property var appLibrary: shell ? shell.appLibrary : null

  // Called by the menu entry point (Menu.qml) when the Omarchy menu summons
  // this plugin: opens the app grid.
  function openAppGrid() { appGrid.open() }

  readonly property string position: DockModel.normalizePosition(dockConfig.position)
  readonly property bool vertical: DockModel.isVertical(position)
  // omarchy-dock visibility "hidden" is the auto-hide mode; the retired
  // autohide key only matters for shell.json files that predate it.
  readonly property bool autohide: dockConfig.visibility !== undefined
    ? dockConfig.visibility === "hidden"
    : dockConfig.autohide === true

  // The dock's order for the session, as desktop ids, set when the user moves
  // an app: a drag moves it, and keeping it in the dock puts it at the end. An
  // app the order does not know yet goes at the end. Pins are saved in this
  // order.
  property var order: []

  // A reorder shows at once rather than when the saved config comes back.
  property var pendingPins: null

  // Entries that can claim a terminal app's window: those run in a terminal,
  // and those that hand the terminal an app id of their own.
  readonly property var terminalEntries: {
    var values = DesktopEntries.applications.values
    var out = []
    for (var i = 0; i < values.length; i++) {
      var entry = values[i]
      if (entry.runInTerminal || String(entry.execString || "").indexOf("--app-id=") >= 0)
        out.push({ id: entry.id, execString: entry.execString, command: entry.command, runInTerminal: entry.runInTerminal })
    }
    return out
  }

  function entryForAppId(appId) {
    var entry = DesktopEntries.heuristicLookup(appId)
    // Hidden duplicate entries (e.g. com.google.Chrome, NoDisplay=true) can win
    // the heuristic while the visible entry for the same app loses. A noDisplay
    // result hides the menu's Options rows and breaks pinning, so prefer a
    // visible entry that claims the same app id.
    if (entry && entry.noDisplay) {
      var values = DesktopEntries.applications.values
      for (var i = 0; i < values.length; i++) {
        var candidate = values[i]
        if (!candidate.noDisplay && (candidate.id === appId || candidate.startupClass === appId))
          return candidate
      }
    }
    if (entry) return entry
    var id = DockModel.claimingEntryId(appId, root.terminalEntries)
    return id ? DesktopEntries.byId(id) : null
  }

  // A pinned app that is not installed has nothing to launch, so it is left
  // out until it is. Windows are matched to the desktop entry that claims them.
  readonly property var items: {
    var appsRevision = DesktopEntries.applications.values.length
    var socialPids = root.socialBrowserPids
    var pinned = (root.pendingPins || DockModel.pinnedIds(dockConfig, defaultDockConfig)).filter(function(id) {
      return !!DesktopEntries.byId(id)
    })

    var windows = []
    var toplevels = Hyprland.toplevels.values
    for (var i = 0; i < toplevels.length; i++) {
      var toplevel = toplevels[i].wayland
      if (!toplevel || !toplevel.appId || toplevel.parent) continue
      var ipc = toplevels[i].lastIpcObject || {}
      var pid = Number(ipc.pid || 0)
      var workspace = toplevels[i].workspace
      var minimized = !!workspace && DockModel.isMinimizedWorkspace(workspace.name)
      // Excluded apps stay out of the dock — unless the window is minimized,
      // when the dock is the only way back to it.
      if (!minimized && (socialPids[String(pid)] === true || toplevel.appId === "SocialListener")) continue
      var entry = root.entryForAppId(toplevel.appId)
      windows.push({
        key: entry ? entry.id : toplevel.appId,
        // Agent windows have no desktop entry but belong in the dock like any
        // running app; stock omarchy.dock hides them, macOS shows them.
        hasEntry: (!!entry && !entry.noDisplay) || toplevel.appId === "org.omarchy.agent",
        workspaceId: workspace ? workspace.id : -1,
        workspaceName: workspace ? String(workspace.name || "") : "",
        minimized: minimized,
        urgent: !!toplevels[i].urgent,
        title: String(toplevels[i].title || ""),
        address: toplevels[i].address,
        pid: pid,
        tags: ipc.tags || [],
        toplevel: toplevel
      })
    }

    var runningKeys = {}
    for (var w = 0; w < windows.length; w++) runningKeys[windows[w].key] = true
    root.runningWindowKeys = runningKeys
    root.minimizedItems = DockModel.minimizedTiles(windows)

    var built = DockModel.orderItems(DockModel.buildItems(pinned, windows), root.order)
    return built.filter(function(item) {
      if (item.pinned === true || root.removedKeys[item.key] !== true) return true
      for (var i = 0; i < item.windows.length; i++) {
        if (item.windows[i].minimized) return true
      }
      return false
    })
  }

  readonly property var itemsByKey: {
    var byKey = {}
    for (var i = 0; i < root.items.length; i++) byKey[root.items[i].key] = root.items[i]
    return byKey
  }

  function itemFor(key) {
    return root.itemsByKey[key] || null
  }

  // The dock's slots follow this model rather than the items list itself, so
  // a slot survives a window opening or closing instead of being rebuilt
  // under the pointer, and a reorder moves slots rather than replacing them.
  property alias itemModel: itemModel

  ListModel { id: itemModel }

  onItemsChanged: syncItemModel()

  function shownKeys() {
    return root.items.map(function(item) { return item.key })
  }

  function syncItemModel() {
    // A removed app that is no longer running loses its removal, so
    // launching it again shows it in the dock like any running app.
    var stillRemoved = {}
    var changed = false
    for (var removedKey in root.removedKeys) {
      if (root.runningWindowKeys[removedKey] === true) stillRemoved[removedKey] = true
      else changed = true
    }
    if (changed) root.removedKeys = stillRemoved

    var keys = root.items.map(function(item) { return item.key })
    for (var i = 0; i < keys.length; i++) {
      if (i < itemModel.count && itemModel.get(i).key === keys[i]) continue
      var found = -1
      for (var j = i + 1; j < itemModel.count; j++) {
        if (itemModel.get(j).key === keys[i]) { found = j; break }
      }
      if (found >= 0) itemModel.move(found, i, 1)
      else itemModel.insert(i, { key: keys[i] })
    }
    if (itemModel.count > keys.length) itemModel.remove(keys.length, itemModel.count - keys.length)
    root.settleLaunches()
    root.requestAgentIconScans()
  }

  // Agent windows all share the org.omarchy.agent class, which has no desktop
  // entry, so without help they draw the theme's generic icon. Which agent is
  // running is only visible in the process tree, so agent-icon resolves the
  // provider once per window address and the result is cached here.
  property var agentIcons: ({})
  property var agentProviders: ({})
  property var agentIconPending: ({})
  property var agentIconQueue: []
  property var agentIconCurrent: null

  // Display names for the provider ids agent-icon can resolve, matching what
  // the agents panel calls them.
  readonly property var agentNames: ({
    agy: "Antigravity", claude: "Claude", codex: "Codex", copilot: "GitHub Copilot",
    cursor: "Cursor", deepseek: "DeepSeek", devin: "Devin", fireworks: "Fireworks",
    grokbot: "Grok Bot", grok: "Grok", hermes: "Hermes", kimchi: "Kimchi",
    kimi: "Kimi", minimax: "MiniMax", muse: "Muse", ollama: "Ollama",
    opencode: "OpenCode", openrouter: "OpenRouter", qwen: "Qwen",
    synthetic: "Synthetic", vibe: "Mistral Vibe", zai: "Z.ai"
  })

  readonly property string agentIconScript: String(Qt.resolvedUrl("agent-icon")).replace(/^file:\/\//, "")

  function agentIconFor(item) {
    if (!item) return ""
    for (var i = 0; i < item.windows.length; i++) {
      var url = root.agentIcons[String(item.windows[i].address || "")]
      if (url) return url
    }
    return ""
  }

  function agentProviderFor(item) {
    if (!item) return ""
    for (var i = 0; i < item.windows.length; i++) {
      var id = root.agentProviders[String(item.windows[i].address || "")]
      if (id) return id
    }
    return ""
  }

  function requestAgentIconScans() {
    var added = false
    for (var i = 0; i < root.items.length; i++) {
      var item = root.items[i]
      if (item.key !== "org.omarchy.agent") continue
      for (var j = 0; j < item.windows.length; j++) {
        var window = item.windows[j]
        var address = String(window.address || "")
        if (!address || !window.pid) continue
        if (root.agentIcons[address] !== undefined || root.agentIconPending[address]) continue
        var pending = Object.assign({}, root.agentIconPending)
        pending[address] = true
        root.agentIconPending = pending
        root.agentIconQueue = root.agentIconQueue.concat([{ address: address, pid: window.pid }])
        added = true
      }
    }
    if (added) pumpAgentIconQueue()
  }

  function pumpAgentIconQueue() {
    if (agentIconProc.running || root.agentIconQueue.length === 0) return
    var job = root.agentIconQueue[0]
    root.agentIconQueue = root.agentIconQueue.slice(1)
    root.agentIconCurrent = job
    agentIconProc.command = [root.agentIconScript, String(job.pid)]
    agentIconProc.running = true
  }

  function finishAgentIconScan(text) {
    var job = root.agentIconCurrent
    root.agentIconCurrent = null
    if (job) {
      // agent-icon prints an absolute icon path, or a bare provider id when
      // nothing resolved — the latter still maps to the bundled brand svg.
      var out = String(text || "").trim().split(/\s+/)[0]
      var icons = Object.assign({}, root.agentIcons)
      icons[job.address] = out
        ? (out.charAt(0) === "/" ? "file://" + out
           : "file://" + root.omarchyPath + "/shell/plugins/agents/assets/" + out + ".svg")
        : ""
      root.agentIcons = icons
      // The provider id is the file's basename whether the script returned a
      // plugin png, a bundled svg, or a bare id.
      var providers = Object.assign({}, root.agentProviders)
      providers[job.address] = out ? out.replace(/^.*\//, "").replace(/\.[^.]*$/, "") : ""
      root.agentProviders = providers
    }
    pumpAgentIconQueue()
  }

  Process {
    id: agentIconProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.finishAgentIconScan(text)
    }
    onRunningChanged: {
      if (!running && root.agentIconCurrent) root.finishAgentIconScan("")
    }
  }

  // An app launched from the dock pulses its dot until a new window of it
  // shows up, or for ten seconds if none does.
  property var launches: ({})
  readonly property int launchTimeout: 10000

  function isLaunching(key) {
    return root.launches[key] !== undefined
  }

  function settleLaunches() {
    var next = {}
    var changed = false
    var now = Date.now()
    for (var key in root.launches) {
      var launch = root.launches[key]
      var item = root.itemsByKey[key]
      var windows = item ? item.windows.length : 0
      if (windows > launch.windows || now - launch.at > root.launchTimeout) changed = true
      else next[key] = launch
    }
    if (changed) root.launches = next
  }

  Timer {
    interval: 1000
    repeat: true
    running: Object.keys(root.launches).length > 0
    onTriggered: root.settleLaunches()
  }

  function entryFor(item) {
    return item ? DesktopEntries.byId(item.key) : null
  }

  function iconFor(item) {
    var agentIcon = item && item.key === "org.omarchy.agent" ? root.agentIconFor(item) : ""
    if (agentIcon) return agentIcon
    var entry = entryFor(item)
    var icon = entry && entry.icon ? entry.icon : (item ? item.key : "")
    return root.appLibrary ? root.appLibrary.iconSource(icon) : Quickshell.iconPath(icon, true)
  }

  function launch(item) {
    var entry = entryFor(item)
    if (!entry) return
    var next = Object.assign({}, root.launches)
    next[item.key] = { at: Date.now(), windows: item.windows.length }
    root.launches = next
    root.launchEntry(entry)
  }

  function launchEntry(entry) {
    if (entry && root.appLibrary) root.appLibrary.launch(entry.id, entry.name)
  }

  // Address of the window Hyprland last reported as active. toplevel.activated
  // can stay stale on floating workspaces (a fullscreen sibling keeps keyboard
  // focus), so the click-to-minimize check verifies against this first.
  property string activeWindowAddress: ""

  function windowInfos(item) {
    return item.windows.map(function(window) {
      return { workspaceId: window.workspaceId, minimized: window.minimized, activated: window.toplevel.activated, address: window.address }
    })
  }

  function focusedWorkspaceId() {
    var monitor = Hyprland.focusedMonitor
    return monitor && monitor.activeWorkspace ? monitor.activeWorkspace.id : -1
  }

  function activate(item) {
    if (!item) return
    var workspaceId = root.focusedWorkspaceId()
    var infos = root.windowInfos(item)
    var plan = DockModel.clickPlan(infos, workspaceId, root.activeWindowAddress)
    if (plan.type === "launch") {
      root.launch(item)
      return
    }
    if (plan.type === "minimize") {
      root.minimizeApp(item)
      return
    }
    if (plan.type === "restore") {
      // Anything of the app sitting in the minimized store comes back to the
      // workspace in front, all at once.
      root.restoreWindows(plan.indices.map(function(index) { return item.windows[index] }))
      return
    }
    root.bringForward(item.windows[plan.index])
  }

  function addressesOf(windows) {
    return windows.map(function(window) {
      var address = String(window.address || "")
      return address && address.indexOf("0x") !== 0 ? "0x" + address : address
    }).filter(function(address) { return address.length > 0 })
  }

  // Moves every window of the app to the dock's minimized workspace, like
  // macOS minimizing or hiding an app from its Dock icon.
  function minimizeApp(item) {
    if (!item) return
    var addresses = root.addressesOf(item.windows)
    if (addresses.length > 0) {
      Util.execDetached("dockctl minimize " + addresses.map(function(a) { return Util.shellQuote(a) }).join(" "))
    }
  }

  // Restores one minimized window through dockctl, which moves it onto the
  // workspace in front and clears the minimize tags the layout reads.
  function restoreMinimized(tile) {
    var address = String(tile && tile.address || "")
    if (address) Util.execDetached("dockctl restore " + Util.shellQuote(address))
  }

  function restoreWindows(windows) {
    var addresses = root.addressesOf(windows || [])
    if (addresses.length > 0) {
      Util.execDetached("dockctl restore " + addresses.map(function(a) { return Util.shellQuote(a) }).join(" "))
    }
  }

  // A wheel notch over an app's icon steps through its windows, like scrolling
  // a Dock icon on macOS.
  function cycleWindow(item, direction) {
    if (!item || item.windows.length === 0) return
    var index = DockModel.cycleIndex(root.windowInfos(item), root.focusedWorkspaceId(), direction)
    if (index >= 0) root.bringForward(item.windows[index])
  }

  function isUrgent(item) {
    if (!item) return false
    for (var i = 0; i < item.windows.length; i++) {
      if (item.windows[i].urgent) return true
    }
    return false
  }

  function nameFor(item) {
    if (item && item.key === "org.omarchy.agent") {
      var provider = root.agentProviderFor(item)
      return (provider && root.agentNames[provider]) || "Agent"
    }
    var entry = item ? entryFor(item) : null
    return entry && entry.name ? entry.name : (item ? item.key : "")
  }

  // A window the dock brings forward lands on top of the others, focused; a
  // minimized one first comes back to the workspace in front of the user.
  function bringForward(window) {
    var address = String(window.address || "")
    if (!address) {
      window.toplevel.activate()
      return
    }
    if (address.indexOf("0x") !== 0) address = "0x" + address
    var target = "window = \"address:" + address + "\""
    var steps = []
    var after = []
    if (window.minimized) {
      var monitor = Hyprland.focusedMonitor
      var workspace = monitor && monitor.activeWorkspace ? monitor.activeWorkspace.id : -1
      if (!(workspace >= 1)) return
      // A restored window is simply there again, without animating in.
      steps.push("hl.dsp.window.set_prop({ prop = \"no_anim\", value = \"1\", " + target + " })")
      steps.push("hl.dsp.window.move({ workspace = \"" + workspace + "\", " + target + " })")
      after.push("hl.dsp.window.set_prop({ prop = \"no_anim\", value = \"unset\", " + target + " })")
    }
    steps.push("hl.dsp.focus({ " + target + " })")
    steps.push("hl.dsp.window.alter_zorder({ mode = \"top\", " + target + " })")
    var dispatch = function(step) { return "hyprctl dispatch " + Util.shellQuote(step) }
    var command = steps.map(dispatch).join(" && ")
    if (after.length > 0) command += "; sleep 0.4; " + after.map(dispatch).join("; ")
    Util.execDetached(command)
  }

  function quit(item) {
    if (!item) return
    var windows = item.windows.slice()
    for (var i = 0; i < windows.length; i++) windows[i].toplevel.close()
  }

  function openApps() {
    appGrid.open()
  }

  readonly property var pinnedKeys: root.pendingPins || DockModel.pinnedIds(root.dockConfig, root.defaultDockConfig)

  function isPinned(key) {
    return root.pinnedKeys.indexOf(key) >= 0
  }

  // Moves an app to a slot in the dock's order, pinning it there; the pins are
  // saved in the new order. The index counts the slots once the app has left
  // its own.
  function placeAt(key, index) {
    if (!key || !root.configReady) return
    if (root.removedKeys[key] === true) {
      var removed = Object.assign({}, root.removedKeys)
      delete removed[key]
      root.removedKeys = removed
    }
    root.order = DockModel.orderWithKeyAt(root.shownKeys(), key, index)
    var pinned = {}
    root.pinnedKeys.forEach(function(other) { pinned[other] = true })
    pinned[key] = true
    root.savePins(DockModel.pinsInOrder(root.order, pinned, root.pinnedKeys))
  }

  // A reorder shows at once; the saved config catches up after.
  function savePins(pins) {
    root.pendingPins = pins
    Util.execDetached("omarchy-dock pinned " + pins.map(function(id) { return Util.shellQuote(id) }).join(" "))
  }

  function moveItem(fromIndex, toIndex) {
    if (fromIndex !== toIndex) root.placeAt(root.shownKeys()[fromIndex], toIndex)
  }

  // An app dropped before the slot at index, counted as the slots stand.
  function pinAt(key, index) {
    var from = root.shownKeys().indexOf(key)
    root.placeAt(key, from >= 0 && from < index ? index - 1 : index)
  }

  // Apps the user took out of the dock this session. A running app would
  // otherwise stay in the dock after being unpinned, like macOS; a removed
  // one stays out while it keeps running, comes back once it quits and is
  // launched again, and returns at once when it is pinned again.
  property var removedKeys: ({})
  property var runningWindowKeys: ({})
  // One tile per minimized window for the dock's far-end section, rebuilt
  // with items.
  property var minimizedItems: []

  // Keeping an app in the dock puts it at the end; taking one out leaves it in
  // its slot while it still runs.
  function setPinned(key, pinned) {
    if (!key) return
    if (pinned) {
      root.placeAt(key, root.shownKeys().length)
    } else {
      if (!root.configReady) return
      var removed = Object.assign({}, root.removedKeys)
      removed[key] = true
      root.removedKeys = removed
      root.pendingPins = root.pinnedKeys.filter(function(other) { return other !== key })
      Util.execDetached("omarchy-dock unpin " + Util.shellQuote(key))
    }
  }

  // "Open at Login" keeps an XDG autostart entry for the app, like the macOS
  // Dock's Options > Open at Login.
  readonly property string autostartDir: Quickshell.env("HOME") + "/.config/autostart"
  // Written into every .desktop file this dock creates (by omatuck-login,
  // which carries the same constant). Toggling login items only ever
  // touches entries carrying this marker, so a user's own autostart entry
  // for the same app is never overwritten or deleted.
  readonly property string autostartMarker: "X-omatuck-Autostart=true"
  readonly property string loginScript: String(Qt.resolvedUrl("omatuck-login")).replace(/^file:\/\//, "")
  property string autostartProbeKey: ""
  property string autostartProbePath: ""

  function autostartPath(key) {
    // omatuck-<id>.desktop: the dock's own namespace inside the shared
    // autostart dir, so a user's <id>.desktop is never touched.
    return root.autostartDir + "/omatuck-" + key + ".desktop"
  }

  function probeAutostart(key) {
    root.autostartProbeKey = key || ""
    root.autostartProbePath = key ? root.autostartPath(key) : ""
  }

  function openAtLoginEnabled(key) {
    return root.autostartProbeKey === key && autostartProbe.exists && autostartProbe.marked
  }

  function setOpenAtLogin(key, enabled) {
    var args = ""
    if (enabled) {
      var entry = DesktopEntries.byId(key)
      if (!entry) return
      var exec = String(entry.execString || "")
      if (!exec && entry.command) {
        exec = Array.isArray(entry.command) ? entry.command.join(" ") : String(entry.command)
      }
      // Field codes like %U have no file to act on at login.
      exec = exec.replace(/%[%a-zA-Z]/g, function(match) { return match === "%%" ? "%" : "" }).trim()
      if (!exec) return
      var lines = [
        "[Desktop Entry]",
        "Type=Application",
        "Name=" + (entry.name || key),
        "Exec=" + exec
      ]
      if (entry.icon) lines.push("Icon=" + String(entry.icon))
      lines.push("X-GNOME-Autostart-enabled=true")
      args = " " + lines.map(function(line) { return Util.shellQuote(line) }).join(" ")
    }
    // omatuck-login writes only omatuck-<id>.desktop — the dock's own
    // namespace — so user entries are never read or displaced.
    Util.execDetached('"' + root.loginScript + '" ' + (enabled ? "enable" : "disable") +
      " " + Util.shellQuote(key) + args)
  }

  FileView {
    id: autostartProbe
    path: root.autostartProbePath
    watchChanges: true
    printErrors: false
    property bool exists: false
    property bool marked: false
    function probe() {
      var content = text()
      exists = content.length > 0
      marked = content.indexOf(root.autostartMarker) >= 0
    }
    onLoaded: probe()
    onFileChanged: reload()
    onLoadFailed: { exists = false; marked = false }
  }

  FileView {
    id: tileSettingsView
    path: root.tileSettingsPath
    watchChanges: true
    printErrors: false
    // The 2s poll re-emits loaded even when the file is unchanged; skip the
    // parse then so in-flight slider previews (tileOverrides) survive.
    property string lastText: ""
    onLoaded: {
      var current = text()
      if (current === lastText) return
      lastText = current
      root.parseTileSettings(current)
    }
    // fileChanged does not refresh text(); reload() re-reads and re-emits
    // loaded. dock-config replaces the file by rename, which can also drop
    // the watch entirely, so the poll below guarantees pickup.
    onFileChanged: reload()
    onLoadFailed: root.tileFileSettings = ({})
  }

  Timer {
    interval: 2000
    repeat: true
    running: true
    onTriggered: tileSettingsView.reload()
  }

  // The dock shows on every workspace; refresh only needs to re-read
  // Hyprland's window and workspace lists.
  function refresh() {
    Hyprland.refreshWorkspaces()
    Hyprland.refreshToplevels()
  }

  Component.onCompleted: {
    refresh()
    syncItemModel()
  }

  FileView {
    id: userShellConfigView
    path: root.userShellConfigPath
    watchChanges: true
    printErrors: false
    // omarchy-dock rewrites shell.json by atomic rename, which can drop the
    // file watch; the poll below re-reads it, and this keeps an unchanged
    // read from reassigning the config (which would drop pendingPins).
    property string lastText: ""
    property bool primed: false
    function parseConfig() {
      var current = text()
      if (primed && current === lastText) return
      primed = true
      lastText = current
      try {
        var parsed = JSON.parse(current)
        root.userShellConfig = parsed && typeof parsed === "object" ? parsed : ({})
      } catch (e) {
        console.warn("omatuck: shell.json parse failed:", e)
      }
    }
    onLoaded: { parseConfig(); root.configReady = true }
    onFileChanged: { parseConfig(); root.configReady = true }
    // A missing file is an empty config, not a reason to block pin writes.
    onLoadFailed: { root.userShellConfig = ({}); root.configReady = true }
  }

  Timer {
    interval: 2000
    repeat: true
    running: true
    onTriggered: userShellConfigView.reload()
  }

  FileView {
    id: defaultShellConfigView
    path: root.defaultShellConfigPath
    watchChanges: true
    printErrors: false
    function parseConfig() {
      try {
        var parsed = JSON.parse(text())
        root.defaultShellConfig = parsed && typeof parsed === "object" ? parsed : ({})
      } catch (e) {
        console.warn("omatuck: default shell.json parse failed:", e)
      }
    }
    onLoaded: parseConfig()
    onLoadFailed: root.defaultShellConfig = ({})
  }

  FileView {
    id: socialBrowserStateView
    path: root.socialBrowserStatePath
    watchChanges: true
    printErrors: false
    onLoaded: root.parseSocialBrowserState(text())
    onFileChanged: root.parseSocialBrowserState(text())
    onLoadFailed: root.socialBrowserPids = ({})
  }

  Connections {
    target: Hyprland
    function onRawEvent(event) {
      var name = event ? String(event.name) : ""
      if (name === "activewindowv2") {
        var data = String(event.data || "")
        var comma = data.indexOf(",")
        root.activeWindowAddress = DockModel.normalizeAddress(comma >= 0 ? data.slice(0, comma) : data)
      } else if (name === "configreloaded") root.refresh()
      // Hyprland's window and workspace lists do not follow fullscreen on
      // their own.
      else if (name === "fullscreen") {
        Hyprland.refreshWorkspaces()
        Hyprland.refreshToplevels()
      }
    }
  }

  ShellIpc {
    target: "omarchy.dock"

    // The layout commands call this after changing a workspace's mode.
    function refresh(): void { root.refresh() }
    function apps(): void { appGrid.toggle() }
    function tilesettings(): void {
      var windows = docks.instances
      for (var i = 0; i < windows.length; i++) windows[i].openTileSettings(null)
    }
    function tileset(key: string, value: string): void { root.setTileLive(key, value) }
    function gridstate(): string {
      return JSON.stringify({ opened: appGrid.opened, filter: appGrid.filterText, apps: appGrid.apps.length })
    }
    function debug(): string {
      return JSON.stringify({
        items: root.items.map(function(item) {
          return {
            key: item.key,
            windowCount: item.windows.length,
            windowPids: item.windows.map(function(window) { return window.pid })
          }
        }),
        socialBrowserPids: Object.keys(root.socialBrowserPids),
        itemModelCount: itemModel.count,
        apps: DesktopEntries.applications.values.length,
        dockConfig: root.dockConfig,
        autohide: root.autohide,
        pinnedKeys: root.pinnedKeys,
        minimizedItems: root.minimizedItems.map(function(tile) { return { key: tile.key, title: tile.title, address: tile.address } }),
        tiles: root.tiles,
        tileOverrides: root.tileOverrides,
        tileSettingsOpen: docks.instances.map(function(w) {
          var card = null
          var kids = w.contentItem ? w.contentItem.children : []
          for (var i = 0; i < kids.length; i++) {
            if (kids[i].objectName === "tileSettings") card = kids[i]
          }
          return card ? { open: w.tileSettingsOpen, visible: card.visible, x: card.x, y: card.y, w: card.width, h: card.height, winW: w.width, winH: w.height, anim: w.animStrength } : null
        }),
        toplevels: Hyprland.toplevels.values.length,
        agentIcons: root.agentIcons,
        agentProviders: root.agentProviders
      })
    }
  }

  // An app dragged out of the app grid: the grid holds the pointer and
  // reports where it is, and the dock on that screen shows where it would land.
  function dockOn(screen) {
    var windows = docks.instances
    for (var i = 0; i < windows.length; i++) {
      if (windows[i].screen === screen) return windows[i]
    }
    return null
  }

  function moveExternalDrag(screen, x, y) {
    var windows = docks.instances
    for (var i = 0; i < windows.length; i++) {
      if (windows[i].screen === screen) windows[i].moveExternalDrag(x, y)
      else windows[i].endExternalDrag()
    }
  }

  function dropExternalDrag(screen, x, y, key) {
    var target = root.dockOn(screen)
    if (target) target.dropExternalDrag(x, y, key)
    root.endExternalDrag()
  }

  function endExternalDrag() {
    var windows = docks.instances
    for (var i = 0; i < windows.length; i++) windows[i].endExternalDrag()
  }

  Variants {
    id: docks
    model: Quickshell.screens

    delegate: Component {
      DockWindow {
        required property var modelData

        screen: modelData
        dock: root
      }
    }
  }

  AppGrid {
    id: appGrid
    appLibrary: root.appLibrary
    dock: root
  }
}
