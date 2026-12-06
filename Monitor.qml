import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import QtQuick
import qs.Commons
import qs.Commons as Commons

// Live system resources in btop's style, in the desktop's bottom-right
// corner: on the layer above the wallpaper and below every window, taking no
// clicks. Colors follow the current theme, so it changes with `omarchy theme set`.
Item {
  id: root

  property var shell: null
  property bool suspended: false

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  readonly property int columns: 44
  readonly property int graphRows: 3
  readonly property int sampleMs: 2000
  readonly property string ramp: " .:-=+*#%@"
  readonly property string block: "■"

  readonly property real charWidth: metrics.advanceWidth
  readonly property real charHeight: metrics.height
  readonly property real boxWidth: Math.ceil(columns * charWidth + 2 * boxPadding)
  readonly property real boxPadding: 10

  TextMetrics {
    id: metrics
    font.family: Style.font.family
    font.pixelSize: Style.font.body + 1
    text: "M"
  }

  // ---- state ----------------------------------------------------------------

  property real cpu: 0
  property var cores: []
  // Hybrid CPUs grouped by kind: [{ key, cpus: [thread indexes], cores }].
  property var coreGroups: []
  property var cpuHistory: []
  property real ghz: 0
  property string load: ""
  property real temp: -1
  property real memUsed: 0
  property real memTotal: 0
  property real swapUsed: 0
  property real swapTotal: 0
  property real diskUsed: 0
  property real diskTotal: 0
  property string iface: ""
  property string address: ""
  property real rxRate: 0
  property real txRate: 0
  property real rxTotal: 0
  property real txTotal: 0
  property real uptime: 0
  property int battery: -1
  property string batteryStatus: ""
  property string tempPath: ""
  property string batteryPath: ""

  property var prevCpu: []
  property var prevNet: null

  // ---- sampling -------------------------------------------------------------

  Timer {
    interval: root.sampleMs
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: {
      statFile.reload()
      memFile.reload()
      netFile.reload()
      uptimeFile.reload()
      loadFile.reload()
      cpuinfoFile.reload()
      if (root.tempPath) tempFile.reload()
      if (root.batteryPath) {
        capacityFile.reload()
        statusFile.reload()
      }
    }
  }

  Timer {
    interval: 30000
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: {
      if (!dfProc.running) dfProc.running = true
      if (!routeProc.running) routeProc.running = true
    }
  }

  FileView { id: statFile; path: "/proc/stat"; printErrors: false; onLoaded: root.parseStat(text()) }
  FileView { id: memFile; path: "/proc/meminfo"; printErrors: false; onLoaded: root.parseMem(text()) }
  FileView { id: netFile; path: "/proc/net/dev"; printErrors: false; onLoaded: root.parseNet(text()) }
  FileView { id: uptimeFile; path: "/proc/uptime"; printErrors: false; onLoaded: root.uptime = parseFloat(text()) || 0 }
  FileView { id: cpuinfoFile; path: "/proc/cpuinfo"; printErrors: false; onLoaded: root.parseCpuinfo(text()) }
  FileView {
    id: loadFile
    path: "/proc/loadavg"
    printErrors: false
    onLoaded: root.load = text().trim().split(/\s+/).slice(0, 3).map(function(v) {
      return Commons.I18n.formatNumber(parseFloat(v) || 0, 2)
    }).join("  ")
  }
  FileView {
    id: tempFile
    path: root.tempPath
    printErrors: false
    onLoaded: {
      var milli = parseInt(text(), 10)
      root.temp = isNaN(milli) ? -1 : milli / 1000
    }
  }
  FileView {
    id: capacityFile
    path: root.batteryPath ? root.batteryPath + "/capacity" : ""
    printErrors: false
    onLoaded: {
      var value = parseInt(text(), 10)
      root.battery = isNaN(value) ? -1 : Math.max(0, Math.min(100, value))
    }
  }
  FileView {
    id: statusFile
    path: root.batteryPath ? root.batteryPath + "/status" : ""
    printErrors: false
    onLoaded: root.batteryStatus = text().trim().slice(0, 16)
  }

  // The CPU package sensor (falling back to the first thermal zone) and the
  // first battery, found once.
  Process {
    running: true
    command: ["sh", "-c",
      "t=; for h in /sys/class/hwmon/hwmon*; do case $(cat $h/name 2>/dev/null) in " +
      "coretemp|k10temp|zenpower|cpu_thermal) t=$h/temp1_input; break;; esac; done; " +
      "echo ${t:-/sys/class/thermal/thermal_zone0/temp}; " +
      "for b in /sys/class/power_supply/BAT*; do [ -d $b ] && echo $b && break; done"]
    stdout: StdioCollector {
      onStreamFinished: {
        var lines = this.text.trim().split("\n")
        for (var line of lines) {
          if (line.indexOf("/power_supply/") !== -1) root.batteryPath = line
          else if (line && !root.tempPath) root.tempPath = line
        }
      }
    }
  }

  // Thread layout, read once: the kernel's P-core and E-core lists, and each
  // thread's top frequency and sibling list. Low-power E-cores are the E-cores
  // with the lowest top frequency.
  Process {
    running: true
    command: ["sh", "-c",
      "echo core $(cat /sys/devices/cpu_core/cpus 2>/dev/null); " +
      "echo atom $(cat /sys/devices/cpu_atom/cpus 2>/dev/null); " +
      "for c in /sys/devices/system/cpu/cpu[0-9]*; do " +
      "echo cpu ${c##*/cpu} $(cat $c/cpufreq/cpuinfo_max_freq 2>/dev/null || echo 0) " +
      "$(cat $c/topology/thread_siblings_list 2>/dev/null); done"]
    stdout: StdioCollector { onStreamFinished: root.parseTopology(this.text) }
  }

  Process {
    id: dfProc
    command: ["df", "-B1", "--output=size,used", "/"]
    stdout: StdioCollector { onStreamFinished: root.parseDf(this.text) }
  }

  // The interface that carries the default route.
  Process {
    id: routeProc
    command: ["ip", "route", "get", "1.1.1.1"]
    stdout: StdioCollector {
      onStreamFinished: {
        var source = this.text.match(/\bsrc\s+([0-9a-fA-F.:]+)/)
        root.address = source ? source[1].slice(0, 39) : ""
        var match = this.text.match(/\bdev\s+(\S+)/)
        var next = match ? match[1].slice(0, 15) : ""
        if (next !== root.iface) {
          root.iface = next
          root.prevNet = null
        }
      }
    }
  }

  function parseStat(raw) {
    var nextCores = []
    var nextPrev = []
    var lines = raw.split("\n")
    for (var i = 0; i < lines.length; i++) {
      var line = lines[i]
      if (line.indexOf("cpu") !== 0) break
      var fields = line.trim().split(/\s+/).slice(1, 9).map(Number)
      var idle = fields[3] + fields[4]
      var total = fields.reduce(function(a, b) { return a + b }, 0)
      var before = prevCpu[i]
      var usage = before && total > before.total
        ? Math.max(0, Math.min(1, 1 - (idle - before.idle) / (total - before.total))) : 0
      nextPrev.push({ idle: idle, total: total })
      if (i === 0) {
        if (before) {
          cpu = usage
          var history = cpuHistory.slice(-(columns - 6))
          history.push(usage)
          cpuHistory = history
        }
      } else {
        nextCores.push(usage)
      }
    }
    prevCpu = nextPrev
    cores = nextCores
  }

  function expandRange(list) {
    var out = []
    for (var part of String(list || "").trim().split(",")) {
      if (!part) continue
      var ends = part.split("-").map(Number)
      for (var n = ends[0]; n <= (ends.length > 1 ? ends[1] : ends[0]); n++) out.push(n)
    }
    return out
  }

  function parseTopology(raw) {
    var performance = [], efficient = [], freq = {}, siblings = {}, all = []
    for (var line of raw.split("\n")) {
      var parts = line.trim().split(/\s+/)
      if (parts[0] === "core") performance = expandRange(parts[1])
      else if (parts[0] === "atom") efficient = expandRange(parts[1])
      else if (parts[0] === "cpu") {
        var id = Number(parts[1])
        all.push(id)
        freq[id] = Number(parts[2]) || 0
        siblings[id] = parts[3] || String(id)
      }
    }
    all.sort(function(a, b) { return a - b })

    function group(key, cpus) {
      var physical = {}
      for (var c of cpus) physical[siblings[c]] = true
      return { key: key, cpus: cpus, cores: Object.keys(physical).length }
    }

    if (!performance.length || !efficient.length) {
      coreGroups = [group("allCores", all)]
      return
    }
    var lowest = Math.min.apply(null, efficient.map(function(c) { return freq[c] }))
    var highest = Math.max.apply(null, efficient.map(function(c) { return freq[c] }))
    var lowPower = lowest < highest ? efficient.filter(function(c) { return freq[c] === lowest }) : []
    var regular = efficient.filter(function(c) { return lowPower.indexOf(c) === -1 })
    var groups = [group("pCores", performance), group("eCores", regular)]
    if (lowPower.length) groups.push(group("lpCores", lowPower))
    coreGroups = groups
  }

  function groupUsage(cpus) {
    if (!cpus || !cpus.length) return 0
    var sum = 0
    for (var c of cpus) sum += cores[c] || 0
    return sum / cpus.length
  }

  function parseCpuinfo(raw) {
    var sum = 0, count = 0
    var re = /^cpu MHz\s*:\s*([\d.]+)/gm
    var match
    while ((match = re.exec(raw)) !== null) {
      sum += parseFloat(match[1])
      count++
    }
    ghz = count ? sum / count / 1000 : 0
  }

  function parseMem(raw) {
    var values = {}
    for (var line of raw.split("\n")) {
      var parts = line.split(/\s+/)
      values[parts[0]] = Number(parts[1]) * 1024
    }
    memTotal = values["MemTotal:"] || 0
    memUsed = Math.max(0, memTotal - (values["MemAvailable:"] || 0))
    swapTotal = values["SwapTotal:"] || 0
    swapUsed = Math.max(0, swapTotal - (values["SwapFree:"] || 0))
  }

  function parseNet(raw) {
    var rx = 0, tx = 0
    for (var line of raw.split("\n").slice(2)) {
      var colon = line.indexOf(":")
      if (colon < 0) continue
      var name = line.slice(0, colon).trim()
      if (name === "lo" || (iface && name !== iface)) continue
      var values = line.slice(colon + 1).trim().split(/\s+/).map(Number)
      rx += values[0] || 0
      tx += values[8] || 0
    }
    var now = Date.now()
    if (prevNet && now > prevNet.time) {
      var seconds = (now - prevNet.time) / 1000
      rxRate = Math.max(0, (rx - prevNet.rx) / seconds)
      txRate = Math.max(0, (tx - prevNet.tx) / seconds)
    }
    rxTotal = rx
    txTotal = tx
    prevNet = { rx: rx, tx: tx, time: now }
  }

  function parseDf(raw) {
    var lines = raw.trim().split("\n")
    if (lines.length < 2) return
    var values = lines[1].trim().split(/\s+/).map(Number)
    diskTotal = values[0] || 0
    diskUsed = values[1] || 0
  }

  // ---- formatting -----------------------------------------------------------

  function bytes(value) {
    var units = ["B", "K", "M", "G", "T"]
    var i = 0
    while (value >= 1024 && i < units.length - 1) {
      value /= 1024
      i++
    }
    return Commons.I18n.formatNumber(value, i === 0 ? 0 : 1) + units[i]
  }

  function percent(fraction) {
    return Commons.I18n.formatNumber(Math.round(Math.max(0, Math.min(1, fraction)) * 100), 0) + "%"
  }

  function duration(seconds) {
    var d = Math.floor(seconds / 86400)
    var h = Math.floor(seconds % 86400 / 3600)
    var m = Math.floor(seconds % 3600 / 60)
    var hm = String(h).padStart(2, "0") + ":" + String(m).padStart(2, "0")
    return d > 0 ? d + "d " + hm : hm
  }

  // Vertical block bars of the CPU history, newest on the right, on a fixed
  // 0-100% scale: each row is a third of the range, filled in eighths.
  function graph(history, rows, width) {
    var blocks = " ▁▂▃▄▅▆▇█"
    var padded = []
    for (var p = 0; p < width - history.length; p++) padded.push(0)
    padded = padded.concat(history.slice(-width))
    var lines = []
    for (var r = rows - 1; r >= 0; r--) {
      var line = ""
      for (var v of padded) {
        var eighths = Math.round(Math.max(0, Math.min(1, v * rows - r)) * 8)
        // Any load at all shows as the lowest block on the bottom row.
        if (r === 0 && eighths === 0 && v >= 0.005) eighths = 1
        line += blocks.charAt(eighths)
      }
      lines.push(line)
    }
    return lines.join("\n")
  }

  // ---- drawing --------------------------------------------------------------

  component Ascii: Text {
    textFormat: Text.PlainText
    font.family: Style.font.family
    font.pixelSize: Style.font.body + 1
    // Keep "==" and "->" as plain characters instead of font ligatures.
    font.features: { "liga": 0, "calt": 0 }
    color: Color.foreground
  }

  // A bar of blocks, shaded by position like btop: accent, then the warning
  // color past 70%, then urgent past 85%.
  component Bar: Row {
    property real fraction: 0
    property int cells: 10
    readonly property int filled: Math.round(Math.max(0, Math.min(1, fraction)) * cells)
    readonly property int warnAt: Math.floor(cells * 0.7)
    readonly property int urgentAt: Math.floor(cells * 0.85)

    Ascii { text: root.block.repeat(Math.min(parent.filled, parent.warnAt)); color: Color.accent }
    Ascii { text: root.block.repeat(Math.max(0, Math.min(parent.filled, parent.urgentAt) - parent.warnAt)); color: Color.warning }
    Ascii { text: root.block.repeat(Math.max(0, parent.filled - parent.urgentAt)); color: Color.urgent }
    Ascii { text: root.block.repeat(parent.cells - parent.filled); color: Color.muted; opacity: 0.35 }
  }

  // A label, a bar and a right-aligned value on one line.
  component Meter: Row {
    property string label: ""
    property real fraction: 0
    property string value: ""
    property int labelWidth: 6
    property int valueWidth: 15

    Ascii { text: parent.label.padEnd(parent.labelWidth); color: Color.muted }
    Bar { fraction: parent.fraction; cells: root.columns - parent.labelWidth - parent.valueWidth }
    Ascii { text: parent.value.padStart(parent.valueWidth) }
  }

  // A rounded panel with its title set into the top border, as btop draws them.
  component Box: Item {
    id: box
    property string title: ""
    property string detail: ""
    default property alias content: inner.data

    width: root.boxWidth
    implicitHeight: inner.implicitHeight + root.charHeight + root.boxPadding

    Rectangle {
      anchors.fill: parent
      anchors.topMargin: root.charHeight / 2
      radius: 6
      color: Qt.rgba(Color.background.r, Color.background.g, Color.background.b, 0.86)
      border.width: 1
      border.color: Qt.rgba(Color.accent.r, Color.accent.g, Color.accent.b, 0.6)
    }

    Rectangle {
      x: 12
      width: titleText.implicitWidth + 12
      height: root.charHeight
      color: Color.background
      Ascii {
        id: titleText
        anchors.centerIn: parent
        text: box.title
        color: Color.accent
        font.bold: true
      }
    }

    Rectangle {
      anchors.right: parent.right
      anchors.rightMargin: 12
      visible: box.detail !== ""
      width: detailText.implicitWidth + 12
      height: root.charHeight
      color: Color.background
      Ascii {
        id: detailText
        anchors.centerIn: parent
        text: box.detail
        color: Color.muted
      }
    }

    Column {
      id: inner
      x: root.boxPadding
      y: root.charHeight + 2
      width: root.columns * root.charWidth
      spacing: 1
    }
  }

  Variants {
    model: Quickshell.screens

    PanelWindow {
      required property var modelData

      screen: modelData
      color: "transparent"
      anchors { bottom: true; right: true }
      margins { bottom: 24; right: 24 }
      // Rounded up, so a fractional font height never clips the last border.
      implicitWidth: Math.ceil(stack.implicitWidth) + 2
      implicitHeight: Math.ceil(stack.implicitHeight) + 2
      exclusionMode: ExclusionMode.Ignore
      WlrLayershell.namespace: "omarchy-ascii-monitor"
      WlrLayershell.layer: WlrLayer.Bottom
      WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
      // Clicks go through to the desktop.
      mask: Region {}

      Column {
        id: stack
        spacing: 6

        Box {
          title: strings.t("cpu")
          detail: {
            var parts = []
            if (root.battery >= 0)
              parts.push((root.batteryStatus === "Charging" ? "▲ " : root.batteryStatus === "Discharging" ? "▼ " : "")
                + strings.t("battery").arg(Commons.I18n.formatNumber(root.battery, 0)))
            if (root.ghz > 0) parts.push(Commons.I18n.formatNumber(root.ghz, 1) + " GHz")
            return parts.join("  ")
          }

          Row {
            Ascii { text: strings.t("total").padEnd(5); color: Color.muted }
            Bar { fraction: root.cpu; cells: root.columns - 5 - 12 }
            Ascii { text: root.percent(root.cpu).padStart(5) }
            Ascii {
              text: (root.temp < 0 ? "--" : Commons.I18n.formatNumber(Math.round(root.temp), 0) + "°C").padStart(7)
              color: root.temp >= 85 ? Color.urgent : root.temp >= 70 ? Color.warning : Color.foreground
            }
          }

          Row {
            Ascii {
              id: plot
              text: root.graph(root.cpuHistory, root.graphRows, root.columns - 5)
              color: Color.accent
              lineHeight: 1
            }
            // The scale beside the bars.
            Ascii {
              text: ["100%", "", " 0%"].map(function(s) { return s.padStart(5) }).join("\n")
              color: Color.muted
              opacity: 0.6
              lineHeight: 1
              height: plot.height
              verticalAlignment: Text.AlignTop
            }
          }

          Repeater {
            model: root.coreGroups

            Row {
              required property var modelData
              readonly property real usage: root.groupUsage(modelData.cpus)

              Ascii { text: strings.t(modelData.key).padEnd(11); color: Color.muted }
              Ascii { text: String(modelData.cores).padStart(2) + "c "; color: Color.muted; opacity: 0.7 }
              Bar { fraction: parent.usage; cells: root.columns - 11 - 4 - 5 }
              Ascii { text: root.percent(parent.usage).padStart(5) }
            }
          }

          Row {
            Ascii { text: strings.t("load").padEnd(10); color: Color.muted }
            Ascii { text: root.load }
          }
        }

        Box {
          title: strings.t("mem")
          detail: strings.t("uptime").arg(root.duration(root.uptime))

          Meter {
            label: strings.t("ram")
            fraction: root.memTotal > 0 ? root.memUsed / root.memTotal : 0
            value: root.bytes(root.memUsed) + "/" + root.bytes(root.memTotal)
          }
          Meter {
            visible: root.swapTotal > 0
            label: strings.t("swap")
            fraction: root.swapTotal > 0 ? root.swapUsed / root.swapTotal : 0
            value: root.bytes(root.swapUsed) + "/" + root.bytes(root.swapTotal)
          }
          Meter {
            label: strings.t("disk")
            fraction: root.diskTotal > 0 ? root.diskUsed / root.diskTotal : 0
            value: root.bytes(root.diskUsed) + "/" + root.bytes(root.diskTotal)
          }
        }

        Box {
          title: strings.t("net")
          detail: [root.iface, root.address].filter(function(part) { return part }).join("  ")

          Row {
            Ascii { text: "▼ "; color: Color.accent }
            Ascii { text: strings.t("down").padEnd(8); color: Color.muted }
            Ascii { text: (root.bytes(root.rxRate) + "/s").padStart(10) }
            Ascii { text: "   " + strings.t("totalDown").padEnd(7); color: Color.muted }
            Ascii { text: root.bytes(root.rxTotal).padStart(8) }
          }
          Row {
            Ascii { text: "▲ "; color: Color.accent }
            Ascii { text: strings.t("up").padEnd(8); color: Color.muted }
            Ascii { text: (root.bytes(root.txRate) + "/s").padStart(10) }
            Ascii { text: "   " + strings.t("totalDown").padEnd(7); color: Color.muted }
            Ascii { text: root.bytes(root.txTotal).padStart(8) }
          }
        }
      }
    }
  }
}
