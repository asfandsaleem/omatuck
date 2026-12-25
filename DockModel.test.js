var assert = require("assert")
var DockModel = require("./DockModel.js")

var passed = 0
function test(name, fn) {
  try {
    fn()
    passed++
    console.log("ok - " + name)
  } catch (e) {
    console.log("FAIL - " + name + ": " + e.message)
    process.exitCode = 1
  }
}

test("normalizePosition defaults to bottom", function() {
  assert.strictEqual(DockModel.normalizePosition(""), "bottom")
  assert.strictEqual(DockModel.normalizePosition("LEFT"), "left")
  assert.strictEqual(DockModel.normalizePosition("sideways"), "bottom")
})

test("isVertical only for left/right", function() {
  assert.strictEqual(DockModel.isVertical("left"), true)
  assert.strictEqual(DockModel.isVertical("right"), true)
  assert.strictEqual(DockModel.isVertical("top"), false)
  assert.strictEqual(DockModel.isVertical("bottom"), false)
})

test("normalizeId strips .desktop", function() {
  assert.strictEqual(DockModel.normalizeId("org.foo.Bar.desktop"), "org.foo.Bar")
  assert.strictEqual(DockModel.normalizeId(" org.foo.Bar "), "org.foo.Bar")
})

test("pinnedIds falls back to defaults and dedupes", function() {
  assert.deepStrictEqual(DockModel.pinnedIds({}, { pinned: ["a.desktop", "b", "a"] }), ["a", "b"])
  assert.deepStrictEqual(DockModel.pinnedIds({ pinned: ["x"] }, { pinned: ["y"] }), ["x"])
  assert.deepStrictEqual(DockModel.pinnedIds({}, {}), [])
})

test("isDockWindow keeps minimized windows without entries", function() {
  assert.strictEqual(DockModel.isDockWindow({ key: "a", hasEntry: true, workspaceId: 2, minimized: false }), true)
  assert.strictEqual(DockModel.isDockWindow({ key: "a", hasEntry: false, workspaceId: 2, minimized: true }), true)
  assert.strictEqual(DockModel.isDockWindow({ key: "a", hasEntry: false, workspaceId: 2, minimized: false }), false)
  assert.strictEqual(DockModel.isDockWindow({ key: "a", hasEntry: true, workspaceId: -1, minimized: false }), false)
  assert.strictEqual(DockModel.isDockWindow(null), false)
})

test("buildItems pins first then running apps", function() {
  var items = DockModel.buildItems(["pin1"], [
    { key: "run1", hasEntry: true, workspaceId: 1, minimized: false },
    { key: "pin1", hasEntry: true, workspaceId: 1, minimized: false },
    { key: "run2", hasEntry: true, workspaceId: 1, minimized: false }
  ])
  assert.deepStrictEqual(items.map(function(i) { return i.key }), ["pin1", "run1", "run2"])
  assert.strictEqual(items[0].pinned, true)
  assert.strictEqual(items[0].windows.length, 1)
  assert.strictEqual(items[1].pinned, false)
})

test("orderItems keeps dock order, new apps at end", function() {
  var items = [
    { key: "a", pinned: false, windows: [] },
    { key: "b", pinned: false, windows: [] },
    { key: "c", pinned: false, windows: [] }
  ]
  var ordered = DockModel.orderItems(items, ["c", "a"])
  assert.deepStrictEqual(ordered.map(function(i) { return i.key }), ["c", "a", "b"])
})

test("orderWithKeyAt moves a key", function() {
  assert.deepStrictEqual(DockModel.orderWithKeyAt(["a", "b", "c"], "a", 2), ["b", "c", "a"])
  assert.deepStrictEqual(DockModel.orderWithKeyAt(["a", "b", "c"], "c", 0), ["c", "a", "b"])
})

test("dropIndex clamps to dock bounds", function() {
  assert.strictEqual(DockModel.dropIndex(1, 100, 50, 4), 3)
  assert.strictEqual(DockModel.dropIndex(1, -100, 50, 4), 0)
  assert.strictEqual(DockModel.dropIndex(1, 50, 50, 4), 2)
})

test("pinsInOrder saves visible pins in dock order", function() {
  var pinned = { a: true, b: true, ghost: true }
  assert.deepStrictEqual(DockModel.pinsInOrder(["b", "a"], pinned, ["a", "b", "ghost"]), ["b", "a", "ghost"])
})

test("pickWindow prefers current workspace, cycles past activated", function() {
  var windows = [
    { workspaceId: 2, minimized: false, activated: false },
    { workspaceId: 1, minimized: false, activated: true },
    { workspaceId: 1, minimized: false, activated: false }
  ]
  // order is [1, 2, 0]: ws1 windows first; activated index 1 -> next is 2
  assert.strictEqual(DockModel.pickWindow(windows, 1), 2)
  windows[2].activated = true
  // now both ws1 windows activated; the first in order (index 1) wins -> next is 2
  assert.strictEqual(DockModel.pickWindow(windows, 1), 2)
})

