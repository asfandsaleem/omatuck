// The dock's state that does not need Quickshell: where it sits, which apps it
// shows, and which window a click brings forward.

var POSITIONS = ["top", "bottom", "left", "right"]

function normalizePosition(value) {
  var position = String(value || "").trim().toLowerCase()
  return POSITIONS.indexOf(position) >= 0 ? position : "bottom"
}

function isVertical(position) {
  var normalized = normalizePosition(position)
  return normalized === "left" || normalized === "right"
}

function normalizeId(value) {
  var id = String(value || "").trim()
  if (id.slice(-8) === ".desktop") id = id.slice(0, -8)
  return id
}

function pinnedIds(dockConfig, defaultsConfig) {
  var source = dockConfig && Array.isArray(dockConfig.pinned) ? dockConfig.pinned
    : (defaultsConfig && Array.isArray(defaultsConfig.pinned) ? defaultsConfig.pinned : [])
  var ids = []
  for (var i = 0; i < source.length; i++) {
    var id = normalizeId(source[i])
    if (id && ids.indexOf(id) === -1) ids.push(id)
  }
  return ids
}

// Only app windows on regular workspaces belong in the dock. Helpers without a
// visible desktop entry, such as the agent window, and anything parked on a
// special workspace, such as the scratchpad, stay out of it. A minimized window
// always belongs, entry or not, since the dock is the only way back to it.
function isDockWindow(window) {
  if (!window || !window.key) return false
  if (window.minimized === true) return true
  return window.hasEntry === true && window.workspaceId >= 1
}

// Minimizing moves a window to this special workspace, and the dock brings it
// back.
var MINIMIZED_WORKSPACE = "special:minimized"

function isMinimizedWorkspace(name) {
  return String(name || "") === MINIMIZED_WORKSPACE
}

// A terminal app's window carries the app id its launcher gave the terminal,
// which no desktop entry names as its class. The entry that passes that app id
// claims it, and so does a terminal entry for the command Omarchy's TUI
// launcher named it after (org.omarchy.nvim for nvim). Entries are
// { id, execString, command, runInTerminal }.
function claimingEntryId(appId, entries) {
  var id = String(appId || "")
  if (!id) return ""
  var list = entries || []
  var flag = "--app-id=" + id
  for (var i = 0; i < list.length; i++) {
    var words = String(list[i].execString || "").split(/\s+/)
    if (words.indexOf(flag) >= 0) return list[i].id
  }
  if (id.indexOf("org.omarchy.") !== 0) return ""
  var command = id.slice("org.omarchy.".length)
  for (var j = 0; j < list.length; j++) {
    var program = String((list[j].command || [])[0] || "")
    if (list[j].runInTerminal && program.slice(program.lastIndexOf("/") + 1) === command) return list[j].id
  }
  return ""
}

// Pinned apps come first, in pin order, whether or not they run. Running apps
// that are not pinned follow in the order their first window appeared. Each
// window is { key, hasEntry, workspaceId, ... } where key is the desktop id of
// the entry that claims it.
function buildItems(pinned, windows) {
  var items = []
  var byKey = {}

  function itemFor(key, isPinned) {
    if (!byKey[key]) {
      byKey[key] = { key: key, pinned: isPinned, windows: [] }
      items.push(byKey[key])
    }
    return byKey[key]
  }

  for (var i = 0; i < (pinned || []).length; i++) {
    if (pinned[i]) itemFor(pinned[i], true)
  }

  for (var j = 0; j < (windows || []).length; j++) {
    var window = windows[j]
    if (isDockWindow(window)) itemFor(window.key, false).windows.push(window)
  }

  return items
}

// Puts the items in the dock's own order, which the dock keeps for the
// session: an app keeps its slot while it stays in the dock, and an app that
// joins goes at the end. Items the order does not know yet follow in the order
// buildItems gave them.
function orderItems(items, order) {
  var byKey = {}
  for (var i = 0; i < (items || []).length; i++) byKey[items[i].key] = items[i]
  var result = []
  var placed = {}
  for (var j = 0; j < (order || []).length; j++) {
    var key = order[j]
    if (byKey[key] && !placed[key]) {
      result.push(byKey[key])
      placed[key] = true
    }
  }
  for (var k = 0; k < (items || []).length; k++) {
    if (!placed[items[k].key]) result.push(items[k])
  }
  return result
}

