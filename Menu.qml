import QtQuick

// Menu-kind entry point. The "menu" kind is what makes the host inject
// shell.appLibrary into the dock (the app grid's data source), so it must
// stay declared even though the dock is a service. When summoned (e.g. from
// the Omarchy menu), this opens the dock's app grid.
Item {
  function open(payloadJson) {
    var service = shell && shell.serviceFor && manifest
      ? shell.serviceFor(manifest.id) : null
    if (service && service.openAppGrid) service.openAppGrid()
  }

  function close() {}
}