test("windowOrder ranks current workspace, then minimized, then others", function() {
  var windows = [
    { workspaceId: 9, minimized: false, activated: false },
    { workspaceId: 1, minimized: true, activated: false },
    { workspaceId: 1, minimized: false, activated: false }
  ]
  assert.deepStrictEqual(DockModel.windowOrder(windows, 1), [2, 1, 0])
})

test("isFrontmost only when front window is focused on this workspace", function() {
  var focused = [{ workspaceId: 1, minimized: false, activated: true }]
  assert.strictEqual(DockModel.isFrontmost(focused, 1), true)
  assert.strictEqual(DockModel.isFrontmost(focused, 2), false)
  var unfocused = [{ workspaceId: 1, minimized: false, activated: false }]
  assert.strictEqual(DockModel.isFrontmost(unfocused, 1), false)
  var minimized = [{ workspaceId: -1, minimized: true, activated: false }]
  assert.strictEqual(DockModel.isFrontmost(minimized, 1), false)
  assert.strictEqual(DockModel.isFrontmost([], 1), false)
})

test("cycleIndex steps through windows in cycle order", function() {
  var windows = [
    { workspaceId: 2, minimized: false, activated: false },
    { workspaceId: 1, minimized: false, activated: true },
    { workspaceId: 1, minimized: false, activated: false }
  ]
  // order is [1, 2, 0]; activated is order pos 0 -> next is index 2
  assert.strictEqual(DockModel.cycleIndex(windows, 1, 1), 2)
  assert.strictEqual(DockModel.cycleIndex(windows, 1, -1), 0)
  var none = [{ workspaceId: 1, minimized: false, activated: false }]
  assert.strictEqual(DockModel.cycleIndex(none, 1, 1), 0)
  assert.strictEqual(DockModel.cycleIndex([], 1, 1), -1)
})

test("magnification falls off quadratically to 1", function() {
  assert.strictEqual(DockModel.magnification(0, 100, 2), 2)
  assert.strictEqual(DockModel.magnification(100, 100, 2), 1)
  assert.strictEqual(DockModel.magnification(50, 100, 2), 1.25)
  assert.strictEqual(DockModel.magnification(10, 0, 2), 1)
  assert.strictEqual(DockModel.magnification(10, 100, 1), 1)
})

test("normalizeAddress strips 0x and lowercases", function() {
  assert.strictEqual(DockModel.normalizeAddress("0xAB12"), "ab12")
  assert.strictEqual(DockModel.normalizeAddress("ab12"), "ab12")
  assert.strictEqual(DockModel.normalizeAddress(""), "")
})

test("activeWindowOnWorkspace matches only unminimized windows here", function() {
  var windows = [
    { workspaceId: 1, minimized: false, address: "0xAA" },
    { workspaceId: 1, minimized: true, address: "0xBB" },
    { workspaceId: 2, minimized: false, address: "0xCC" }
  ]
  assert.strictEqual(DockModel.activeWindowOnWorkspace(windows, 1, "aa"), true)
  assert.strictEqual(DockModel.activeWindowOnWorkspace(windows, 1, "0xAA"), true)
  assert.strictEqual(DockModel.activeWindowOnWorkspace(windows, 1, "bb"), false)
  assert.strictEqual(DockModel.activeWindowOnWorkspace(windows, 1, "cc"), false)
  assert.strictEqual(DockModel.activeWindowOnWorkspace(windows, 1, ""), true)
})

test("clickPlan launches when the app has no windows", function() {
  assert.strictEqual(DockModel.clickPlan([], 1, "").type, "launch")
})

test("clickPlan minimizes a frontmost app", function() {
  var windows = [{ workspaceId: 1, minimized: false, activated: true, address: "0xAA" }]
  assert.strictEqual(DockModel.clickPlan(windows, 1, "0xaa").type, "minimize")
  // Stale activated flag but Hyprland says another app's window is active.
  assert.strictEqual(DockModel.clickPlan(windows, 1, "0xFF").type, "focus")
})

test("clickPlan minimizes instantly when the active window is fullscreen-stale", function() {
  // Every activated flag is stale-false, as happens while a fullscreen or
  // maximized sibling holds real focus; Hyprland's reported active address
  // still names this app's window, so the first click must minimize.
  var windows = [
    { workspaceId: 1, minimized: false, activated: false, address: "0xAA" },
    { workspaceId: 1, minimized: false, activated: false, address: "0xBB" }
  ]
  assert.strictEqual(DockModel.clickPlan(windows, 1, "0xbb").type, "minimize")
})