// The order with key moved to index, counted once key has left its old slot.
function orderWithKeyAt(order, key, index) {
  var keys = (order || []).filter(function(other) { return other !== key })
  keys.splice(Math.max(0, Math.min(keys.length, index)), 0, key)
  return keys
}

// Where a dragged icon lands: its own slot moved by however many slots the
// pointer has travelled, kept within the dock.
function dropIndex(fromIndex, offset, slotSize, count) {
  if (count <= 0 || !(slotSize > 0)) return fromIndex
  var target = fromIndex + Math.round(offset / slotSize)
  return Math.max(0, Math.min(count - 1, target))
}

// The pins to save for the dock's order: the pinned apps in that order, then
// pins the dock is not showing, because their app is not installed, as they
// were. pinned holds the pinned desktop ids as keys.
function pinsInOrder(order, pinned, allPinned) {
  var result = (order || []).filter(function(key) { return pinned[key] === true })
  for (var i = 0; i < (allPinned || []).length; i++) {
    if (result.indexOf(allPinned[i]) === -1 && (order || []).indexOf(allPinned[i]) === -1) result.push(allPinned[i])
  }
  return result
}

// The window a click on an app brings forward. Windows on the workspace in
// front of the user come first, then minimized ones, which come back to it,
// and only then those on other workspaces. Clicking again while one of them
// is focused moves on to the next in that order. Windows are
// { workspaceId, minimized, activated }.
function windowOrder(windows, workspaceId) {
  var list = windows || []
  var order = list.map(function(window, index) { return index })

  function rank(window) {
    if (window.minimized) return 1
    return window.workspaceId === workspaceId ? 0 : 2
  }

  order.sort(function(a, b) { return rank(list[a]) - rank(list[b]) || a - b })
  return order
}

function pickWindow(windows, workspaceId) {
  var list = windows || []
  if (list.length === 0) return -1

  var order = windowOrder(list, workspaceId)
  for (var i = 0; i < order.length; i++) {
    if (list[order[i]].activated) return order[(i + 1) % order.length]
  }
  return order[0]
}

// macOS: clicking the dock icon of the app already in front minimizes it.
// The app counts as in front when the first window in the cycle order is on
// the workspace in front and focused.
function isFrontmost(windows, workspaceId) {
  var list = windows || []
  var order = windowOrder(list, workspaceId)
  if (order.length === 0) return false
  var front = list[order[0]]
  return front.minimized !== true && front.workspaceId === workspaceId && front.activated === true
}

// Bare lowercase hex for comparing window addresses: Hyprland reports
// "0x...", callers pass both forms.
function normalizeAddress(address) {
  var value = String(address || "").toLowerCase()
  return value.indexOf("0x") === 0 ? value.slice(2) : value
}

// True when Hyprland's reported active window is one of these windows on the
// given workspace. With no active address seen yet (fresh shell start) the
// caller falls back to trusting the windows' own activated flags.
function activeWindowOnWorkspace(windows, workspaceId, activeAddress) {
  var active = normalizeAddress(activeAddress)
  if (!active) return true
  var list = windows || []
  for (var i = 0; i < list.length; i++) {
    var window = list[i]
    if (window.minimized || window.workspaceId !== workspaceId) continue
    if (normalizeAddress(window.address) === active) return true
  }
  return false
}

// Index of the window Hyprland says is active, among this app's unminimized
// windows on the workspace in front — or -1. The reported active address is
// authoritative: toplevel.activated goes stale on fullscreen and maximized
// windows, which is why a click used to take several tries to minimize. With
// no active address seen yet (fresh shell start) fall back to activated.
function frontWindowIndex(windows, workspaceId, activeAddress) {
  var list = windows || []
  var active = normalizeAddress(activeAddress)
  if (active) {
    for (var i = 0; i < list.length; i++) {
      var window = list[i]
      if (window.minimized || window.workspaceId !== workspaceId) continue
      if (normalizeAddress(window.address) === active) return i
    }
    return -1
  }
  for (var j = 0; j < list.length; j++) {
    var candidate = list[j]
    if (!candidate.minimized && candidate.workspaceId === workspaceId && candidate.activated) return j
  }
  return -1
}

