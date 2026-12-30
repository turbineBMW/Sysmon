import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.UPower
import Quickshell.Wayland
import "Model.js" as Model

// One sampler for every system-monitor pill on the bar. Each bar widget is an
// independent instance, but they all read these properties, so /proc is walked
// once per tick no matter how many pills are showing.
//
// The fast path spawns no processes: /proc and /sys are read in-process via
// FileView on one repeating timer, and only the files a pill on the bar or an
// open card shows. The timer slows on battery and when nobody has touched the
// machine for a minute, and stops while the session is locked. A slow shell poll covers what genuinely
// needs a process (df) and doubles as discovery of which sysfs files the
// sampler should read — the thermal sensor, every hwmon fan, and the GPU — so hardware
// that appears late still gets found.
//
// Ported from willshell's SystemStatsService.
Item {
  id: root

  // Injected by omarchy-shell's service loader.
  property var shell: null
  property var manifest: null

  // ---- published readings --------------------------------------------------

  property int cpuPercent: -1
  property var cpuCores: []
  property real cpuFrequencyMhz: -1
  property real cpuPowerW: -1
  property real loadOne: -1
  property real loadFive: -1
  property real loadFifteen: -1

  property int memPercent: -1
  property int memTotalKb: -1
  property int memUsedKb: -1
  property int memFreeKb: -1
  property int memAvailableKb: -1
  property int memCachedKb: -1
  property int memBuffersKb: -1
  property int swapTotalKb: -1
  property int swapUsedKb: -1

  property int tempC: -1
  property string tempPath: ""

  // The other temperatures the open temperature card lists, {label, tempC},
  // with -1 where a read failed.
  property var sensors: []

  // fanRpm is the first spinning fan — the one the bar pill shows. `fans`
  // carries every discovered fan as {label, rpm} for the card.
  property int fanRpm: -1
  property var fans: []

  // One {percent, usedKb, freeKb, totalKb, device, mount} per real filesystem.
  property var disks: []

  // The GPU sysmon-discover picked: amdgpu reports its busy percentage and
  // memory in sysfs; Intel (i915, xe) and Qualcomm (msm) only report busy
  // time per client, which scripts/sysmon-gpu-busy adds up. Memory sizes are
  // bytes and can pass 2^31, so they are reals, not ints.
  property int gpuPercent: -1
  property int gpuVideoPercent: -1
  property real gpuVramUsed: -1
  property real gpuVramTotal: -1
  property real gpuGttUsed: -1
  property real gpuGttTotal: -1
  property int gpuTempC: -1
  property real gpuPowerW: -1
  property real gpuClockMhz: -1

  // An external amdgpu card, read apart from the built-in GPU above.
  readonly property alias egpu: egpuReader
  Egpu { id: egpuReader; readNumber: root.readNumber }

  // ---- who is looking ---------------------------------------------------------

  // Every pill registers itself with setUser(): its stat, whether its card is
  // open, and whether its bar sits under the lock screen. Pills register
  // rather than bump counters, so a pill whose stat changes, or that registers
  // twice, cannot leave the totals wrong. sample() reads only what `needs`
  // asks for.
  property var _users: [] // [{widget, stat, open, locked}]

  function setUser(widget, entry) {
    var next = _users.filter(function(u) { return u.widget !== widget })
    if (entry) next.push({ "widget": widget, "stat": String(entry.stat || ""), "open": !!entry.open, "locked": !!entry.locked })
    _users = next
  }

  readonly property var needs: Model.sampleNeeds(_users)
  readonly property bool hasUsers: _users.length > 0
  readonly property int viewers: _users.filter(function(u) { return u.open }).length
  readonly property bool sessionLocked: _users.length > 0 && _users.every(function(u) { return u.locked })

  // An IdleMonitor is a Wayland idle notification, not a poll. Inhibitors
  // count, so a playing video keeps the bar at its usual pace.
  IdleMonitor {
    id: idleWatch
    enabled: root.hasUsers
    timeout: 60
    respectInhibitors: true
  }

  readonly property var cadence: ({
    "locked": root.sessionLocked,
    "viewers": root.viewers,
    "idle": idleWatch.isIdle,
    "onBattery": UPower.onBattery
  })
  readonly property int sampleMs: Model.sampleIntervalMs(cadence)
  readonly property int discoverMs: Model.discoverIntervalMs(cadence)

  onViewersChanged: if (viewers > 0 && discoverMs > 0) slowPoll.restart()
  onNeedsChanged: Qt.callLater(root.applyNeeds)

  // After a pause, the first /proc/stat delta would average the whole time
  // away, so start over with a fresh snapshot and a quick second one.
  onSampleMsChanged: {
    if (sampleMs === 0) {
      _prevCpu = null
    } else if (_prevCpu === null && needs.cpu) {
      sample()
      primeTimer.start()
    }
  }

  // A stat just gained a pill or a card: fill in what it shows now rather
  // than a full interval later. Nothing here takes a delta, so it cannot
  // skew the next sample.
  function applyNeeds() {
    // Queued with Qt.callLater, so it can land while the service is being
    // torn down (plugin reload, shell exit), when its functions are gone.
    if (typeof syncGpuBusy !== "function") return
    syncGpuBusy()
    if (sampleMs === 0) return
    if (needs.cpu && _prevCpu === null) {
      sampleCpu(readText(statFile))
      primeTimer.start()
    }
    if (needs.cpuDetail) cpuCores = _cores
    sampleExtras()
  }

  // ---- card IPC ------------------------------------------------------------

  // Every pill is a separate widget instance, so they cannot each own an IPC
  // target. The service owns one and relays by stat name, which also means a
  // keybind addresses the card it wants: `omarchy-shell sysmon toggle memory`.
  signal panelRequest(string stat, string action)

  IpcHandler {
    target: "sysmon"

    function open(stat: string): void { root.panelRequest(String(stat || ""), "open") }
    function close(stat: string): void { root.panelRequest(String(stat || ""), "close") }
    function toggle(stat: string): void { root.panelRequest(String(stat || ""), "toggle") }
  }

  // ---- sampler -------------------------------------------------------------

  // Previous /proc/stat totals, for the delta the percentages come from. The
  // sample interval is the measurement window, so no sleep is needed.
  property var _prevCpu: null
  property var _fanReadings: ({})
  property var _sensorReadings: ({})

  signal fanSample()
  signal sensorSample()

  readonly property string discoverScript: String(Qt.resolvedUrl("scripts/sysmon-discover")).replace(/^file:\/\//, "")

  function readText(view) {
    view.reload()
    return view.text()
  }

  function sample() {
    if (needs.cpu) {
      sampleCpu(readText(statFile))
    } else {
      _prevCpu = null
      cpuPercent = -1
    }
    sampleGpu()
    if (needs.egpu) egpuReader.sample()
    sampleExtras()
  }

  // Everything that is a reading rather than a delta.
  function sampleExtras() {
    if (needs.cpuDetail) {
      sampleLoad(readText(loadFile))
      sampleFrequency()
      sampleCpuPower()
    }

    if (needs.memory) sampleMem(readText(memFile))

    if (needs.temperature && tempPath.length > 0) tempC = parseMilliC(readText(tempFile))
    else tempC = -1

    if (needs.sensors) sampleSensors()

    if (needs.fan) sampleFans()
    else fanRpm = -1

    if (needs.gpuDetail) sampleGpuDetail()
    if (needs.egpuDetail) egpuReader.sampleDetail()
  }

  function sampleSensors() {
    _sensorReadings = ({})
    sensorSample()
    var next = sensorSources.map(function(source) {
      var t = _sensorReadings[source.path]
      return { "label": source.label, "tempC": t === undefined ? -1 : t }
    })
    if (JSON.stringify(next) !== JSON.stringify(sensors)) sensors = next
  }

  function sampleFans() {
    _fanReadings = ({})
    fanSample()
    var nextFans = []
    var firstRpm = -1
    for (var i = 0; i < fanSources.length; i++) {
      var rpm = _fanReadings[fanSources[i].path]
      if (rpm === undefined || rpm < 0) continue
      nextFans.push({ "rpm": rpm, "label": fanSources[i].label })
      if (firstRpm < 0 && rpm > 0) firstRpm = rpm
    }
    // Every fan reading at zero is still a reading: report 0, not "no data".
    if (firstRpm < 0 && nextFans.length > 0) firstRpm = 0
    // A new array would rebuild the card's fan rows even when nothing moved.
    if (JSON.stringify(nextFans) !== JSON.stringify(fans)) fans = nextFans
    fanRpm = firstRpm
  }

  // Every GPU file is a single number. A file the driver lacks reads empty,
  // so each value falls back to -1 on its own rather than blanking the rest.
  function readNumber(view) {
    view.reload()
    var v = parseFloat(String(view.text() || "").trim())
    return isNaN(v) ? -1 : v
  }

  function sampleGpu() {
    if (!needs.gpu || gpuDevice.length === 0 || (gpuSource === "fdinfo" && !gpuBusyProc.running)) {
      gpuPercent = -1
      gpuVideoPercent = -1
      gpuVramUsed = -1
      gpuVramTotal = -1
      gpuGttUsed = -1
      gpuGttTotal = -1
      gpuTempC = -1
      gpuPowerW = -1
      gpuClockMhz = -1
      _prevEnergyUj = -1
      return
    }
    if (gpuSource === "sysfs") {
      var busy = readNumber(gpuBusyFile)
      gpuPercent = busy >= 0 ? Math.round(Math.min(100, busy)) : -1
    } else {
      // gpuBusyProc's latest line. Trigger the next sample on fastPoll so
      // helper wakeups coalesce with the shell's own timer.
      gpuPercent = _fdinfoBusy
      gpuVideoPercent = _fdinfoVideo
      gpuVramUsed = -1
      gpuVramTotal = -1
      gpuGttUsed = _fdinfoShared >= 0 && gpuMemTotal > 0 ? _fdinfoShared : -1
      gpuGttTotal = gpuGttUsed >= 0 ? gpuMemTotal : -1
      gpuBusyProc.write("\n")
    }
  }

  // The rows only the GPU card shows. amdgpu's video and memory files are
  // card-only too; fdinfo's video and shared figures arrive with the busy
  // line for free.
  function sampleGpuDetail() {
    if (gpuDevice.length === 0) return
    if (gpuSource === "sysfs") {
      var video = readNumber(gpuVideoFile)
      gpuVideoPercent = video >= 0 ? Math.round(Math.min(100, video)) : -1
      gpuVramUsed = readNumber(gpuVramUsedFile)
      gpuVramTotal = readNumber(gpuVramTotalFile)
      gpuGttUsed = readNumber(gpuGttUsedFile)
      gpuGttTotal = readNumber(gpuGttTotalFile)
    }

    if (gpuTempPath.length > 0) {
      gpuTempFile.reload()
      gpuTempC = parseMilliC(gpuTempFile.text())
    } else {
      gpuTempC = -1
    }
    // hwmon power is microwatts. The clock is hertz, except Intel's in MHz,
    // where 0 is real: the GT is asleep.
    var uw = gpuPowerPath.length > 0 ? readNumber(gpuPowerFile) : -1
    gpuPowerW = uw >= 0 ? uw / 1e6 : -1
    // No hwmon power (Intel integrated): watts from RAPL's graphics energy
    // counter, microjoules over the time between samples.
    if (gpuPowerPath.length === 0) gpuPowerW = sampleEnergy()
    var clock = gpuClockPath.length > 0 ? readNumber(gpuClockFile) : -1
    if (gpuClockUnit === "mhz") gpuClockMhz = clock >= 0 ? Math.round(clock) : -1
    else gpuClockMhz = clock > 0 ? Math.round(clock / 1e6) : -1
  }

  property real _prevEnergyUj: -1
  property real _prevEnergyMs: -1

  function sampleEnergy() {
    var uj = gpuEnergyPath.length > 0 ? readNumber(gpuEnergyFile) : -1
    var now = Date.now()
    var prevUj = _prevEnergyUj
    var prevMs = _prevEnergyMs
    _prevEnergyUj = uj
    _prevEnergyMs = now
    if (uj < 0 || prevUj < 0 || now <= prevMs) return -1
    var delta = uj - prevUj
    // The counter wraps at max_energy_range_uj.
    if (delta < 0 && gpuEnergyRange > 0) delta += gpuEnergyRange
    if (delta < 0) return -1
    return delta / ((now - prevMs) * 1000)
  }

  // The latest per-core figures. Published to cpuCores only while the CPU
  // card is open: a new array rebuilds every core row.
  property var _cores: []

  function sampleCpu(text) {
    var lines = String(text || "").split("\n")
    var vals = ({})
    var order = []
    for (var i = 0; i < lines.length; i++) {
      var tokens = lines[i].trim().split(/\s+/)
      if (!tokens[0] || tokens[0].indexOf("cpu") !== 0) continue
      // user nice system idle iowait irq softirq
      var total = 0
      for (var j = 1; j <= 7 && j < tokens.length; j++)
        total += parseInt(tokens[j]) || 0
      vals[tokens[0]] = { "total": total, "idle": parseInt(tokens[4]) || 0 }
      order.push(tokens[0])
    }
    var prev = _prevCpu
    _prevCpu = { "vals": vals, "order": order }
    if (!prev) return // first snapshot: nothing to diff against yet
    var cores = []
    var agg = -1
    for (var k = 0; k < order.length; k++) {
      var name = order[k]
      var was = prev.vals[name]
      if (!was) continue
      var dt = vals[name].total - was.total
      var di = vals[name].idle - was.idle
      var pct = dt > 0 ? Math.floor((100 * (dt - di)) / dt) : -1
      if (name === "cpu") agg = pct
      else cores.push(pct)
    }
    cpuPercent = agg
    _cores = cores
    if (needs.cpuDetail) cpuCores = cores
  }

  function sampleMem(text) {
    var fields = ({})
    var lines = String(text || "").split("\n")
    for (var i = 0; i < lines.length; i++) {
      var match = lines[i].match(/^(\w+):\s+(\d+)/)
      if (match) fields[match[1]] = parseInt(match[2])
    }
    var total = fields.MemTotal || 0
    var avail = fields.MemAvailable || 0
    if (total <= 0) return
    memTotalKb = total
    memAvailableKb = avail
    memUsedKb = total - avail
    memFreeKb = fields.MemFree || 0
    memCachedKb = fields.Cached || 0
    memBuffersKb = fields.Buffers || 0
    swapTotalKb = fields.SwapTotal || 0
    swapUsedKb = (fields.SwapTotal || 0) - (fields.SwapFree || 0)
    memPercent = Math.floor(((total - avail) * 100) / total)
  }

  function sampleLoad(text) {
    var parts = String(text || "").trim().split(/\s+/)
    loadOne = parts.length > 0 ? parseFloat(parts[0]) : -1
    loadFive = parts.length > 1 ? parseFloat(parts[1]) : -1
    loadFifteen = parts.length > 2 ? parseFloat(parts[2]) : -1
  }

  // policy0's current frequency is the primary source; /proc/cpuinfo keeps the
  // value available on systems without the cpufreq sysfs interface.
  function sampleFrequency() {
    frequencyFile.reload()
    var khz = parseFloat(String(frequencyFile.text()).trim())
    if (!isNaN(khz) && khz > 0) {
      cpuFrequencyMhz = Math.round(khz / 1000)
      return
    }
    cpuInfoFile.reload()
    var match = String(cpuInfoFile.text() || "").match(/^cpu MHz\s*:\s*([0-9.]+)/m)
    var mhz = match ? parseFloat(match[1]) : NaN
    cpuFrequencyMhz = !isNaN(mhz) && mhz > 0 ? Math.round(mhz) : -1
  }

  // Binary, so data() rather than text().
  function sampleCpuPower() {
    if (cpuPowerPath.length === 0) {
      cpuPowerW = -1
      return
    }
    cpuPowerFile.reload()
    cpuPowerW = Model.corePowerWatts(cpuPowerFile.data())
  }

  // millidegrees -> °C, with a sanity window that rejects placeholder values.
  function parseMilliC(text) {
    var v = parseInt(String(text || "").trim())
    if (isNaN(v)) return -1
    var c = Math.floor(v / 1000)
    return (c > 0 && c < 130) ? c : -1
  }

  function parseCount(text) {
    var v = parseInt(String(text || "").trim())
    return isNaN(v) ? -1 : v
  }

  // ---- sysfs sources picked by the slow poll's discovery pass --------------

  property var fanSources: [] // [{path, label}]
  property var sensorSources: [] // [{path, label}]
  property string cpuPowerPath: "" // an AMD APU's gpu_metrics table

  property string gpuDevice: ""
  property string gpuCard: ""
  property string gpuDriver: ""
  property string gpuSource: "" // "sysfs" | "fdinfo"
  property string gpuTempPath: ""
  property string gpuPowerPath: ""
  property string gpuClockPath: ""
  property string gpuClockUnit: "hz"
  property string gpuPowerLabel: ""
  property string gpuEnergyPath: ""
  property real gpuEnergyRange: 0
  property real gpuMemTotal: -1

  function applySlow(text) {
    var lines = String(text || "").trim().split(/\n+/)
    var nextTemp = ""
    var nextCpuPower = ""
    var nextFans = []
    var nextSensors = []
    var nextDisks = []
    var nextEgpu = { "device": "", "card": "", "driver": "", "temp": "", "power": "", "clock": "" }
    var nextGpu = { "device": "", "card": "", "driver": "", "source": "", "temp": "", "power": "", "clock": "", "unit": "hz", "powerLabel": "", "energy": "", "energyRange": 0, "memTotal": -1 }
    for (var i = 0; i < lines.length; i++) {
      var tokens = lines[i].trim().split(/\s+/)
      if (tokens[0] === "temp" && tokens.length >= 2) {
        nextTemp = tokens[1]
      } else if (tokens[0] === "cpupower" && tokens.length >= 2) {
        nextCpuPower = tokens[1]
      } else if (tokens[0] === "fan" && tokens.length >= 3) {
        nextFans.push({ "path": tokens[1], "label": tokens.slice(2).join(" ") })
      } else if (tokens[0] === "sensor" && tokens.length >= 3) {
        nextSensors.push({ "path": tokens[1], "label": tokens.slice(2).join(" ") })
      } else if (tokens[0] === "diskfs" && tokens.length >= 7) {
        nextDisks.push({
          "percent": parseInt(tokens[1]),
          "usedKb": parseInt(tokens[2]),
          "freeKb": parseInt(tokens[3]),
          "totalKb": parseInt(tokens[4]),
          "device": tokens[5],
          "mount": tokens.slice(6).join(" ")
        })
      } else if (tokens[0] === "gpu" && tokens.length >= 5) {
        nextGpu.device = tokens[1]
        nextGpu.card = tokens[2]
        nextGpu.driver = tokens[3]
        nextGpu.source = tokens[4]
      } else if (tokens[0] === "egpu" && tokens.length >= 5) {
        nextEgpu.device = tokens[1]
        nextEgpu.card = tokens[2]
        nextEgpu.driver = tokens[3]
      } else if (tokens[0] === "egpusensors" && tokens.length >= 6) {
        nextEgpu.temp = tokens[1] === "-" ? "" : tokens[1]
        nextEgpu.power = tokens[2] === "-" ? "" : tokens[2]
        nextEgpu.clock = tokens[3] === "-" ? "" : tokens[3]
      } else if (tokens[0] === "gpusensors" && tokens.length >= 6) {
        nextGpu.temp = tokens[1] === "-" ? "" : tokens[1]
        nextGpu.power = tokens[2] === "-" ? "" : tokens[2]
        nextGpu.clock = tokens[3] === "-" ? "" : tokens[3]
        nextGpu.unit = tokens[4]
        nextGpu.powerLabel = tokens.slice(5).join(" ")
      } else if (tokens[0] === "gpuenergy" && tokens.length >= 3) {
        nextGpu.energy = tokens[1]
        nextGpu.energyRange = parseFloat(tokens[2]) || 0
      } else if (tokens[0] === "gpumemtotal" && tokens.length >= 2) {
        var total = parseFloat(tokens[1])
        nextGpu.memTotal = total > 0 ? total : -1
      }
    }
    tempPath = nextTemp
    cpuPowerPath = nextCpuPower
    // Only rebuild the fan readers when the hardware actually changed.
    if (JSON.stringify(nextFans) !== JSON.stringify(fanSources)) fanSources = nextFans
    if (JSON.stringify(nextSensors) !== JSON.stringify(sensorSources)) sensorSources = nextSensors
    disks = nextDisks
    gpuDevice = nextGpu.device
    gpuCard = nextGpu.card
    gpuDriver = nextGpu.driver
    gpuSource = nextGpu.source
    gpuTempPath = nextGpu.temp
    gpuPowerPath = nextGpu.power
    gpuClockPath = nextGpu.clock
    gpuClockUnit = nextGpu.unit
    gpuPowerLabel = nextGpu.powerLabel
    if (gpuEnergyPath !== nextGpu.energy) _prevEnergyUj = -1
    gpuEnergyPath = nextGpu.energy
    gpuEnergyRange = nextGpu.energyRange
    gpuMemTotal = nextGpu.memTotal
    var egpuArrived = egpuReader.gpuDevice !== nextEgpu.device
    egpuReader.gpuDevice = nextEgpu.device
    egpuReader.gpuCard = nextEgpu.card
    egpuReader.gpuDriver = nextEgpu.driver
    egpuReader.gpuTempPath = nextEgpu.temp
    egpuReader.gpuPowerPath = nextEgpu.power
    egpuReader.gpuClockPath = nextEgpu.clock
    if (egpuArrived && needs.egpu) egpuReader.sample()
    syncGpuBusy()
  }

  // amdgpu's own files; other drivers have none to read.
  function gpuFile(name) {
    return gpuDevice.length > 0 && gpuSource === "sysfs" ? gpuDevice + "/" + name : ""
  }

  // ---- fdinfo GPU reader ---------------------------------------------------

  // Adding up per-client GPU time means walking every process's open files,
  // so the reader only runs while a GPU pill is on the bar, and it samples
  // only when fastPoll writes it a line, so it sleeps while sampling does.
  readonly property bool gpuWanted: needs.gpu

  property int _fdinfoBusy: -1
  property int _fdinfoVideo: -1
  property real _fdinfoShared: -1
  property string _gpuBusyDevice: ""
  property bool _gpuBusySwitching: false

  readonly property string gpuBusyScript: String(Qt.resolvedUrl("scripts/sysmon-gpu-busy")).replace(/^file:\/\//, "")

  // Starts, stops, or (after the GPU changed) restarts the reader. A reader
  // that exited on its own is started again on the next discovery pass.
  function syncGpuBusy() {
    var want = gpuWanted && gpuSource === "fdinfo" && gpuDevice.length > 0
    if (gpuBusyProc.running && (!want || _gpuBusyDevice !== gpuDevice)) {
      _gpuBusySwitching = want
      gpuBusyProc.running = false
      return
    }
    if (want && !gpuBusyProc.running) {
      _gpuBusyDevice = gpuDevice
      _fdinfoBusy = -1
      _fdinfoVideo = -1
      _fdinfoShared = -1
      gpuBusyProc.command = ["python3", gpuBusyScript, gpuDevice, "stdin"]
      gpuBusyProc.running = true
    }
  }

  // ---- readers -------------------------------------------------------------

  FileView { id: statFile; path: "/proc/stat"; blockAllReads: true; printErrors: false }
  FileView { id: memFile; path: "/proc/meminfo"; blockAllReads: true; printErrors: false }
  FileView { id: loadFile; path: "/proc/loadavg"; blockAllReads: true; printErrors: false }
  FileView {
    id: frequencyFile
    path: "/sys/devices/system/cpu/cpufreq/policy0/scaling_cur_freq"
    blockAllReads: true
    printErrors: false
  }
  FileView { id: cpuInfoFile; path: "/proc/cpuinfo"; blockAllReads: true; printErrors: false }
  FileView { id: cpuPowerFile; path: root.cpuPowerPath; blockAllReads: true; printErrors: false }
  FileView { id: tempFile; path: root.tempPath; blockAllReads: true; printErrors: false }

  FileView { id: gpuBusyFile; path: root.gpuFile("gpu_busy_percent"); blockAllReads: true; printErrors: false }
  FileView { id: gpuVideoFile; path: root.gpuFile("vcn_busy_percent"); blockAllReads: true; printErrors: false }
  FileView { id: gpuVramUsedFile; path: root.gpuFile("mem_info_vram_used"); blockAllReads: true; printErrors: false }
  FileView { id: gpuVramTotalFile; path: root.gpuFile("mem_info_vram_total"); blockAllReads: true; printErrors: false }
  FileView { id: gpuGttUsedFile; path: root.gpuFile("mem_info_gtt_used"); blockAllReads: true; printErrors: false }
  FileView { id: gpuGttTotalFile; path: root.gpuFile("mem_info_gtt_total"); blockAllReads: true; printErrors: false }
  FileView { id: gpuTempFile; path: root.gpuTempPath; blockAllReads: true; printErrors: false }
  FileView { id: gpuPowerFile; path: root.gpuPowerPath; blockAllReads: true; printErrors: false }
  FileView { id: gpuEnergyFile; path: root.gpuEnergyPath; blockAllReads: true; printErrors: false }
  FileView { id: gpuClockFile; path: root.gpuClockPath; blockAllReads: true; printErrors: false }

  // One reader per discovered fan; the fanSample signal fans out a synchronous
  // reload+report to each, so sample() can collect them in source order.
  Variants {
    model: root.fanSources

    Scope {
      id: fanScope
      required property var modelData

      FileView {
        id: fanFile
        path: fanScope.modelData.path
        blockAllReads: true
        printErrors: false
      }

      Connections {
        target: root
        function onFanSample() {
          fanFile.reload()
          root._fanReadings[fanScope.modelData.path] = root.parseCount(fanFile.text())
        }
      }
    }
  }

  // The same for the temperature card's other sensors.
  Variants {
    model: root.sensorSources

    Scope {
      id: sensorScope
      required property var modelData

      FileView {
        id: sensorFile
        path: sensorScope.modelData.path
        // Reading can wake the device, so not until a card asks.
        preload: false
        blockAllReads: true
        printErrors: false
      }

      Connections {
        target: root
        function onSensorSample() {
          sensorFile.reload()
          root._sensorReadings[sensorScope.modelData.path] = root.parseMilliC(sensorFile.text())
        }
      }
    }
  }

  Process {
    id: gpuBusyProc
    stdinEnabled: true
    stdout: SplitParser {
      onRead: function(line) {
        var parts = String(line).trim().split(/\s+/)
        var busy = parseInt(parts[0])
        var video = parseInt(parts[1])
        root._fdinfoBusy = isNaN(busy) ? -1 : busy
        root._fdinfoVideo = isNaN(video) ? -1 : video
        // Third field: Intel shared memory in bytes, -1 or absent elsewhere.
        var shared = parts.length > 2 ? parseFloat(parts[2]) : -1
        root._fdinfoShared = isNaN(shared) ? -1 : shared
        if (root.gpuSource === "fdinfo") {
          root.gpuPercent = root._fdinfoBusy
          root.gpuVideoPercent = root._fdinfoVideo
          root.gpuGttUsed = root._fdinfoShared >= 0 && root.gpuMemTotal > 0 ? root._fdinfoShared : -1
          root.gpuGttTotal = root.gpuGttUsed >= 0 ? root.gpuMemTotal : -1
        }
      }
    }
    stderr: SplitParser {
      onRead: function(line) { console.warn("sysmon-gpu-busy:", line) }
    }
    onRunningChanged: {
      if (running) return
      root._fdinfoBusy = -1
      root._fdinfoVideo = -1
      root._fdinfoShared = -1
      // Stopped to switch GPUs: start the new one now. One that died waits
      // for the next discovery pass, so a failing reader cannot spin.
      if (root._gpuBusySwitching) {
        root._gpuBusySwitching = false
        Qt.callLater(root.syncGpuBusy)
      }
    }
  }

  Process {
    id: discoverProc
    command: ["sh", root.discoverScript]
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: root.applySlow(text) }
  }

  Timer {
    id: fastPoll
    interval: Math.max(1, root.sampleMs)
    running: root.hasUsers && root.sampleMs > 0
    repeat: true
    onTriggered: root.sample()
  }

  Timer {
    id: slowPoll
    interval: Math.max(1, root.discoverMs)
    running: root.hasUsers && root.discoverMs > 0
    repeat: true
    triggeredOnStart: true
    onTriggered: if (!discoverProc.running) discoverProc.running = true
  }

  // Discovery can be two minutes apart, too slow for a cable being plugged in
  // or an eject, so with an eGPU pill on the bar the kernel's device events ask
  // for a pass. This only blocks; it does not poll.
  Process {
    running: root.needs.egpu && !root.sessionLocked
    command: ["udevadm", "monitor", "--udev", "--subsystem-match=drm"]
    stdout: SplitParser { onRead: function(line) { gpuSettle.restart() } }
  }
  Timer {
    id: gpuSettle
    interval: 800
    onTriggered: if (root.discoverMs > 0) slowPoll.restart()
  }

  // The first /proc/stat delta needs a second snapshot; take it quickly rather
  // than leaving every pill blank for a full interval.
  Timer {
    id: primeTimer
    interval: 600
    onTriggered: root.sample()
  }
}
