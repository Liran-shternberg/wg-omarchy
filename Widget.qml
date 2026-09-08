import QtQuick
import Quickshell
import Quickshell.Io
import QtCore
import qs.Commons
import qs.Ui

Panel {
  id: root
  moduleName: "wg-omarchy"

  // WireGuard profiles are discovered dynamically from /etc/wireguard/*.conf.
  // Each entry will contain:
  //   interface: config filename without .conf
  //   name:      user-facing display name
  //   active:    whether the interface currently exists
  property var profiles: []

  readonly property bool vpnOn: {
    for (var i = 0; i < profiles.length; ++i) {
      if (profiles[i].active)
        return true
    }
    return false
  }

  property bool discoveryComplete: false

  // What the password prompt will authorize:
  // "discover" or "toggle".
  property string pendingOperation: ""
  property string pendingProfile: ""
  property string pendingAction: ""

  property string editingProfile: ""
  property string editingName: ""

  property bool showingPrompt: false
  property string passwordText: ""
  property bool busy: false
  property string errorText: ""

  // User-owned display-name mappings, persisted outside /etc/wireguard.
  property var profileAliases: ({})
  readonly property string aliasesPath:
    StandardPaths.writableLocation(StandardPaths.ConfigLocation) + "/wg-omarchy-profiles.json"

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  Component.onCompleted: statusProbe.running = true

  onOpenedChanged: if (!opened) root.passwordText = ""

  FileView {
    id: aliasesFile
    path: root.aliasesPath
    preload: true
    watchChanges: true
    printErrors: false

    onLoaded: root.loadAliases()
    onFileChanged: root.loadAliases()
  }

  Timer {
    id: poll
    interval: 5000
    repeat: true
    running: true
    onTriggered: statusProbe.running = true
  }

  // Discover WireGuard profiles from the root-owned configuration directory.
  // The sudo password is supplied over stdin and is never placed in argv.
  Process {
    id: discoveryProc
    property string secret: ""
    property var discoveredProfiles: []
    stdinEnabled: true

    command: [
      "sudo",
      "-S",
      "find",
      "/etc/wireguard",
      "-maxdepth",
      "1",
      "-type",
      "f",
      "-name",
      "*.conf",
      "-printf",
      "%f\\n"
    ]

    onStarted: {
      write(secret + "\n")
      secret = ""
    }

    onExited: function(code, status) {
      root.passwordText = ""
      root.busy = false

      if (code === 0) {
        root.profiles = discoveryProc.discoveredProfiles
        root.discoveryComplete = true
        root.errorText = ""
        root.showingPrompt = false
        discoveryProc.discoveredProfiles = []
        statusProbe.running = true
      } else {
        root.errorText = "Discovery failed"
        root.showingPrompt = true
        root.pendingOperation = "discover"

        Qt.callLater(function() {
          if (root.showingPrompt)
            pwField.forceActiveFocus()
        })
      }
    }

    stdout: StdioCollector {
      waitForEnd: true

      onStreamFinished: {
        var lines = String(text).trim().split("\n")
        var discovered = []

        for (var i = 0; i < lines.length; ++i) {
          var filename = lines[i].trim()

          if (filename.length === 0 || !filename.endsWith(".conf"))
            continue

          var iface = filename.substring(0, filename.length - 5)

          discovered.push({
            "interface": iface,
            "name": root.profileAliases[iface] || iface,
            "active": false
          })
        }

        discovered.sort(function(a, b) {
          return a.interface.localeCompare(b.interface)
        })

        discoveryProc.discoveredProfiles = discovered
      }
    }
  }

  // Refresh the active state of every discovered WireGuard profile.
  // `wg show interfaces` requires no root access and reports WireGuard only,
  // so unrelated OpenVPN/tun/tap/ppp interfaces are ignored.
  Process {
    id: statusProbe
    running: false
    command: ["wg", "show", "interfaces"]

    stdout: StdioCollector {
      waitForEnd: true

      onStreamFinished: {
        var activeInterfaces = String(text).trim().split(/\s+/)
        var updated = []

        for (var i = 0; i < root.profiles.length; ++i) {
          var profile = root.profiles[i]
          updated.push({
            "interface": profile.interface,
            "name": profile.name,
            "active": activeInterfaces.indexOf(profile.interface) !== -1
          })
        }

        root.profiles = updated
      }
    }
  }

  // Runs `sudo wg-quick <up|down> <profile>` with the password over stdin, never argv.
  Process {
    id: sudoProc
    property string secret: ""
    stdinEnabled: true
    onStarted: {
      write(secret + "\n")
      secret = ""
    }
    onExited: function(code, status) {
      root.passwordText = ""
      root.busy = false
      if (code === 0) {
        root.errorText = ""
        root.showingPrompt = false
        refreshTimer.start()
      } else {
        root.beginPrompt("toggle")
        root.errorText = "Error"
      }
    }
  }

  Timer {
    id: refreshTimer
    interval: 1500
    repeat: false
    onTriggered: statusProbe.running = true
  }

  function applyAlias() {
    var iface = root.editingProfile
    var name = root.editingName.trim()

    if (iface.length === 0)
      return

    var aliases = Object.assign({}, root.profileAliases)

    if (name.length === 0 || name === iface)
      delete aliases[iface]
    else
      aliases[iface] = name

    root.profileAliases = aliases
    root.saveAliases()

    var updated = []
    for (var i = 0; i < root.profiles.length; ++i) {
      var profile = root.profiles[i]
      updated.push({
        "interface": profile.interface,
        "name": aliases[profile.interface] || profile.interface,
        "active": profile.active
      })
    }

    root.profiles = updated
    root.editingProfile = ""
    root.editingName = ""
  }

  function saveAliases() {
    aliasesFile.atomicWrites = true
    aliasesFile.setText(JSON.stringify(root.profileAliases, null, 2) + "\n")
  }

  function loadAliases() {
    try {
      var raw = aliasesFile.text().trim()

      if (raw.length === 0) {
        root.profileAliases = ({})
        return
      }

      var parsed = JSON.parse(raw)

      if (parsed && typeof parsed === "object" && !Array.isArray(parsed))
        root.profileAliases = parsed
      else
        root.profileAliases = ({})
    } catch (e) {
      root.profileAliases = ({})
    }
  }

  function beginPrompt(operation) {
    root.errorText = ""
    root.pendingOperation = operation
    root.passwordText = ""
    root.showingPrompt = true
    Qt.callLater(function() {
      if (root.showingPrompt)
        pwField.forceActiveFocus()
    })
  }

  function beginDiscovery() {
    root.beginPrompt("discover")
  }

  function submitAction() {
    if (root.busy || sudoProc.running || discoveryProc.running)
      return

    if (root.passwordText.length === 0)
      return

    if (root.pendingOperation === "discover") {
      root.busy = true
      root.showingPrompt = false
      discoveryProc.secret = root.passwordText
      root.passwordText = ""
      discoveryProc.running = true
      return
    }

    if (root.pendingOperation !== "toggle" ||
        root.pendingProfile.length === 0 ||
        (root.pendingAction !== "up" && root.pendingAction !== "down")) {
      root.errorText = "Invalid operation"
      return
    }

    root.busy = true
    root.showingPrompt = false
    sudoProc.secret = root.passwordText
    root.passwordText = ""

    sudoProc.command = [
      "sudo",
      "-S",
      "wg-quick",
      root.pendingAction,
      root.pendingProfile
    ]

    sudoProc.running = true
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "󰌆"
    active: root.vpnOn
    dimmed: !root.vpnOn
    tooltipText: root.vpnOn ? "VPN: ON" : "VPN: OFF"
    onPressed: function(b) {
      statusProbe.running = true
      root.toggle()
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    contentWidth: panel.fittedContentWidth(Style.space(320))
    contentHeight: panel.fittedContentHeight(column.implicitHeight)

    Column {
      id: column
      anchors.fill: parent
      spacing: Style.space(14)

      Item {
        id: header
        width: parent.width
        implicitHeight: headerRow.implicitHeight

        Row {
          id: headerRow
          anchors.horizontalCenter: parent.horizontalCenter
          spacing: Style.space(12)

          Text {
            id: keyIcon
            anchors.verticalCenter: parent.verticalCenter
            text: "󰷖"
            color: root.barForeground
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.display
          }

          Text {
            id: title
            anchors.verticalCenter: parent.verticalCenter
            text: "VPN"
            color: root.barForeground
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.heading
          }
        }
      }

      Item {
        width: parent.width
        implicitHeight: statusRow.implicitHeight

        Row {
          id: statusRow
          anchors.horizontalCenter: parent.horizontalCenter
          spacing: Style.space(8)

          Text {
            text: "Status"
            color: root.barForeground
            opacity: 0.6
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.body
          }

          Text {
            text: root.vpnOn ? "ON" : "OFF"
            color: root.vpnOn ? Color.accent : root.barForeground
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.body
          }
        }
      }

      Repeater {
        model: root.profiles

        Row {
          width: parent.width
          spacing: Style.space(8)

          Button {
            width: parent.width - editButton.width - parent.spacing

            text: modelData.name + (modelData.active ? "  ON" : "  OFF")
            accent: modelData.active ? Color.accent : root.barForeground
            bordered: true

            onClicked: {
              root.pendingProfile = modelData.interface
              root.pendingAction = modelData.active ? "down" : "up"
              root.beginPrompt("toggle")
            }
          }

          Button {
            id: editButton
            text: "✎"
            bordered: true

            onClicked: {
              root.editingProfile = modelData.interface
              root.editingName = modelData.name
            }
          }
        }
      }

      Row {
        width: parent.width
        visible: root.editingProfile.length > 0
        spacing: Style.space(8)

        TextField {
          id: aliasField
          width: parent.width - saveAliasButton.width - cancelAliasButton.width - parent.spacing * 2
          placeholderText: "Friendly name"
          text: root.editingName

          onTextChanged: {
            if (visible && text !== root.editingName)
              root.editingName = text
          }

          onAccepted: root.applyAlias()
        }

        Button {
          id: saveAliasButton
          text: "Save"
          bordered: true
          horizontalPadding: Style.space(8)

          onClicked: root.applyAlias()
        }

        Button {
          id: cancelAliasButton
          text: "Cancel"
          bordered: true
          horizontalPadding: Style.space(8)

          onClicked: {
            root.editingProfile = ""
            root.editingName = ""
          }
        }
      }

      Button {
        width: parent.width

        text: root.busy
          ? "…"
          : (root.errorText !== ""
              ? root.errorText
              : (!root.discoveryComplete
                  ? "DISCOVER PROFILES"
                  : "PROFILES DISCOVERED"))

        accent: root.errorText !== "" ? Color.urgent : Color.accent
        bordered: true

        onClicked: {
          if (root.showingPrompt) {
            root.showingPrompt = false
            root.passwordText = ""
          } else if (!root.discoveryComplete) {
            root.beginDiscovery()
          }
        }
      }

      TextField {
        id: pwField
        width: parent.width
        visible: root.showingPrompt
        password: true
        placeholderText: "Sudo password"
        text: root.showingPrompt ? root.passwordText : ""
        onTextChanged: if (root.showingPrompt && text !== root.passwordText) root.passwordText = text
        onAccepted: root.submitAction()
      }
    }
  }
}