test("clickPlan falls back to activated flags with no active address", function() {
  var windows = [
    { workspaceId: 1, minimized: false, activated: false, address: "0xAA" },
    { workspaceId: 1, minimized: false, activated: true, address: "0xBB" }
  ]
  assert.strictEqual(DockModel.clickPlan(windows, 1, "").type, "minimize")
})

test("clickPlan does not minimize for an active window elsewhere", function() {
  var windows = [
    { workspaceId: 1, minimized: false, activated: true, address: "0xAA" },
    { workspaceId: 2, minimized: false, activated: false, address: "0xBB" }
  ]
  // Active window is this app's, but on another workspace: not in front here.
  assert.strictEqual(DockModel.clickPlan(windows, 1, "0xbb").type, "focus")
  // Active window is minimized: impossible in practice, but never frontmost.
  var minimized = [{ workspaceId: -1, minimized: true, activated: false, address: "0xCC" }]
  var plan = DockModel.clickPlan(minimized, 1, "0xcc")
  assert.strictEqual(plan.type, "restore")
})

test("clickPlan restores every minimized window, visible siblings notwithstanding", function() {
  var windows = [
    { workspaceId: 1, minimized: false, activated: true, address: "0xAA" },
    { workspaceId: -1, minimized: true, activated: false, address: "0xBB" },
    { workspaceId: -1, minimized: true, activated: false, address: "0xCC" },
    { workspaceId: 2, minimized: false, activated: false, address: "0xDD" }
  ]
  // Not frontmost (active address is another app's), two windows minimized:
  // both come back, not just the first.
  var plan = DockModel.clickPlan(windows, 1, "0xFF")
  assert.strictEqual(plan.type, "restore")
  assert.deepStrictEqual(plan.indices, [1, 2])
})

test("clickPlan restores all-minimized apps even when frontmost flags lie", function() {
  var windows = [
    { workspaceId: -1, minimized: true, activated: false, address: "0xAA" },
    { workspaceId: -1, minimized: true, activated: false, address: "0xBB" }
  ]
  var plan = DockModel.clickPlan(windows, 1, "0xFF")
  assert.strictEqual(plan.type, "restore")
  assert.deepStrictEqual(plan.indices, [0, 1])
})

test("clickPlan focuses one window when nothing is minimized", function() {
  var windows = [
    { workspaceId: 1, minimized: false, activated: true, address: "0xAA" },
    { workspaceId: 1, minimized: false, activated: false, address: "0xBB" }
  ]
  // Not frontmost: active address belongs to another app.
  var plan = DockModel.clickPlan(windows, 1, "0xFF")
  assert.strictEqual(plan.type, "focus")
  assert.strictEqual(typeof plan.index, "number")
})

test("minimizedTiles keeps only minimized windows, newest first", function() {
  var windows = [
    { key: "a", minimized: false, title: "Visible", address: "0x1", tags: [] },
    { key: "b", minimized: true, title: "Old", address: "0x2", tags: ["omarchy-minimized-at-1000"] },
    { key: "c", minimized: true, title: "New", address: "0x3", tags: ["omarchy-minimized-at-2000"] },
    { key: "d", minimized: true, title: "Untyped", address: "0x4", tags: [] }
  ]
  var tiles = DockModel.minimizedTiles(windows)
  assert.deepStrictEqual(tiles.map(function(t) { return t.key }), ["c", "b", "d"])
  assert.strictEqual(tiles[0].title, "New")
  assert.strictEqual(tiles[0].window, windows[2])
  assert.deepStrictEqual(tiles[0].windows, [windows[2]])
  assert.strictEqual(tiles[0].minimizedAt, 2000)
})

test("minimizedTiles orders untagged windows by incoming order", function() {
  var windows = [
    { key: "a", minimized: true, tags: [] },
    { key: "b", minimized: true, tags: [] },
    { key: "c", minimized: true, tags: ["omarchy-minimized-at-5"] }
  ]
  assert.deepStrictEqual(DockModel.minimizedTiles(windows).map(function(t) { return t.key }), ["c", "a", "b"])
})

test("minimizedAtMs ignores unrelated and malformed tags", function() {
  assert.strictEqual(DockModel.minimizedAtMs({ tags: ["omarchy-minimized-from-1", "omarchy-minimized-at-42"] }), 42)
  assert.strictEqual(DockModel.minimizedAtMs({ tags: ["omarchy-minimized-at-abc"] }), 0)
  assert.strictEqual(DockModel.minimizedAtMs({}), 0)
  assert.strictEqual(DockModel.minimizedAtMs(null), 0)
})

test("minimizedTiles returns empty for no windows", function() {
  assert.deepStrictEqual(DockModel.minimizedTiles([]), [])
  assert.deepStrictEqual(DockModel.minimizedTiles(null), [])
})

console.log(passed + " tests passed")
