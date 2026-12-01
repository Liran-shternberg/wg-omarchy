import QtQuick
import QtQuick.Layouts
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

Panel {
  id: root
  moduleName: "wg-omarchy"

  // ---------------------------------------------------------------- config
  // The interface name reaches a shell script, so keep it to the characters a
  // kernel interface name can hold and fall back rather than trust settings.
  readonly property string iface: {
    var value = String(root.setting("interface", "wg0")).trim()
    return /^[A-Za-z0-9_.-]+$/.test(value) && value.length > 0 ? value : "wg0"
  }
  readonly property int idleIntervalMs: {
    var value = Math.round(Number(root.setting("refreshIntervalSec", 5)) * 1000)
    return isFinite(value) && value >= 2000 ? value : 5000
  }
  readonly property bool showPublicIp: String(root.setting("showPublicIp", true)) !== "false"
  readonly property bool showSparkline: String(root.setting("showSparkline", true)) !== "false"
  readonly property bool useBits: String(root.setting("units", "bytes")).toLowerCase() === "bits"

  readonly property int sparkSamples: 60
  readonly property string fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
  readonly property color foreground: root.barForeground
  readonly property color dim: Qt.darker(root.foreground, 1.55)
  // Qt 6.12 registers a `Color` singleton in QtQuick, which shadows a bare
  // `Color.` from qs.Commons. Reach the theme palette through the alias.
  readonly property color accent: Commons.Color.accent
  readonly property color urgent: Commons.Color.urgent

  // ----------------------------------------------------------- tunnel state
  property bool vpnOn: false      // what the kernel says
  property bool ifaceUp: false    // the configured interface specifically
  property bool desiredOn: false  // what the switch shows, optimistic while sudo runs
  property bool busy: false
  property bool showingPrompt: false
  property string passwordText: ""
  property string errorText: ""

  // --------------------------------------------------------------- traffic
  property double rxBytes: 0
  property double txBytes: 0
  property string tunnelIp: ""
  property string tunnelIp6: ""
  property int tunnelMtu: 0
  property double upSince: 0
  property double downRate: 0
  property double upRate: 0
  property double lastRx: 0
  property double lastTx: 0
  property double lastSampleAt: 0
  property double lastSince: 0
  property var downHistory: []
  property var upHistory: []
  property double peakRate: 0

  // ------------------------------------------------------------- exit node
  property string publicIp: ""
  property string publicCountry: ""
  property double publicFetchedAt: 0

  // ------------------------------------------------------------------- ui
  property string copiedValue: ""
  property double clock: Date.now()

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  readonly property string uptimeText: {
    if (!root.ifaceUp || root.upSince <= 0) return "--"
    return root.formatUptime(root.clock / 1000 - root.upSince)
  }
  // PanelHero upper-cases its meta line, so the uptime lives in the status row
  // instead of turning "12m 34s" into "12M 34S".
  readonly property string heroMeta: root.vpnOn ? "Tunnel up" : "Tunnel down"
  readonly property string receivedText: root.ifaceUp ? root.formatBytes(root.rxBytes) : "--"
  readonly property string sentText: root.ifaceUp ? root.formatBytes(root.txBytes) : "--"
  readonly property string tooltipText: {
    if (!root.vpnOn) return "WireGuard: off"
    var parts = ["WireGuard: on"]
    if (root.ifaceUp) parts.push("↓ " + root.formatRate(root.downRate) + "  ↑ " + root.formatRate(root.upRate))
    var ip = root.displayIp(root.tunnelIp)
    if (ip !== "") parts.push(ip)
    return parts.join(" · ")
  }

  Component.onCompleted: probe.running = true
  onOpenedChanged: {
    root.copiedValue = ""
    if (root.opened) {
      // A fresh minute of chart samples, but keep the last sample as the rate
      // baseline so opening the panel does not flash "0 B/s" for a second.
      root.downHistory = []
      root.upHistory = []
      root.peakRate = 0
      probe.running = true
      root.maybeFetchPublicIp()
    } else {
      root.passwordText = ""
      root.showingPrompt = false
    }
  }
  onVpnOnChanged: {
    root.clock = Date.now()
    if (root.vpnOn) {
      root.publicFetchedAt = 0
      if (root.opened) root.maybeFetchPublicIp()
      return
    }
    root.downRate = 0
    root.upRate = 0
    root.downHistory = []
    root.upHistory = []
    root.peakRate = 0
    root.publicIp = ""
    root.publicCountry = ""
    root.publicFetchedAt = 0
  }

  // ---------------------------------------------------------------- probes
  // One shell pass answers everything: state, uptime, counters, addresses.
  // sysfs counters and `ip addr` are world-readable, so statistics never need
  // the sudo password the toggle does.
  readonly property string probeScript: [
    "i='" + root.iface + "'",
    "d=/sys/class/net/$i",
    "if [ ! -d \"$d\" ]; then echo up=0; echo alt=$(ls /sys/class/net | grep -Ec '^(tun|tap|wg|ppp)'); exit 0; fi",
    "echo up=1",
    "echo since=$(stat -c %Y \"$d\" 2>/dev/null || echo 0)",
    "echo rx=$(cat \"$d/statistics/rx_bytes\" 2>/dev/null || echo 0)",
    "echo tx=$(cat \"$d/statistics/tx_bytes\" 2>/dev/null || echo 0)",
    "echo mtu=$(cat \"$d/mtu\" 2>/dev/null || echo 0)",
    "ip -4 -o addr show dev \"$i\" 2>/dev/null | awk '{print \"ip=\"$4; exit}'",
    "ip -6 -o addr show dev \"$i\" scope global 2>/dev/null | awk '{print \"ip6=\"$4; exit}'"
  ].join("; ")

  Process {
    id: probe
    command: ["sh", "-c", root.probeScript]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.applyProbe(text)
    }
  }

  // 1s while the panel is open, the configured idle rate otherwise.
  Timer {
    id: poll
    interval: root.opened ? 1000 : root.idleIntervalMs
    repeat: true
    running: true
    onTriggered: if (!probe.running) probe.running = true
  }

  Timer {
    id: refreshTimer
    interval: 400
    repeat: false
    onTriggered: probe.running = true
  }

  Timer {
    id: clockTimer
    interval: 1000
    repeat: true
    running: root.vpnOn
    onTriggered: root.clock = Date.now()
  }

  Timer {
    id: copyReset
    interval: 1400
    repeat: false
    onTriggered: root.copiedValue = ""
  }

  function applyProbe(raw) {
    var values = ({})
    var lines = String(raw || "").split("\n")
    for (var i = 0; i < lines.length; i++) {
      var line = lines[i]
      var eq = line.indexOf("=")
      if (eq <= 0) continue
      values[line.slice(0, eq).trim()] = line.slice(eq + 1).trim()
    }

    var up = values.up === "1"
    var alt = parseInt(values.alt || "0", 10) || 0
    var nowMs = Date.now()

    if (!up) {
      root.ifaceUp = false
      root.vpnOn = alt > 0
      root.lastSampleAt = 0
      root.lastSince = 0
      root.lastRx = 0
      root.lastTx = 0
      root.downRate = 0
      root.upRate = 0
      root.rxBytes = 0
      root.txBytes = 0
      root.tunnelIp = ""
      root.tunnelIp6 = ""
      root.tunnelMtu = 0
      root.upSince = 0
      root.downHistory = []
      root.upHistory = []
      root.peakRate = 0
      if (!root.busy) root.desiredOn = root.vpnOn
      return
    }

    var rx = parseFloat(values.rx || "0") || 0
    var tx = parseFloat(values.tx || "0") || 0
    var since = parseFloat(values.since || "0") || 0

    root.ifaceUp = true
    root.vpnOn = true
    if (!root.busy) root.desiredOn = true
    root.rxBytes = rx
    root.txBytes = tx
    root.upSince = since
    root.tunnelIp = values.ip || ""
    root.tunnelIp6 = values.ip6 || ""
    root.tunnelMtu = parseInt(values.mtu || "0", 10) || 0

    // A new tunnel means the counters restarted; do not report the drop as
    // negative traffic, just re-baseline.
    if (root.lastSampleAt > 0 && since === root.lastSince) {
      var dt = (nowMs - root.lastSampleAt) / 1000
      if (dt > 0.2) {
        root.downRate = Math.max(0, (rx - root.lastRx) / dt)
        root.upRate = Math.max(0, (tx - root.lastTx) / dt)
      }
    } else {
      root.downRate = 0
      root.upRate = 0
      root.downHistory = []
      root.upHistory = []
      root.peakRate = 0
    }
    root.lastSince = since
    root.lastRx = rx
    root.lastTx = tx
    root.lastSampleAt = nowMs

    if (root.opened && root.showSparkline) root.pushSample(root.downRate, root.upRate)
  }

  function pushSample(down, up) {
    var d = root.downHistory.slice()
    var u = root.upHistory.slice()
    d.push(Math.max(0, down))
    u.push(Math.max(0, up))
    while (d.length > root.sparkSamples) {
      d.shift()
      u.shift()
    }
    var peak = 0
    for (var i = 0; i < d.length; i++) {
      if (d[i] > peak) peak = d[i]
      if (u[i] > peak) peak = u[i]
    }
    root.downHistory = d
    root.upHistory = u
    root.peakRate = peak
  }

  // ------------------------------------------------------------ public exit
  Process {
    id: publicIpProc
    command: ["curl", "-sS", "--max-time", "4", "https://ipinfo.io/json"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.applyPublicIp(text)
    }
  }

  function maybeFetchPublicIp() {
    if (!root.showPublicIp || !root.vpnOn || publicIpProc.running) return
    if (Date.now() - root.publicFetchedAt < 60000) return
    root.publicFetchedAt = Date.now()
    publicIpProc.running = true
  }

  function applyPublicIp(raw) {
    try {
      var data = JSON.parse(String(raw || ""))
      root.publicIp = String(data.ip || "")
      root.publicCountry = String(data.country || "").toUpperCase()
    } catch (e) {
      // No route out or the service is down: keep the previous answer.
    }
  }

  // ------------------------------------------------------------------ sudo
  // Runs `sudo wg-quick <up|down> <iface>` with the password over stdin,
  // never argv.
  Process {
    id: sudoProc
    property string secret: ""
    stdinEnabled: true
    onStarted: {
      write(secret + "\n")
      secret = ""
    }
    // Read in onExited: the collector has drained by then, and its text is
    // replaced on the next run.
    stderr: StdioCollector { id: sudoStderr; waitForEnd: true }
    onExited: function(code, status) {
      var failure = String(sudoStderr.text || "")
      root.passwordText = ""
      root.busy = false
      if (code === 0) {
        root.errorText = ""
        root.showingPrompt = false
      } else {
        root.desiredOn = root.vpnOn
        root.errorText = root.describeFailure(failure)
        root.showingPrompt = true
        Qt.callLater(function() { if (root.showingPrompt) pwField.forceActiveFocus() })
      }
      refreshTimer.start()
    }
  }

  function describeFailure(raw) {
    var text = String(raw || "").trim()
    if (/sorry, try again|no password was provided|incorrect password/i.test(text)) return "Wrong password"
    if (/already exists/i.test(text)) return root.iface + " is already up"
    if (/not be found|No such file|does not exist|is not a valid/i.test(text)) return "Missing /etc/wireguard/" + root.iface + ".conf"
    var lines = text.split("\n")
    for (var i = lines.length - 1; i >= 0; i--) {
      var line = lines[i].trim()
      if (line === "") continue
      return line.length > 120 ? line.slice(0, 117) + "…" : line
    }
    return "Command failed"
  }

  function beginPrompt() {
    root.showingPrompt = true
    Qt.callLater(function() { if (root.showingPrompt) pwField.forceActiveFocus() })
  }

  function cancelPrompt() {
    root.showingPrompt = false
    root.passwordText = ""
    root.errorText = ""
    root.desiredOn = root.vpnOn
  }

  function requestToggle() {
    if (root.busy) return
    root.errorText = ""
    if (root.showingPrompt) {
      root.cancelPrompt()
      return
    }
    root.beginPrompt()
  }

  function submitAction() {
    if (root.busy || sudoProc.running) return
    if (root.passwordText.length === 0) return
    var action = root.vpnOn ? "down" : "up"
    root.desiredOn = !root.vpnOn
    root.busy = true
    root.errorText = ""
    root.showingPrompt = false
    sudoProc.secret = root.passwordText
    root.passwordText = ""
    // sh reads the one line, printf closes the pipe, so sudo gets EOF and
    // exits on a wrong password.
    sudoProc.command = ["sh", "-c", "read -r p && printf '%s\\n' \"$p\" | sudo -S wg-quick " + action + " " + root.iface]
    sudoProc.running = true
  }

  // ------------------------------------------------------------- formatting
  function trimNumber(value) {
    return value < 10 ? value.toFixed(1) : value.toFixed(0)
  }

  function formatBytes(bytes) {
    var value = Math.max(0, Number(bytes) || 0)
    var units = ["B", "KB", "MB", "GB", "TB"]
    var index = 0
    while (value >= 1024 && index < units.length - 1) {
      value /= 1024
      index++
    }
    return (index === 0 ? Math.round(value) : root.trimNumber(value)) + " " + units[index]
  }

  function formatRate(bytesPerSec) {
    var value = Math.max(0, Number(bytesPerSec) || 0)
    var units = root.useBits ? ["b/s", "Kb/s", "Mb/s", "Gb/s"] : ["B/s", "KB/s", "MB/s", "GB/s"]
    if (root.useBits) value *= 8
    var index = 0
    while (value >= 1024 && index < units.length - 1) {
      value /= 1024
      index++
    }
    if (value < 0.05) return "0 " + units[0]
    return root.trimNumber(value) + " " + units[index]
  }

  function formatUptime(seconds) {
    var total = Math.max(0, Math.floor(Number(seconds) || 0))
    if (total < 60) return total + "s"
    var minutes = Math.floor(total / 60)
    if (minutes < 60) return minutes + "m " + (total % 60) + "s"
    var hours = Math.floor(minutes / 60)
    if (hours < 24) return hours + "h " + (minutes % 60) + "m"
    return Math.floor(hours / 24) + "d " + (hours % 24) + "h"
  }

  function displayIp(value) {
    var text = String(value || "")
    var slash = text.indexOf("/")
    return slash > 0 ? text.slice(0, slash) : text
  }

  function copyValue(value) {
    var text = String(value || "").trim()
    if (text === "" || text === "--") return
    Util.execDetached("printf %s " + Util.shellQuote(text) + " | wl-copy")
    root.copiedValue = text
    copyReset.restart()
  }

  // ------------------------------------------------------------------- bar
  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "󰌆"
    active: root.vpnOn
    dimmed: !root.vpnOn
    tooltipText: root.tooltipText
    onPressed: function(b) {
      if (b === Qt.MiddleButton && root.ifaceUp) {
        root.copyValue(root.displayIp(root.tunnelIp))
        return
      }
      probe.running = true
      root.toggle()
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    contentWidth: panel.fittedContentWidth(Style.space(400))
    contentHeight: panel.fittedContentHeight(column.implicitHeight)

    Column {
      id: column
      anchors.fill: parent
      spacing: Style.space(14)

      PanelHero {
        id: hero
        width: parent.width
        title: "WireGuard"
        detail: root.iface
        meta: root.heroMeta
        foreground: root.foreground
        fontFamily: root.fontFamily
        iconOpacity: root.vpnOn ? 1.0 : 0.55
        iconComponent: Component {
          Text {
            text: "󰌆"
            color: root.vpnOn ? root.accent : root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.display
          }
        }
        trailingControl: Component {
          ToggleSwitch {
            checked: root.desiredOn
            busy: root.busy
            foreground: root.foreground
            accent: root.accent
            onToggled: root.requestToggle()
          }
        }
      }

      RowLayout {
        visible: root.vpnOn
        width: parent.width
        spacing: Style.space(7)

        Rectangle {
          Layout.alignment: Qt.AlignVCenter
          Layout.preferredWidth: Style.space(7)
          Layout.preferredHeight: Style.space(7)
          radius: height / 2
          color: root.accent

          SequentialAnimation on opacity {
            running: root.vpnOn && !Style.reduceMotion
            loops: Animation.Infinite
            NumberAnimation { to: 0.35; duration: Style.duration(1400); easing.type: Easing.InOutQuad }
            NumberAnimation { to: 1.0; duration: Style.duration(1400); easing.type: Easing.InOutQuad }
          }
        }

        Text {
          text: "Connected"
          textFormat: Text.PlainText
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
        }

        Item { Layout.fillWidth: true }

        Text {
          visible: root.uptimeText !== "--"
          text: root.uptimeText
          textFormat: Text.PlainText
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
        }
      }

      Text {
        visible: root.errorText !== ""
        width: parent.width
        text: root.errorText
        textFormat: Text.PlainText
        color: root.urgent
        font.family: root.fontFamily
        font.pixelSize: Style.font.bodySmall
        wrapMode: Text.WordWrap
      }

      // ---------------------------------------------------------- traffic
      PanelSeparator {
        visible: root.ifaceUp
        foreground: root.foreground
      }

      Column {
        visible: root.ifaceUp
        width: parent.width
        spacing: Style.space(10)

        Item {
          width: parent.width
          implicitHeight: Math.max(trafficHeader.implicitHeight, peakText.implicitHeight)

          PanelSectionHeader {
            id: trafficHeader
            text: "Traffic"
            foreground: root.foreground
            fontFamily: root.fontFamily
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
          }

          Text {
            id: peakText
            visible: root.showSparkline && root.peakRate > 0
            text: "peak " + root.formatRate(root.peakRate)
            textFormat: Text.PlainText
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            color: root.dim
            opacity: 0.7
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }
        }

        Row {
          width: parent.width
          spacing: Style.space(12)

          Column {
            width: (parent.width - parent.spacing) / 2
            spacing: Style.space(1)

            Row {
              spacing: Style.space(6)

              Text {
                text: "↓"
                color: root.accent
                font.family: root.fontFamily
                font.pixelSize: Style.font.heading
                font.bold: true
              }

              Text {
                text: root.formatRate(root.downRate)
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.heading
                font.bold: true
              }
            }

            Text {
              text: "received " + root.receivedText
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
            }
          }

          Column {
            width: (parent.width - parent.spacing) / 2
            spacing: Style.space(1)

            Row {
              spacing: Style.space(6)

              Text {
                text: "↑"
                color: root.urgent
                font.family: root.fontFamily
                font.pixelSize: Style.font.heading
                font.bold: true
              }

              Text {
                text: root.formatRate(root.upRate)
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.heading
                font.bold: true
              }
            }

            Text {
              text: "sent " + root.sentText
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
            }
          }
        }

        BorderSurface {
          id: chartCard
          width: parent.width
          visible: root.showSparkline
          implicitHeight: Style.space(84)
          color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.04)
          borderSpec: Border.controlSpec("normal", root.foreground, root.accent)
          radius: Style.cornerRadius

          Canvas {
            id: chart
            anchors.fill: parent
            anchors.margins: Style.space(8)
            renderStrategy: Canvas.Cooperative

            property var downData: root.downHistory
            property var upData: root.upHistory
            property real peak: root.peakRate

            onDownDataChanged: requestPaint()
            onUpDataChanged: requestPaint()
            onPeakChanged: requestPaint()
            onWidthChanged: requestPaint()
            onHeightChanged: requestPaint()

            function points(data) {
              var n = data.length
              if (n === 0) return []
              var stepX = width / Math.max(1, root.sparkSamples - 1)
              var startX = width - (n - 1) * stepX
              var list = []
              for (var i = 0; i < n; i++) {
                var scale = Math.max(1, peak)
                var value = Math.max(0, Math.min(scale, data[i]))
                list.push({ x: startX + i * stepX, y: height - (value / scale) * height })
              }
              return list
            }

            function tint(color, alpha) {
              return Qt.rgba(color.r, color.g, color.b, alpha)
            }

            function stroke(points, color, widthPx) {
              if (points.length < 2) return
              var ctx = getContext("2d")
              ctx.beginPath()
              ctx.moveTo(points[0].x, points[0].y)
              for (var i = 1; i < points.length; i++) ctx.lineTo(points[i].x, points[i].y)
              ctx.strokeStyle = color
              ctx.lineWidth = widthPx
              ctx.lineJoin = "round"
              ctx.lineCap = "round"
              ctx.stroke()
            }

            function fill(points, color) {
              if (points.length < 2) return
              var ctx = getContext("2d")
              var grad = ctx.createLinearGradient(0, 0, 0, height)
              grad.addColorStop(0, tint(color, 0.32))
              grad.addColorStop(1, tint(color, 0))
              ctx.beginPath()
              ctx.moveTo(points[0].x, height)
              for (var i = 0; i < points.length; i++) ctx.lineTo(points[i].x, points[i].y)
              ctx.lineTo(points[points.length - 1].x, height)
              ctx.closePath()
              ctx.fillStyle = grad
              ctx.fill()
            }

            onPaint: {
              var ctx = getContext("2d")
              ctx.reset()
              if (width <= 0 || height <= 0) return
              ctx.clearRect(0, 0, width, height)
              ctx.strokeStyle = tint(root.foreground, 0.08)
              ctx.lineWidth = 1
              for (var g = 1; g <= 2; g++) {
                var y = Math.round(height * g / 3) + 0.5
                ctx.beginPath()
                ctx.moveTo(0, y)
                ctx.lineTo(width, y)
                ctx.stroke()
              }
              var down = points(downData)
              var up = points(upData)
              fill(down, root.accent)
              stroke(up, tint(root.urgent, 0.65), 1.2)
              stroke(down, tint(root.accent, 0.95), 1.6)
            }
          }

          Text {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            visible: root.downHistory.length < 2
            text: "Collecting samples…"
            horizontalAlignment: Text.AlignHCenter
            color: root.dim
            opacity: 0.7
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
          }
        }
      }

      // ----------------------------------------------------------- tunnel
      PanelSeparator {
        visible: root.ifaceUp
        foreground: root.foreground
      }

      Column {
        visible: root.ifaceUp
        width: parent.width
        spacing: Style.space(8)

        PanelSectionHeader {
          text: "Tunnel"
          foreground: root.foreground
          fontFamily: root.fontFamily
        }

        Row {
          width: parent.width
          spacing: Style.space(12)

          InfoCell {
            label: "Address"
            width: root.showPublicIp ? (parent.width - parent.spacing) / 2 : parent.width
            value: root.displayIp(root.tunnelIp) !== "" ? root.displayIp(root.tunnelIp) : "--"
            copyText: root.displayIp(root.tunnelIp)
          }

          InfoCell {
            visible: root.showPublicIp
            label: "Exit IP"
            width: (parent.width - parent.spacing) / 2
            value: root.publicIp !== ""
              ? (root.publicCountry !== "" ? root.publicIp + "  " + root.publicCountry : root.publicIp)
              : "--"
            copyText: root.publicIp
          }
        }

        Row {
          width: parent.width
          spacing: Style.space(12)

          InfoCell {
            label: "Interface"
            width: (parent.width - parent.spacing) / 2
            value: root.iface
          }

          InfoCell {
            label: "MTU"
            width: (parent.width - parent.spacing) / 2
            value: root.tunnelMtu > 0 ? String(root.tunnelMtu) : "--"
          }
        }

        Text {
          visible: root.tunnelIp6 !== ""
          width: parent.width
          text: "IPv6  " + root.displayIp(root.tunnelIp6)
          textFormat: Text.PlainText
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
          elide: Text.ElideMiddle
        }
      }

      // ----------------------------------------------------------- action
      Button {
        width: parent.width
        text: root.busy ? "…" : (root.showingPrompt ? "Cancel" : (root.vpnOn ? "Disconnect" : "Connect"))
        accent: root.vpnOn ? root.urgent : root.accent
        bordered: true
        onClicked: {
          if (root.busy) return
          if (root.showingPrompt) root.cancelPrompt()
          else root.requestToggle()
        }
      }

      Column {
        visible: root.showingPrompt
        width: parent.width
        spacing: Style.space(6)

        TextField {
          id: pwField
          width: parent.width
          password: true
          foreground: root.foreground
          placeholderText: "Sudo password"
          text: root.showingPrompt ? root.passwordText : ""
          onTextChanged: if (root.showingPrompt && text !== root.passwordText) root.passwordText = text
          onAccepted: root.submitAction()
        }

        Text {
          width: parent.width
          text: "Passed to wg-quick over stdin, never stored."
          textFormat: Text.PlainText
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
        }
      }
    }
  }

  // Two-column tunnel detail: a label above a value, with the value clickable
  // to copy. `copyText` is separate from `value` so a cell can show more than
  // it copies (the exit IP carries a country tag).
  component InfoCell: Column {
    id: cell
    property string label: ""
    property string value: "--"
    property string copyText: ""
    readonly property bool copyable: cell.copyText !== ""
    readonly property bool copied: root.copiedValue !== "" && root.copiedValue === cell.copyText
    readonly property bool hot: copyArea.containsMouse && cell.copyable

    spacing: Style.space(2)

    Text {
      text: cell.label
      textFormat: Text.PlainText
      color: root.dim
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
      font.bold: true
      font.letterSpacing: 0.6
    }

    Item {
      width: parent.width
      implicitHeight: valueText.implicitHeight

      Text {
        id: valueText
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        text: cell.copied ? "Copied ✓" : cell.value
        textFormat: Text.PlainText
        color: cell.copied ? root.accent : (cell.hot ? root.accent : root.foreground)
        font.family: root.fontFamily
        font.pixelSize: Style.font.body
        elide: Text.ElideRight
      }

      MouseArea {
        id: copyArea
        anchors.fill: parent
        enabled: cell.copyable
        hoverEnabled: true
        cursorShape: cell.copyable ? Qt.PointingHandCursor : Qt.ArrowCursor
        onClicked: root.copyValue(cell.copyText)
      }
    }
  }
}