// What a click on the app's dock icon does. windows are the same infos
// windowOrder ranks: { workspaceId, minimized, activated, address }.
// activeAddress is Hyprland's reported active window, used to confirm the
// frontmost check since toplevel.activated can be stale. Returns one of:
//   { type: "launch" }                 the app has no windows
//   { type: "minimize" }               the app is in front: hide it all
//   { type: "restore", indices: [...] } minimized windows to bring back,
//                                     all at once, onto the workspace in front
//   { type: "focus", index: n }        bring one window forward
function clickPlan(windows, workspaceId, activeAddress) {
  var list = windows || []
  if (list.length === 0) return { type: "launch" }

  if (frontWindowIndex(list, workspaceId, activeAddress) >= 0) {
    return { type: "minimize" }
  }

  var minimized = []
  for (var i = 0; i < list.length; i++) {
    if (list[i].minimized) minimized.push(i)
  }
  if (minimized.length > 0) return { type: "restore", indices: minimized }

  return { type: "focus", index: pickWindow(list, workspaceId) }
}

// A wheel notch over an app's icon steps through its windows in the same
// order clicks cycle them. Returns the index into the original windows array,
// or -1 when there is nothing to cycle to.
function cycleIndex(windows, workspaceId, direction) {
  var list = windows || []
  if (list.length === 0) return -1

  var order = windowOrder(list, workspaceId)
  var step = direction >= 0 ? 1 : -1
  var pos = -1
  for (var i = 0; i < order.length; i++) {
    if (list[order[i]].activated) { pos = i; break }
  }
  if (pos < 0) return order[step > 0 ? 0 : order.length - 1]
  return order[(pos + step + order.length) % order.length]
}

// Minimized windows get their own tiles at the far end of the dock, one per
// window like the macOS Dock. window is the record buildItems takes, plus
// tags from the Hyprland client; dockctl writes omarchy-minimized-at-<ms>
// when it parks a window, and the newest sits nearest the app icons.
var MINIMIZED_AT_TAG = "omarchy-minimized-at-"

function minimizedAtMs(window) {
  var tags = window && window.tags ? window.tags : []
  var best = 0
  for (var i = 0; i < tags.length; i++) {
    var tag = String(tags[i])
    if (tag.indexOf(MINIMIZED_AT_TAG) !== 0) continue
    var ms = Number(tag.slice(MINIMIZED_AT_TAG.length))
    if (ms > best) best = ms
  }
  return best
}

// One tile per minimized window, newest minimize first (nearest the divider).
// Untagged windows — minimized before dockctl recorded times, or by another
// tool — keep their incoming order behind the tagged ones.
function minimizedTiles(windows) {
  var tiles = []
  var list = windows || []
  for (var i = 0; i < list.length; i++) {
    var window = list[i]
    if (!window || window.minimized !== true) continue
    tiles.push({ window: window, at: minimizedAtMs(window), index: i })
  }
  tiles.sort(function(a, b) { return b.at - a.at || a.index - b.index })
  return tiles.map(function(tile) {
    return {
      key: tile.window.key,
      title: String(tile.window.title || ""),
      address: tile.window.address,
      window: tile.window,
      windows: [tile.window],
      minimizedAt: tile.at
    }
  })
}

// The macOS dock magnification curve: 1 beyond `radius`, rising to `max` at
// the center with a quadratic falloff.
function magnification(offset, radius, max) {
  if (!(radius > 0) || !(max > 1)) return 1
  var t = 1 - Math.min(1, Math.abs(offset) / radius)
  return 1 + (max - 1) * t * t
}


if (typeof module !== "undefined") {
  module.exports = {
    normalizePosition: normalizePosition,
    isVertical: isVertical,
    normalizeId: normalizeId,
    pinnedIds: pinnedIds,
    isDockWindow: isDockWindow,
    isMinimizedWorkspace: isMinimizedWorkspace,
    claimingEntryId: claimingEntryId,
    buildItems: buildItems,
    orderItems: orderItems,
    orderWithKeyAt: orderWithKeyAt,
    dropIndex: dropIndex,
    pinsInOrder: pinsInOrder,
    pickWindow: pickWindow,
    windowOrder: windowOrder,
    isFrontmost: isFrontmost,
    normalizeAddress: normalizeAddress,
    activeWindowOnWorkspace: activeWindowOnWorkspace,
    frontWindowIndex: frontWindowIndex,
    clickPlan: clickPlan,
    cycleIndex: cycleIndex,
    minimizedAtMs: minimizedAtMs,
    minimizedTiles: minimizedTiles,
    magnification: magnification
  }
}
