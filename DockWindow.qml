import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "DockModel.js" as DockModel

// One screen's dock. It stays mapped and only hides its contents, so switching
// to a floating workspace does not wait on a fresh layer surface. While hidden the
// mask is empty and clicks fall through to the windows below.
PanelWindow {
  id: window
  // Right-to-left languages read this window mirrored.
  Binding { target: window.contentItem; property: "LayoutMirroring.enabled"; value: Commons.I18n.rightToLeft }
  Binding { target: window.contentItem; property: "LayoutMirroring.childrenInherit"; value: true }


  property var dock: null

  readonly property string position: dock ? dock.position : "bottom"
  readonly property bool vertical: dock ? dock.vertical : false
  readonly property var monitor: Hyprland.monitorFor(screen)
  readonly property var workspace: monitor ? monitor.activeWorkspace : null
  readonly property int workspaceId: workspace ? workspace.id : -1
  // The most fullscreen window on the workspace, as Hyprland counts it: 1 is
  // maximized, and 2 or 3 fullscreen.
  readonly property int fullscreenMode: {
    var mode = 0
    var toplevels = Hyprland.toplevels.values
    for (var i = 0; i < toplevels.length; i++) {
      var toplevel = toplevels[i]
      if (!toplevel.workspace || toplevel.workspace.id !== workspaceId) continue
      var ipc = toplevel.lastIpcObject
      mode = Math.max(mode, ipc && ipc.fullscreen ? ipc.fullscreen : 0)
    }
    return mode
  }
  // The dock stays on every workspace, like the macOS Dock; only a fullscreen
  // window covers it.
  readonly property bool shown: !!dock && fullscreenMode < 2
  // With auto-hide on, the dock waits off screen until the pointer reaches its
  // edge, and stays while the pointer, a menu, or a drag still needs it. A
  // maximized window hides the dock the same way, so it can still be called up.
  readonly property bool autohide: !!dock && dock.autohide
  property bool revealed: false
  readonly property bool menuOpen: menuItem !== null || tileSettingsOpen || windowsItem !== null || minMenuTile !== null
  readonly property bool tucked: autohide && !(revealed || menuOpen || dragging || insertIndex >= 0)
  readonly property bool contentShown: shown && !tucked

  readonly property int gap: Style.spacing.xs
  readonly property int iconSize: Math.round(36 * Style.fontScale * (dock ? Math.max(0.5, Math.min(1.5, Number(dock.tiles.iconScale) || 1)) : 1))
  // Each app has a square slot with its icon in the middle, and the slots run
  // straight to the edge of the dock.
  readonly property int iconInset: Style.spacing.md
  readonly property int slotSize: iconSize + iconInset * 2
  // Pinned apps draw at full strength, like the macOS Dock.
  readonly property real idleOpacity: 1.0

  // Minimized windows sit at the far end of the dock as wide tiles, like the
  // macOS Dock's window section: a divider, then one tile per window.
  readonly property real tileW: slotSize * (dock ? dock.tiles.width : 1.9)
  readonly property real tileH: slotSize * (dock ? dock.tiles.height : 0.62)
  readonly property real animStrength: dock ? Math.max(0, Math.min(1, dock.tiles.animation)) : 1
  // Strength 0 is instant; 1 runs motions at twice their base duration so the
  // slider has a clearly visible range.
  function animDuration(ms) { return Style.duration(ms * animStrength * 2) }
  // Icon rendering shared by app slots and minimized tiles: "color" shows the
  // artwork as-is; "mono" runs it through the tint shader.
  readonly property string iconStyle: dock && String(dock.tiles.style) === "color" ? "color" : "mono"
  readonly property color monoColor: {
    if (!dock) return Qt.color("#ffffff")
    var mode = String(dock.tiles.tintMode || "white")
    if (mode === "theme") return Commons.Color.foreground
    if (mode === "custom") {
      var c = Qt.color(String(dock.tiles.tint || ""))
      if (c && c.a > 0) return c
    }
    return Qt.color("#ffffff")
  }
  readonly property int minDivider: Math.max(1, Style.normalBorderWidth)
  readonly property int minGap: Style.spacing.sm
  readonly property int minimizedCount: dock && dock.minimizedItems ? dock.minimizedItems.length : 0
  readonly property real minSectionWidth: minimizedCount === 0 ? 0
    : window.vertical ? window.slotSize
    : window.minGap * 2 + window.minDivider + window.minimizedCount * window.tileW
  readonly property real minSectionHeight: minimizedCount === 0 ? 0
    : window.vertical ? window.minGap * 2 + window.minDivider + window.minimizedCount * window.tileW
    : window.slotSize

  // macOS magnification: icons grow as the pointer closes in along the
  // dock's axis. pointerPos is in the slot grid's coordinates, where the
  // apps button is slot 0 and app icons start at slot 1.
  readonly property int magRadius: slotSize * 2
  readonly property real magMax: 2.2
  // Tiles are wide pills; the same 2.2x reads as extreme on them, so they cap lower.
  readonly property real tileMagMax: 1.5
  // Length of the app-icon strip; minimized tiles start after it, so their
  // magnification centers need it as an offset.
  readonly property real stripLength: body ? body.stripLength : 0
  property point pointerPos: Qt.point(-9999, -9999)
  // Room inward of the dock for its menus and tooltips: the tallest menu has
  // seven rows plus the app-name header (eight rows), and the tooltip needs a
  // couple more. Sized statically so the surface does not resize — and the
  // dock flicker — every time a menu opens or closes.
  readonly property int popupRoom: Style.spacing.popupRowHeight * 16 + Style.spacing.sm * 2 + Style.normalBorderWidth * 2 + gap * 2
  // Icons pop away from the screen edge.
  readonly property int popOrigin: position === "top" ? Item.Top
    : position === "left" ? Item.Left
    : position === "right" ? Item.Right
    : Item.Bottom

  // The app being dragged along the dock, how far the pointer has taken it,
  // and the slot it would land in.
  property int dragIndex: -1
  property int dropIndex: -1
  property real dragOffset: 0
  readonly property bool dragging: dragIndex >= 0
  // Off while a drop resets the slots: they snap to where the reorder puts
  // them rather than sliding back from where they stepped aside. Set before
  // the drag state changes, so the slots never see the reset animated.
  property bool animateShifts: true
  // After a drop the slots have moved under a pointer that has not, so what
  // they think is hovered is stale until it moves again.
  property bool hoverStale: false
  property point dropPoint
  // Where an app dragged in from the app grid would land, or -1.
  property int insertIndex: -1

  // Where this window sits on its screen, which a point from the app grid's
  // fullscreen surface is given in: against its edge, clear of the space
  // other surfaces such as the bar reserve. Hyprland lists that space as
  // left, top, right, bottom.
  function origin() {
    var reserved = monitor && monitor.lastIpcObject && monitor.lastIpcObject.reserved ? monitor.lastIpcObject.reserved : [0, 0, 0, 0]
    var left = reserved[0] || 0, top = reserved[1] || 0, right = reserved[2] || 0, bottom = reserved[3] || 0
    var x = window.position === "right" ? screen.width - right - window.width : left
    var y = window.position === "bottom" ? screen.height - bottom - window.height : top
    return Qt.point(x, y)
  }

  // An app from the app grid lands where the pointer is, once it is over the
  // dock or close to it on the inward side.
  function moveExternalDrag(screenX, screenY) {
    var at = window.origin()
    var point = Qt.point(screenX - at.x - body.x, screenY - at.y - body.y)
    var reach = window.slotSize
    var along = window.vertical ? point.y : point.x
    var across = window.vertical ? point.x : point.y
    var length = window.vertical ? body.height : body.width
    var depth = window.vertical ? body.width : body.height
    var near = along >= -window.slotSize && along <= length + window.slotSize && across >= -reach && across <= depth + reach
    if (window.shown && window.autohide && near) window.revealed = true
    window.insertIndex = window.shown && near ? window.slotIndexAt(point) : -1
  }

  function dropExternalDrag(screenX, screenY, key) {
    window.moveExternalDrag(screenX, screenY)
    window.settleShifts()
    if (window.insertIndex >= 0 && key && window.dock) window.dock.pinAt(key, window.insertIndex)
    window.endExternalDrag()
  }

  function endExternalDrag() {
    window.insertIndex = -1
    if (window.autohide) hideTimer.restart()
  }

  // The slot a point along the dock falls before, counting from the first app.
  function slotIndexAt(point) {
    var along = window.vertical ? point.y : point.x
    var first = window.slotSize
    var count = window.dock ? window.dock.itemModel.count : 0
    return Math.max(0, Math.min(count, Math.round((along - first) / window.slotSize)))
  }
  property var menuItem: null
  property Item menuSlot: null
  // The apps button's menu: where the dock sits and whether it hides.
  property bool tileSettingsOpen: false
  readonly property string dockConfigScript: String(Qt.resolvedUrl("dock-config")).replace(/^file:\/\//, "")

  // Live-only update: sliders call this on every move so the dock previews
  // the value without spawning a shell.json writer per tick.
  function previewTile(key, value) {
    if (window.dock && window.dock.setTileLive) window.dock.setTileLive(key, value)
  }

  function setTile(key, value) {
    // Apply in memory first so sliders and toggles respond while dragging;
    // dock-config persists the same value to omatuck's settings file in the background.
    previewTile(key, value)
    if (!window.dockConfigScript) return
    Util.execDetached('"' + window.dockConfigScript + '" ' + Util.shellQuote(key) + ' ' + Util.shellQuote(String(value)))
  }
  // The Options section of an app's menu, and the card Show All Windows opens.
  property bool optionsOpen: false
  property var windowsItem: null
  // A minimized window's tile and its small menu.
  property var minMenuTile: null

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  // The app-name tooltip: pendingTip waits out the hover delay, tip is shown.
  property var pendingTip: null
  property var tip: null

  onShownChanged: {
    if (shown) return
    closeMenu()
    window.windowsItem = null
    window.pendingTip = null
    window.tip = null
    tipDelay.stop()
    window.revealed = false
  }

  function itemKey(item) {
    return item ? String(item.key || "") : ""
  }

  // "App name — window title" for a minimized tile's tooltip and menu header.
  function tileTipText(model) {
    if (!model || !window.dock) return ""
    var name = window.dock.nameFor(model)
    var title = String(model.title || "")
    return title && title !== name ? name + " — " + title : name
  }

  function pointerTip(item, slot, text) {
    if (!item || !window.dock || window.menuOpen) return
    if (window.tip && window.tip.slot === slot) return
    window.pendingTip = { item: item, slot: slot, text: text || "" }
    tipDelay.restart()
  }

  function clearTip(slot) {
    if (window.pendingTip && window.pendingTip.slot === slot) {
      window.pendingTip = null
      tipDelay.stop()
    }
    if (window.tip && window.tip.slot === slot) window.tip = null
  }

  // A tooltip pointing at a slot that is going away — its app closed, a tile
  // restored, the dock tucking off screen — would otherwise stay up forever.
  function dropHoverState() {
    window.pendingTip = null
    window.tip = null
    tipDelay.stop()
  }

  readonly property int appSlotCount: window.dock && window.dock.itemModel ? window.dock.itemModel.count : 0
  onAppSlotCountChanged: window.dropHoverState()
  onMinimizedCountChanged: window.dropHoverState()
  onTuckedChanged: if (window.tucked) window.dropHoverState()

  // The tooltip floats on the side of the dock away from the screen edge,
  // centered on its icon like the menus are.
  function tipY(popup) {
    if (!window.tip || !window.tip.slot) return 0
    var center = window.tip.slot.mapToItem(window.contentItem, 0, window.tip.slot.height / 2).y
    if (window.position === "top") return body.y + body.height + window.gap
    if (window.position === "bottom") return body.y - window.gap - popup.height
    return Math.max(window.gap, Math.min(window.height - popup.height - window.gap, center - popup.height / 2))
  }

  Timer {
    id: tipDelay
    interval: 600
    onTriggered: {
      window.tip = window.pendingTip
      window.pendingTip = null
    }
  }

  function openMenu(item, slot) {
    window.menuItem = item
    window.menuSlot = slot
    window.optionsOpen = false
    window.pendingTip = null
    window.tip = null
    tipDelay.stop()
    if (window.dock) window.dock.probeAutostart(window.itemKey(item))
  }

  function openTileSettings(slot) {
    window.menuItem = null
    window.minMenuTile = null
    window.optionsOpen = false
    window.menuSlot = slot
    // The menu row that asks for the card closes the menu right after this
    // runs, so the card opens once that has happened.
    Qt.callLater(function() { window.tileSettingsOpen = true })
  }

  function openWindowsCard(item) {
    // The menu row that asks for the card closes the menu right after this
    // runs, so the card's item is set once that has happened.
    Qt.callLater(function() { window.windowsItem = item })
  }

  function openMinMenu(tile) {
    window.menuItem = null
    window.minMenuTile = tile
    window.optionsOpen = false
    window.pendingTip = null
    window.tip = null
    tipDelay.stop()
  }

  function settleShifts() {
    window.animateShifts = false
    Qt.callLater(function() { window.animateShifts = true })
  }

  function endDrag() {
    window.settleShifts()
    window.hoverStale = true
    window.dragIndex = -1
    window.dropIndex = -1
    window.dragOffset = 0
  }

  function closeMenu() {
    window.menuItem = null
    window.menuSlot = null
    window.optionsOpen = false
    window.windowsItem = null
    window.minMenuTile = null
    window.tileSettingsOpen = false
    if (window.autohide) hideTimer.restart()
  }

  // Places the menu inward of the dock, centered on a slot.
  function popupX(slot, popup) {
    if (!slot) return 0
    var center = slot.mapToItem(window.contentItem, slot.width / 2, 0).x
    if (window.position === "left") return body.x + body.width + window.gap
    if (window.position === "right") return body.x - window.gap - popup.width
    return Math.max(window.gap, Math.min(window.width - popup.width - window.gap, center - popup.width / 2))
  }

  function popupY(slot, popup) {
    if (!slot) return 0
    var center = slot.mapToItem(window.contentItem, 0, slot.height / 2).y
    if (window.position === "top") return body.y + body.height + window.gap
    if (window.position === "bottom") return body.y - window.gap - popup.height
    return Math.max(window.gap, Math.min(window.height - popup.height - window.gap, center - popup.height / 2))
  }

  visible: !remapGuard.remapping
  color: "transparent"
  WlrLayershell.namespace: "omarchy-dock"
  WlrLayershell.layer: WlrLayer.Top
  WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
  // Kept clear of the bar's reserved edge, without reserving one of its own:
  // floating windows go where they are put.
  exclusionMode: window.shown ? ExclusionMode.Normal : ExclusionMode.Ignore
  exclusiveZone: window.gap + window.slotSize

  anchors {
    top: window.position !== "bottom"
    bottom: window.position !== "top"
    left: window.position !== "right"
    right: window.position !== "left"
  }

  implicitWidth: window.vertical ? window.gap + window.slotSize + window.popupRoom : 0
  implicitHeight: window.vertical ? 0 : window.gap + window.slotSize + window.popupRoom

  mask: Region {
    item: window.contentShown ? body : null

    Region { item: window.shown && window.autohide ? edgeTrigger : null }
    Region { item: menu.visible ? menu : null }
    Region { item: minMenu.visible ? minMenu : null }
    Region { item: tileSettings.visible ? tileSettings : null }
    Region { item: windowsCard.visible ? windowsCard : null }
  }

  onAutohideChanged: window.revealed = false

  Timer {
    id: hideTimer
    // Long enough to cross a gap between the edge and the icons, no longer.
    interval: 150
    onTriggered: {
      if (!bodyHover.hovered && !edgeHover.hovered && !window.menuOpen && !window.dragging) window.revealed = false
    }
  }

  // The strip along the screen edge that brings an auto-hidden dock back.
  Item {
    id: edgeTrigger

    readonly property int depth: window.gap + Style.spacing.xxs

    x: window.position === "left" ? 0 : window.position === "right" ? window.width - depth : body.x
    y: window.position === "top" ? 0 : window.position === "bottom" ? window.height - depth : body.y
    width: window.vertical ? depth : body.width
    height: window.vertical ? body.height : depth

    HoverHandler {
      id: edgeHover
      onHoveredChanged: {
        if (hovered) window.revealed = true
        else hideTimer.restart()
      }
    }
  }

  ScreenMoveRemap {
    id: remapGuard
    window: window
  }

  HyprlandFocusGrab {
    active: window.menuOpen
    windows: [window]
    onCleared: window.closeMenu()
  }

  Item {
    id: body

    // The strip keeps its order in every language, like the bar: drags and
    // drops reckon slots along x from the first app. Only the menu mirrors.
    LayoutMirroring.enabled: false
    LayoutMirroring.childrenInherit: true

    width: slots.implicitWidth + (window.vertical ? 0 : window.minSectionWidth)
    height: slots.implicitHeight + (window.vertical ? window.minSectionHeight : 0)
    readonly property real stripLength: window.vertical ? slots.implicitHeight : slots.implicitWidth
    // How far the dock is tucked past its edge. Auto-hide slides it, but only
    // while the dock is on screen: arriving on a floating workspace shows it
    // where it belongs at once.
    property real tuck: window.tucked ? window.slotSize + window.gap : 0

    // Tucking away is quicker than coming back. A gentler curve than
    // Style.easeOut, which crosses the short slide in a frame or two.
    Behavior on tuck {
      id: tuckMotion
      enabled: window.shown
      NumberAnimation {
        duration: window.animDuration(tuckMotion.targetValue > 0 ? 120 : 180)
        easing.type: Easing.OutCubic
      }
    }

    x: window.position === "left" ? window.gap - tuck
      : window.position === "right" ? window.width - width - window.gap + tuck
      : Math.round((window.width - width) / 2)
    y: window.position === "top" ? window.gap - tuck
      : window.position === "bottom" ? window.height - height - window.gap + tuck
      : Math.round((window.height - height) / 2)
    // Switching between tiled and floating workspaces shows and hides the dock
    // at once, with nothing to watch in between. Hidden by opacity rather than
    // visibility, so the icons keep their textures and are drawn on the first
    // frame back instead of being uploaded again.
    opacity: window.shown ? 1 : 0

    HoverHandler {
      id: bodyHover
      onHoveredChanged: {
        if (!hovered && window.autohide) hideTimer.restart()
        // Far away reads as "no magnification" for icons and tiles alike.
        if (!hovered) window.pointerPos = Qt.point(-9999, -9999)
      }
      // Only a real move clears it: the release itself reports the pointer too.
      onPointChanged: {
        window.pointerPos = point.position
        if (!window.hoverStale || window.dragging) return
        var at = point.position
        if (Math.hypot(at.x - window.dropPoint.x, at.y - window.dropPoint.y) > Style.space(4)) window.hoverStale = false
      }
    }

    Grid {
      id: slots
      x: 0
      y: 0
      width: implicitWidth
      height: implicitHeight
      columns: window.vertical ? 1 : appRepeater.count + 1

      AppsSlot {}

      Repeater {
        id: appRepeater
        model: window.dock ? window.dock.itemModel : null

        delegate: AppSlot {}
      }
    }

    // The minimized windows' section at the far end of the dock: a divider,
    // then one tile per window, like the macOS Dock.
    Item {
      id: minSection
      visible: window.minimizedCount > 0
      x: window.vertical ? 0 : slots.implicitWidth
      y: window.vertical ? slots.implicitHeight : 0
      width: window.minSectionWidth
      height: window.minSectionHeight

      Rectangle {
        x: window.vertical ? (minSection.width - width) / 2 : window.minGap
        y: window.vertical ? window.minGap : (minSection.height - height) / 2
        width: window.vertical ? minSection.width * 0.6 : window.minDivider
        height: window.vertical ? window.minDivider : minSection.height * 0.6
        radius: window.minDivider / 2
        color: Commons.Color.bar.text
        opacity: 0.35
      }

      Repeater {
        model: window.dock ? window.dock.minimizedItems : []

        delegate: MinTile {}
      }
    }
  }

  component Slot: Item {
    id: slot

    // Only the dragged icon is lifted while a drag is on; none of the others
    // pop as it passes over them.
    property bool hovered: mouse.containsMouse && !window.hoverStale && !window.dragging
    property bool pressed: mouse.pressed
    property alias mouse: mouse

    width: window.slotSize
    height: window.slotSize

    MouseArea {
      id: mouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      acceptedButtons: Qt.LeftButton | Qt.MiddleButton | Qt.RightButton
    }
  }

  component AppsSlot: Slot {
    id: appsSlot

    property real displayedShift: window.insertIndex >= 0 ? -window.slotSize / 2 : 0

    Behavior on displayedShift {
      enabled: window.animateShifts
      NumberAnimation { duration: window.animDuration(150); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut }
    }

    transform: Translate {
      x: window.vertical ? 0 : appsSlot.displayedShift
      y: window.vertical ? appsSlot.displayedShift : 0
    }

    mouse.onClicked: function(event) {
      if (event.button === Qt.RightButton) {
        window.openTileSettings(appsSlot)
        return
      }
      window.closeMenu()
      if (window.dock) window.dock.openApps()
    }

    // A grid of app squares reads as "all apps" in any icon theme. Drawn
    // rather than taken from a font, so its edges stay crisp on the
    // transparent dock and it fills its slot like the app icons beside it.
    Item {
      x: window.iconInset
      y: window.iconInset
      width: window.iconSize
      height: window.iconSize
      scale: 1 + (appsSlot.hovered ? 0.15 : 0) * window.animStrength
      transformOrigin: window.popOrigin

      Behavior on scale { NumberAnimation { duration: window.animDuration(120); easing.type: Easing.OutCubic } }

      Grid {
        readonly property int square: Math.round(window.iconSize * 0.22)

        anchors.centerIn: parent
        columns: 3
        spacing: Math.round(window.iconSize * 0.1)

        Repeater {
          model: 9

          delegate: Rectangle {
            width: parent.square
            height: parent.square
            radius: Math.max(1, Math.round(parent.square * 0.2))
            color: Commons.Color.bar.text
          }
        }
      }
    }
  }

  component AppSlot: Slot {
    id: appSlot

    required property int index
    required property string key
    readonly property var modelData: window.dock ? window.dock.itemFor(key) : null
    readonly property bool launching: !!window.dock && window.dock.isLaunching(key)
    readonly property bool lifted: window.dragIndex === index
    property point pressPoint
    property bool dragged: false
    readonly property int windowCount: modelData ? modelData.windows.length : 0
    property real pulse: 1

    // Slots between where the dragged app was and where it would land step
    // aside to make room; the dragged one follows the pointer.
    readonly property real shift: window.insertIndex >= 0 ? (index >= window.insertIndex ? 1 : -1) * window.slotSize / 2
      : !window.dragging ? 0
      : lifted ? window.dragOffset
      : (window.dragIndex < index && index <= window.dropIndex) ? -window.slotSize
      : (window.dropIndex <= index && index < window.dragIndex) ? window.slotSize
      : 0
    property real displayedShift: shift

    // macOS magnification: the icon grows as the pointer closes in along the
    // dock's axis. The apps button sits in slot 0, so app icons start at 1.
    readonly property real magnified: {
      if (window.dragging || window.insertIndex >= 0) return lifted ? 1.15 : 1
      var along = window.vertical ? window.pointerPos.y : window.pointerPos.x
      var center = (index + 1) * window.slotSize + window.slotSize / 2
      return DockModel.magnification(along - center, window.magRadius, window.magMax)
    }

    onHoveredChanged: {
      if (hovered) window.pointerTip(modelData, appSlot)
      else window.clearTip(appSlot)
    }

    // Only while dragging: once the drop reorders the slots, they are already
    // where they were shown.
    Behavior on displayedShift {
      enabled: window.animateShifts && ((window.dragging && !appSlot.lifted) || window.insertIndex >= 0)
      NumberAnimation { duration: window.animDuration(150); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut }
    }

    // A magnified icon draws over its neighbours.
    z: (lifted || magnified > 1.02) ? 1 : 0

    // The slot, and the pointer handling in it, stays where it is; only the
    // icon moves. Reading the pointer through a slot that moves with it would
    // feed each move back into the next.
    function bodyPoint(event) {
      return appSlot.mapToItem(body, event.x, event.y)
    }

    mouse.onPressed: function(event) {
      appSlot.dragged = false
      if (event.button === Qt.LeftButton) appSlot.pressPoint = appSlot.bodyPoint(event)
    }

    mouse.onPositionChanged: function(event) {
      if (!(appSlot.mouse.pressedButtons & Qt.LeftButton)) return
      var point = appSlot.bodyPoint(event)
      var delta = window.vertical ? point.y - appSlot.pressPoint.y : point.x - appSlot.pressPoint.x
      // A press that wanders is a drag in the making, not a click.
      if (Math.hypot(point.x - appSlot.pressPoint.x, point.y - appSlot.pressPoint.y) > Style.space(4)) appSlot.dragged = true
      if (!window.dragging) {
        if (Math.abs(delta) < Style.space(6)) return
        window.closeMenu()
        // The landing slot first: with the dragged slot set and no landing
        // slot yet, every slot before it would count as in between and step
        // aside for a moment.
        window.dropIndex = appSlot.index
        window.dragIndex = appSlot.index
      }
      if (!appSlot.lifted) return
      window.dragOffset = delta
      window.dropIndex = DockModel.dropIndex(appSlot.index, delta, window.slotSize, appRepeater.count)
    }

    mouse.onReleased: function(event) {
      if (!appSlot.lifted) return
      window.dropPoint = appSlot.mapToItem(body, event.x, event.y)
      var from = window.dragIndex
      var to = window.dropIndex
      appSlot.dragged = true
      window.endDrag()
      // macOS: dragging an icon well away from the dock takes it out.
      var out = window.slotSize / 2
      var outside = window.dropPoint.x < -out || window.dropPoint.x > body.width + out
        || window.dropPoint.y < -out || window.dropPoint.y > body.height + out
      if (outside) {
        if (appSlot.modelData) window.dock.setPinned(appSlot.modelData.key, false)
        return
      }
      window.dock.moveItem(from, to)
    }

    mouse.onCanceled: if (appSlot.lifted) window.endDrag()

    // Scrolling over an app's icon cycles its windows, like the macOS Dock.
    mouse.onWheel: function(event) {
      if (event.angleDelta.y === 0) return
      if (window.dock) window.dock.cycleWindow(appSlot.modelData, event.angleDelta.y > 0 ? 1 : -1)
    }

    mouse.onClicked: function(event) {
      // A drag ends in a release over the app, which is not a click on it.
      if (appSlot.dragged) {
        appSlot.dragged = false
        return
      }
      if (event.button === Qt.RightButton) {
        window.openMenu(appSlot.modelData, appSlot)
        return
      }
      window.closeMenu()
      if (event.button === Qt.MiddleButton) window.dock.launch(appSlot.modelData)
      else window.dock.activate(appSlot.modelData)
    }

    // Running apps are drawn in full, pinned ones that are not running faded,
    // and one that is starting pulses between the two.
    Item {
      x: window.iconInset
      y: window.iconInset
      width: window.iconSize
      height: window.iconSize
      opacity: appSlot.launching ? appSlot.pulse : (appSlot.windowCount > 0 ? 1 : window.idleOpacity)
      transform: Translate {
        x: window.vertical ? 0 : appSlot.displayedShift
        y: window.vertical ? appSlot.displayedShift : 0
      }
      scale: 1 + Math.max(appSlot.magnified - 1, (appSlot.lifted || appSlot.hovered) ? 0.15 : 0) * window.animStrength
      transformOrigin: window.popOrigin

      Behavior on scale { NumberAnimation { duration: window.animDuration(120); easing.type: Easing.OutCubic } }

      // Agent windows all share one dock entry, so several open at once stack
      // up behind the icon like a deck — one peeking layer per extra window,
      // capped at three. Lives inside the icon's transform so it magnifies
      // and shifts with it.
      Repeater {
        model: (appSlot.modelData && appSlot.modelData.key === "org.omarchy.agent")
               ? Math.min(Math.max(appSlot.windowCount - 1, 0), 3) : 0
        delegate: Rectangle {
          required property int index
          readonly property int step: Math.max(7, Math.round(window.iconSize * 0.22))
          width: window.iconSize
          height: window.iconSize
          radius: Math.round(window.iconSize * 0.18)
          x: -(index + 1) * step
          y: -(index + 1) * step
          color: "white"
          opacity: 0.38
          border.color: "black"
          border.width: 1
        }
      }

      Image {
        id: appIcon
        anchors.fill: parent
        sourceSize: Qt.size(window.iconSize * 2, window.iconSize * 2)
        source: window.dock && appSlot.modelData ? window.dock.iconFor(appSlot.modelData) : ""
        fillMode: Image.PreserveAspectFit
        asynchronous: true
        smooth: true
        mipmap: true
        opacity: window.iconStyle === "color" ? 1 : 0
      }

      // White-ink icons: the shader keeps each pixel's luminance as the
      // white's alpha, so the icon reads as a white glyph with its shading
      // intact. QtQuick.Effects is a silent no-op in this build, so a small
      // .qsb shader does the work. The tint follows the tile settings:
      // white, the theme foreground, or a custom RGB.
      ShaderEffect {
        anchors.fill: parent
        visible: window.iconStyle === "mono"
        property variant source: appIcon
        property color tintColor: window.monoColor
        fragmentShader: Qt.resolvedUrl("shaders/tint.frag.qsb")
      }
    }

    // The macOS running indicator: a dot under the icon of every app with a
    // window, and while one is launching.
    Rectangle {
      width: Math.max(4, Math.round(window.iconSize * 0.18))
      height: width
      radius: width / 2
      anchors.horizontalCenter: parent.horizontalCenter
      y: window.iconInset + window.iconSize + window.iconInset / 2 - height / 2
      color: "white"
      opacity: (appSlot.windowCount > 0 || appSlot.launching) ? 1 : 0
      visible: opacity > 0

      Behavior on opacity { NumberAnimation { duration: window.animDuration(150) } }
    }

    // A window asking for attention marks its app's icon, like the macOS
    // notification badge but a dot, since counts are not knowable.
    Rectangle {
      readonly property int badge: Math.max(8, Math.round(window.iconSize * 0.26))
      visible: !!window.dock && window.dock.isUrgent(appSlot.modelData)
      width: badge
      height: badge
      radius: badge / 2
      x: window.iconInset + window.iconSize - badge * 0.7
      y: window.iconInset - badge * 0.4
      color: Commons.Color.urgent
      border.color: Commons.Color.bar.background
      border.width: Math.max(1, Style.normalBorderWidth)
    }

    // With animations off it holds still rather than spinning through
    // zero-length steps.
    SequentialAnimation {
      running: appSlot.launching && !Style.reduceMotion
      loops: Animation.Infinite
      onRunningChanged: if (!running) appSlot.pulse = 1

      NumberAnimation { target: appSlot; property: "pulse"; from: 1; to: window.idleOpacity; duration: window.animDuration(500); easing.type: Easing.InOutSine }
      NumberAnimation { target: appSlot; property: "pulse"; to: 1; duration: window.animDuration(500); easing.type: Easing.InOutSine }
    }
  }

  // A minimized window's tile: icon and title in a wide pill, like the macOS
  // Dock's window section. Clicking restores the window; right-click opens
  // its small menu.
  component MinTile: Item {
    id: tile

    required property int index
    required property var modelData

    readonly property real tileIconSize: Math.round(window.iconSize * 0.5)
    readonly property int tilePad: Style.spacing.xs
    readonly property bool tileShowTitle: !window.dock || window.dock.tiles.showTitle

    readonly property bool hovered: tileMouse.containsMouse

    // Same magnification curve as the app icons, centered on this tile's
    // position past the app strip.
    readonly property real magnified: {
      if (window.dragging) return 1
      var along = window.vertical ? window.pointerPos.y : window.pointerPos.x
      var center = window.stripLength + window.minGap * 2 + window.minDivider + (index + 0.5) * window.tileW
      return DockModel.magnification(along - center, window.magRadius, window.tileMagMax)
    }

    width: window.vertical ? window.slotSize : window.tileW
    height: window.vertical ? window.tileW : window.slotSize
    x: window.vertical ? 0 : window.minGap * 2 + window.minDivider + index * window.tileW
    y: window.vertical ? window.minGap * 2 + window.minDivider + index * window.tileW : 0

    scale: 1 + Math.max(magnified - 1, hovered ? 0.06 : 0) * window.animStrength
    transformOrigin: Item.Center
    z: magnified > 1.02 ? 1 : 0

    Behavior on scale { NumberAnimation { duration: window.animDuration(120); easing.type: Easing.OutCubic } }

    BorderSurface {
      id: tileSurface
      anchors.centerIn: parent
      width: parent.width - tile.tilePad * 2
      height: window.vertical ? parent.height - tile.tilePad * 2 : Math.round(window.slotSize * (window.dock ? window.dock.tiles.height : 0.62))
      // No border: popups.border is the theme accent, which reads as a loud
      // outline on a tile that should sit quietly in the dock.
      color: Commons.Color.popups.background
      borderSpec: Border.none()
      padding: tile.tilePad
      // Pill-shaped: radius follows the smaller side so horizontal and
      // vertical tiles both stay rounded.
      radius: Math.round(Math.min(width, height) * 0.3)
      opacity: 0.92

      Item {
        x: tileSurface.contentLeftInset
        y: tileSurface.contentTopInset
        width: tileSurface.width - tileSurface.contentLeftInset - tileSurface.contentRightInset
        height: tileSurface.height - tileSurface.contentTopInset - tileSurface.contentBottomInset

        Item {
          id: tileIcon
          width: tile.tileIconSize
          height: tile.tileIconSize
          x: window.vertical ? (parent.width - width) / 2 : tile.tilePad
          y: window.vertical ? tile.tilePad : (parent.height - height) / 2

          Image {
            id: tileIconImage
            anchors.fill: parent
            sourceSize: Qt.size(tile.tileIconSize * 2, tile.tileIconSize * 2)
            source: window.dock && tile.modelData ? window.dock.iconFor(tile.modelData) : ""
            fillMode: Image.PreserveAspectFit
            asynchronous: true
            smooth: true
            mipmap: true
            opacity: window.iconStyle === "color" ? 1 : 0
          }

          ShaderEffect {
            anchors.fill: parent
            visible: window.iconStyle === "mono"
            property variant source: tileIconImage
            property color tintColor: window.monoColor
            fragmentShader: Qt.resolvedUrl("shaders/tint.frag.qsb")
          }
        }

        Text {
          visible: tile.tileShowTitle
          text: tile.modelData
            ? (String(tile.modelData.title || "") || (window.dock ? window.dock.nameFor(tile.modelData) : ""))
            : ""
          color: Commons.Color.popups.text
          font.family: Style.font.family
          font.pixelSize: Style.font.bodySmall
          elide: Text.ElideRight
          wrapMode: Text.NoWrap
          clip: true
          x: window.vertical ? tile.tilePad : tileIcon.x + tileIcon.width + Style.spacing.xxs
          y: window.vertical ? tileIcon.y + tileIcon.height + Style.spacing.xs : 0
          width: window.vertical ? parent.width - tile.tilePad * 2 : parent.width - x - tile.tilePad
          height: window.vertical ? parent.height - y - tile.tilePad : parent.height
          verticalAlignment: window.vertical ? Text.AlignTop : Text.AlignVCenter
          horizontalAlignment: window.vertical ? Text.AlignHCenter : Text.AlignLeft
        }
      }
    }

    MouseArea {
      id: tileMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      acceptedButtons: Qt.LeftButton | Qt.RightButton

      onClicked: function(event) {
        if (event.button === Qt.RightButton) {
          window.openMinMenu(tile)
          return
        }
        window.closeMenu()
        if (tile.modelData && window.dock) window.dock.restoreMinimized(tile.modelData)
      }
    }

    onHoveredChanged: {
      if (hovered) window.pointerTip(modelData, tile, window.tileTipText(modelData))
      else window.clearTip(tile)
    }
  }

  BorderSurface {
    id: menu

    readonly property var item: window.menuItem
    readonly property bool hasEntry: !!item && !!window.dock && !!window.dock.entryFor(item)
    readonly property bool running: !!item && item.windows.length > 0

    visible: window.contentShown && !!item
    width: Math.max(Style.space(140), menuColumn.implicitWidth) + padding * 2
    height: menuColumn.implicitHeight + padding * 2
    x: window.popupX(window.menuSlot, menu)
    y: window.popupY(window.menuSlot, menu)
    radius: Style.cornerRadius
    color: Commons.Color.popups.background
    borderSpec: Border.surfaceSpec("popups", "border", Commons.Color.popups.border, Style.normalBorderWidth)
    padding: Style.spacing.sm

    Column {
      id: menuColumn
      x: menu.contentLeftInset
      y: menu.contentTopInset
      width: menu.width - menu.contentLeftInset - menu.contentRightInset

      // The macOS Dock menu opens with the app's name.
      Text {
        visible: !!menu.item
        width: parent.width
        bottomPadding: Style.spacing.xs
        textFormat: Text.PlainText
        text: menu.item && window.dock ? window.dock.nameFor(menu.item) : ""
        color: Commons.Color.popups.text
        font.family: Style.font.family
        font.pixelSize: Style.font.body
        font.weight: Font.DemiBold
        elide: Text.ElideRight
      }

      // Options, like the macOS Dock menu: pin state and Open at Login.
      MenuRow {
        id: optionsRow
        visible: menu.hasEntry
        text: strings.t("dockMenu.options")
        staysOpen: true
        marker: window.optionsOpen ? "▾" : "▸"
        onTriggered: window.optionsOpen = !window.optionsOpen
      }

      MenuRow {
        visible: window.optionsOpen && menu.hasEntry
        indent: 1
        text: Commons.I18n.t("dock.keepInDock")
        // Read the live pin state, not the item snapshot: items rebuild when
        // pins change and a stale item.pinned leaves the checkmark wrong.
        checked: menu.item ? window.dock.isPinned(menu.item.key) : false
        onTriggered: menu.item && window.dock.setPinned(menu.item.key, !window.dock.isPinned(menu.item.key))
      }

      MenuRow {
        visible: window.optionsOpen && menu.hasEntry
        indent: 1
        text: strings.t("dockMenu.openAtLogin")
        checked: !!menu.item && window.dock.openAtLoginEnabled(menu.item.key)
        onTriggered: window.dock.setOpenAtLogin(menu.item.key, !window.dock.openAtLoginEnabled(menu.item.key))
      }

      MenuRow {
        visible: menu.running && menu.item.windows.length > 0
        text: strings.t("dockMenu.showAllWindows")
        onTriggered: window.openWindowsCard(menu.item)
      }

      MenuRow {
        visible: menu.running
        text: strings.t("dockMenu.hide")
        onTriggered: window.dock.minimizeApp(menu.item)
      }

      MenuRow {
        visible: menu.hasEntry
        text: Commons.I18n.t("dock.newWindow")
        onTriggered: window.dock.launch(menu.item)
      }

      MenuRow {
        visible: menu.running
        text: Commons.I18n.t("dock.quit")
        onTriggered: window.dock.quit(menu.item)
      }
    }
  }

  // A minimized window tile's menu: restore it or close it.
  BorderSurface {
    id: minMenu

    readonly property var tile: window.minMenuTile
    readonly property var model: tile ? tile.modelData : null

    visible: window.contentShown && !!tile
    width: Math.max(Style.space(140), minMenuColumn.implicitWidth) + padding * 2
    height: minMenuColumn.implicitHeight + padding * 2
    x: window.popupX(tile, minMenu)
    y: window.popupY(tile, minMenu)
    radius: Style.cornerRadius
    color: Commons.Color.popups.background
    borderSpec: Border.surfaceSpec("popups", "border", Commons.Color.popups.border, Style.normalBorderWidth)
    padding: Style.spacing.sm

    Column {
      id: minMenuColumn
      x: minMenu.contentLeftInset
      y: minMenu.contentTopInset
      width: minMenu.width - minMenu.contentLeftInset - minMenu.contentRightInset

      Text {
        visible: !!minMenu.model
        width: parent.width
        bottomPadding: Style.spacing.xs
        textFormat: Text.PlainText
        text: window.tileTipText(minMenu.model)
        color: Commons.Color.popups.text
        font.family: Style.font.family
        font.pixelSize: Style.font.body
        font.weight: Font.DemiBold
        elide: Text.ElideRight
      }

      MenuRow {
        text: strings.t("dockMenu.restore")
        onTriggered: {
          if (minMenu.model && window.dock) window.dock.restoreMinimized(minMenu.model)
          window.closeMenu()
        }
      }

      MenuRow {
        text: strings.t("dockMenu.closeWindow")
        onTriggered: {
          var win = minMenu.model ? minMenu.model.window : null
          if (win && win.toplevel) win.toplevel.close()
          window.closeMenu()
        }
      }
    }
  }

  // Minimized-tile settings: style, tint, sizes and motion, written through
  // dock-config into omatuck's settings file where the dock's file watch picks it up.
  BorderSurface {
    id: tileSettings
    objectName: "tileSettings"
    // Sliders and chips must read left-to-right regardless of locale.
    LayoutMirroring.enabled: false

    readonly property var tiles: window.dock ? window.dock.tiles : ({})

    visible: window.contentShown && window.tileSettingsOpen
    width: Math.max(Style.space(230), tileSettingsColumn.implicitWidth) + padding * 2
    height: Math.min(tileSettingsColumn.implicitHeight + padding * 2,
      window.vertical ? window.height - window.gap * 2 : window.popupRoom - window.gap)
    x: {
      if (window.position === "left" || window.position === "right") {
        var cx = window.position === "left" ? body.x + body.width + window.gap : body.x - window.gap - width
        return Math.max(window.gap, Math.min(window.width - width - window.gap, cx))
      }
      return Math.max(window.gap, Math.min(window.width - width - window.gap, (window.width - width) / 2))
    }
    y: {
      if (window.position === "left" || window.position === "right") {
        return Math.max(window.gap, Math.min(window.height - height - window.gap, (window.height - height) / 2))
      }
      if (window.position === "top") return body.y + body.height + window.gap
      return body.y - window.gap - height
    }
    radius: Style.cornerRadius
    color: Commons.Color.popups.background
    borderSpec: Border.surfaceSpec("popups", "border", Commons.Color.popups.border, Style.normalBorderWidth)
    padding: Style.spacing.sm

    Flickable {
      anchors.fill: parent
      contentWidth: width
      contentHeight: tileSettingsColumn.implicitHeight
      clip: true
      boundsBehavior: Flickable.StopAtBounds
      interactive: contentHeight > height

      Column {
        id: tileSettingsColumn
        x: tileSettings.contentLeftInset
        y: tileSettings.contentTopInset
        width: tileSettings.width - tileSettings.contentLeftInset - tileSettings.contentRightInset
        spacing: Style.spacing.xs

        Text {
          bottomPadding: Style.spacing.xxs
          textFormat: Text.PlainText
          text: strings.t("dockMenu.tileSettings")
        color: Commons.Color.popups.text
        font.family: Style.font.family
        font.pixelSize: Style.font.body
        font.weight: Font.DemiBold
      }

      Text {
        textFormat: Text.PlainText
        text: strings.t("dockTiles.position")
        color: Commons.Color.popups.text
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
      }

      Row {
        width: parent.width
        spacing: Style.spacing.xs

        Repeater {
          model: ["top", "bottom", "left", "right"]

          delegate: Rectangle {
            required property string modelData

            readonly property bool active: window.position === modelData

            width: (parent.width - 3 * Style.spacing.xs) / 4
            height: Style.spacing.controlHeight
            radius: Style.cornerRadius
            color: active ? Style.selectedFillFor(Commons.Color.popups.text, Commons.Color.accent) : "transparent"
            border.color: active ? "transparent" : Commons.Color.popups.text
            border.width: active ? 0 : 1

            Text {
              anchors.centerIn: parent
              textFormat: Text.PlainText
              text: Commons.I18n.t("dock.position" + modelData[0].toUpperCase() + modelData.slice(1))
              color: Commons.Color.popups.text
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
            }

            MouseArea {
              anchors.fill: parent
              cursorShape: Qt.PointingHandCursor
              onClicked: Util.execDetached("omarchy-dock position " + modelData)
            }
          }
        }
      }

      Row {
        width: parent.width
        spacing: Style.spacing.xs

        Repeater {
          model: ["color", "mono"]

          delegate: Rectangle {
            required property string modelData
            required property int index

            readonly property bool active: String(tileSettings.tiles.style || "mono") === modelData

            width: (parent.width - Style.spacing.xs) / 2
            height: Style.spacing.controlHeight
            radius: Style.cornerRadius
            color: active ? Style.selectedFillFor(Commons.Color.popups.text, Commons.Color.accent) : "transparent"
            border.color: active ? "transparent" : Commons.Color.popups.text
            border.width: active ? 0 : 1

            Text {
              anchors.centerIn: parent
              textFormat: Text.PlainText
              text: strings.t("dockTiles.style." + modelData)
              color: Commons.Color.popups.text
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
            }

            MouseArea {
              anchors.fill: parent
              cursorShape: Qt.PointingHandCursor
              onClicked: window.setTile("style", modelData)
            }
          }
        }
      }

      // Monochrome tint: white, the theme foreground, or a custom RGB.
      Column {
        visible: String(tileSettings.tiles.style || "mono") !== "color"
        width: parent.width
        spacing: Style.spacing.xxs

        Row {
          width: parent.width
          spacing: Style.spacing.xs

          Repeater {
            model: ["white", "theme", "custom"]

            delegate: Rectangle {
              required property string modelData

              readonly property bool active: String(tileSettings.tiles.tintMode || "white") === modelData

              width: (parent.width - 2 * Style.spacing.xs) / 3
              height: Style.spacing.controlHeight
              radius: Style.cornerRadius
              color: active ? Style.selectedFillFor(Commons.Color.popups.text, Commons.Color.accent) : "transparent"
              border.color: active ? "transparent" : Commons.Color.popups.text
              border.width: active ? 0 : 1

              Text {
                anchors.centerIn: parent
                textFormat: Text.PlainText
                text: strings.t("dockTiles.tint." + modelData)
                color: Commons.Color.popups.text
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
              }

              MouseArea {
                anchors.fill: parent
                cursorShape: Qt.PointingHandCursor
                onClicked: window.setTile("tintMode", modelData)
              }
            }
          }
        }

        Column {
          visible: String(tileSettings.tiles.tintMode || "white") === "custom"
          width: parent.width
          spacing: Style.spacing.xxs

          readonly property color tintColor: {
            var c = Qt.color(String(tileSettings.tiles.tint || ""))
            return c && c.a > 0 ? c : Qt.color("#ffffff")
          }

          function hex(v) { return ("0" + Math.round(v * 255).toString(16)).slice(-2) }

          function composedTint(channel, v) {
            var c = tintColor
            var r = channel === "r" ? v : c.r
            var g = channel === "g" ? v : c.g
            var b = channel === "b" ? v : c.b
            return "#" + hex(r) + hex(g) + hex(b)
          }

          Repeater {
            model: [
              { channel: "r", label: "R" },
              { channel: "g", label: "G" },
              { channel: "b", label: "B" }
            ]

            delegate: Row {
              required property var modelData
              width: parent.width
              spacing: Style.spacing.xs

              Text {
                width: Style.space(10)
                anchors.verticalCenter: parent.verticalCenter
                textFormat: Text.PlainText
                text: modelData.label
                color: Commons.Color.popups.text
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
              }

              PanelSlider {
                width: parent.width - Style.space(10) - Style.spacing.xs
                minimum: 0
                maximum: 1
                step: 0.01
                property color base: parent.parent.tintColor
                readonly property real channelValue: modelData.channel === "r" ? base.r : modelData.channel === "g" ? base.g : base.b
                value: channelValue
                onMoved: function(v) {
                  window.previewTile("tint", parent.parent.composedTint(modelData.channel, v))
                }
                onReleased: function(v) {
                  window.setTile("tint", parent.parent.composedTint(modelData.channel, v))
                }
              }
            }
          }
        }
      }

      Column {
        width: parent.width
        spacing: Style.spacing.xxs

        Repeater {
          model: [
            { key: "iconScale", label: "dockTiles.iconSize", min: 0.6, max: 1.4, step: 0.05 },
            { key: "width", label: "dockTiles.width", min: 1.2, max: 3.0, step: 0.1 },
            { key: "height", label: "dockTiles.height", min: 0.4, max: 0.9, step: 0.02 },
            { key: "animation", label: "dockTiles.animation", min: 0, max: 1, step: 0.05 }
          ]

          delegate: Column {
            required property var modelData
            width: parent.width

            Text {
              textFormat: Text.PlainText
              text: strings.t(modelData.label)
              color: Commons.Color.popups.text
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
            }

            PanelSlider {
              width: parent.width
              minimum: modelData.min
              maximum: modelData.max
              step: modelData.step
              value: Number(tileSettings.tiles[modelData.key] !== undefined ? tileSettings.tiles[modelData.key] : (modelData.key === "iconScale" ? 1 : modelData.key === "width" ? 1.9 : modelData.key === "height" ? 0.62 : 1))
              onMoved: function(v) { window.previewTile(modelData.key, String(Math.round(v * 100) / 100)) }
              onReleased: function(v) { window.setTile(modelData.key, String(Math.round(v * 100) / 100)) }
            }
          }
        }
      }

      Toggle {
        width: parent.width
        label: strings.t("dockTiles.showTitle")
        checked: tileSettings.tiles.showTitle !== false && tileSettings.tiles.showTitle !== "false"
        onClicked: window.setTile("showTitle", tileSettings.tiles.showTitle === false ? "true" : "false")
      }

      Toggle {
        width: parent.width
        label: strings.t("dockTiles.autoHide")
        checked: window.autohide
        onClicked: Util.execDetached("omarchy-dock visibility " + (window.autohide ? "always" : "hidden"))
      }
      }
    }
  }

  // Show All Windows: the app's windows in a card above the dock, like the
  // macOS Dock's window list. Picking one brings it forward.
  BorderSurface {
    id: windowsCard

    readonly property var item: window.windowsItem
    readonly property var windows: item ? item.windows : []

    visible: window.contentShown && !!item && windows.length > 0
    width: Math.max(Style.space(200), windowsColumn.implicitWidth) + padding * 2
    height: Math.min(windowsColumn.implicitHeight + padding * 2, window.height - window.popupRoom - window.gap * 2)
    x: Math.max(window.gap, Math.min(window.width - width - window.gap, (window.width - width) / 2))
    y: {
      if (window.position === "top") return body.y + body.height + window.gap
      if (window.position === "bottom") return body.y - window.gap - height
      var first = window.slotSize
      var center = first + windows.length * window.slotSize / 2 - window.slotSize / 2
      return Math.max(window.gap, Math.min(window.height - height - window.gap, center - height / 2))
    }
    radius: Style.cornerRadius
    color: Commons.Color.popups.background
    borderSpec: Border.surfaceSpec("popups", "border", Commons.Color.popups.border, Style.normalBorderWidth)
    padding: Style.spacing.sm

    Flickable {
      anchors.fill: parent
      contentWidth: width
      contentHeight: windowsColumn.implicitHeight
      clip: true
      boundsBehavior: Flickable.StopAtBounds
      interactive: contentHeight > height

      Column {
        id: windowsColumn
        x: windowsCard.contentLeftInset
        y: windowsCard.contentTopInset
        width: windowsCard.width - windowsCard.contentLeftInset - windowsCard.contentRightInset
        spacing: Style.spacing.xs

        Repeater {
          model: windowsCard.windows

          delegate: MenuRow {
            required property var modelData

            height: visible ? Style.spacing.popupRowHeight * 1.6 : 0
            text: ""
            staysOpen: true
            property string winTitle: {
              var t = String(modelData.title || "")
              if (!t && windowsCard.item && window.dock) t = window.dock.nameFor(windowsCard.item)
              var ws = String(modelData.workspaceName || "")
              var label = strings.t("dockMenu.windowOnWorkspace")
              label = label.split("%1").join(t).split("%2").join(ws)
              return ws ? label : t
            }
            onTriggered: {
              if (window.dock) window.dock.bringForward(modelData)
              window.windowsItem = null
            }

            Text {
              anchors.verticalCenter: parent.verticalCenter
              anchors.left: parent.left
              anchors.leftMargin: Style.spacing.controlPaddingX
              width: parent.width - Style.spacing.controlPaddingX * 2
              textFormat: Text.PlainText
              text: parent.winTitle
              color: Commons.Color.popups.text
              font.family: Style.font.family
              font.pixelSize: Style.font.body
              elide: Text.ElideRight
            }
          }
        }
      }
    }
  }

  // The app-name tooltip, floating on the side of the dock away from the
  // screen edge. It is not in the mask, so it never takes a click.
  BorderSurface {
    id: tipSurface

    readonly property string tipText: {
      if (!window.tip || !window.dock) return ""
      return window.tip.text ? window.tip.text : window.dock.nameFor(window.tip.item)
    }

    visible: window.contentShown && window.tip !== null && tipText !== ""
    width: tipTextMetrics.implicitWidth + padding * 2 + Style.spacing.controlPaddingX * 2
    height: tipTextMetrics.implicitHeight + padding * 2 + Style.spacing.controlPaddingY * 2
    x: window.popupX(window.tip ? window.tip.slot : null, tipSurface)
    y: window.tip && window.tip.slot ? window.tipY(tipSurface) : 0
    radius: Style.cornerRadius
    color: Commons.Color.popups.background
    borderSpec: Border.surfaceSpec("popups", "border", Commons.Color.popups.border, Style.normalBorderWidth)
    padding: Style.spacing.xs

    Text {
      id: tipTextMetrics
      x: tipSurface.contentLeftInset + Style.spacing.controlPaddingX
      y: tipSurface.contentTopInset + Style.spacing.controlPaddingY
      textFormat: Text.PlainText
      text: tipSurface.tipText
      color: Commons.Color.popups.text
      font.family: Style.font.family
      font.pixelSize: Style.font.bodySmall
    }
  }

  component MenuRow: Rectangle {
    id: row

    property string text: ""
    property bool checked: false
    // Rows that toggle a section rather than picking something keep the menu
    // open, like the macOS Options row.
    property bool staysOpen: false
    // Submenu rows sit in from the edge.
    property int indent: 0
    // A right-side marker, like the macOS submenu arrow.
    property string marker: ""
    signal triggered()

    width: parent ? parent.width : 0
    height: visible ? Style.spacing.popupRowHeight : 0
    radius: Style.cornerRadius
    color: rowMouse.containsMouse ? Style.hoverFill : "transparent"

    Text {
      anchors.verticalCenter: parent.verticalCenter
      anchors.left: parent.left
      anchors.leftMargin: Style.spacing.controlPaddingX + row.indent * Style.spacing.md
      textFormat: Text.PlainText
      text: row.text
      color: Commons.Color.popups.text
      font.family: Style.font.family
      font.pixelSize: Style.font.body
    }

    Text {
      visible: row.marker !== ""
      anchors.verticalCenter: parent.verticalCenter
      anchors.right: parent.right
      anchors.rightMargin: Style.spacing.controlPaddingX
      textFormat: Text.PlainText
      text: row.marker
      color: Commons.Color.popups.text
      font.family: Style.font.family
      font.pixelSize: Style.font.body
    }

    Text {
      visible: row.checked
      anchors.verticalCenter: parent.verticalCenter
      anchors.right: parent.right
      anchors.rightMargin: row.marker !== "" ? Style.spacing.controlPaddingX + Style.spacing.md : Style.spacing.controlPaddingX
      textFormat: Text.PlainText
      text: "✓"
      color: Commons.Color.accent
      font.family: Style.font.family
      font.pixelSize: Style.font.body
    }

    MouseArea {
      id: rowMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: {
        row.triggered()
        if (!row.staysOpen) window.closeMenu()
      }
    }
  }
}
