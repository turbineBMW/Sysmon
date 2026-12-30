// Stat definitions, the rotating status phrases, and formatting helpers for
// the system-monitor pills. The artwork lives in Icons.js.
//
// Each stat owns three phrase tiers keyed off the same 0..1 ratio the bar
// meter draws, so what the card says and what the meter shows never disagree.
// The tone follows omarchy.power's battery hero ("Slurping power", "Spending
// joules"): a machine narrating its own effort.

var STATS = {
  cpu: {
    title: "Processor",
    unit: "%",
    // A pegged CPU is loud but normal, so the alarm sits at the usual 75/90.
    calm: [
      "Twiddling thumbs",
      "Counting sheep",
      "Idling in neutral",
      "Awaiting orders",
      "Politely bored",
      "Coasting downhill"
    ],
    busy: [
      "Chewing cycles",
      "Crunching numbers",
      "Grinding instructions",
      "Munching threads",
      "Shuffling registers",
      "Devouring work",
      "Spinning up a sweat"
    ],
    alarm: [
      "All cores screaming",
      "Melting silicon",
      "Redlining",
      "Pegged to the floor",
      "Boiling the scheduler",
      "Every thread on fire"
    ]
  },
  gpu: {
    title: "Graphics",
    unit: "%",
    calm: [
      "Pushing a few pixels",
      "Shaders napping",
      "Compositing quietly",
      "Waiting for a frame",
      "Idling at the desktop"
    ],
    busy: [
      "Shading triangles",
      "Multiplying matrices",
      "Rasterizing away",
      "Filling the pipeline",
      "Warming the shaders"
    ],
    alarm: [
      "Every shader pegged",
      "Matrices all the way down",
      "Tensor cores sweating",
      "Frame queue overflowing",
      "Inference at full tilt"
    ]
  },
  egpu: {
    title: "External graphics",
    unit: "%",
    calm: [
      "Lounging on the cable",
      "Big fans, small dreams",
      "Waiting for a game",
      "Tethered and dozing",
      "Muscle on standby"
    ],
    busy: [
      "Earning its desk space",
      "Shovelling frames upstream",
      "Flexing over Thunderbolt",
      "Shading by the bucketful",
      "Heating the desk"
    ],
    alarm: [
      "Every shader pegged",
      "Cable glowing",
      "Desk heater engaged",
      "Frames at full tilt",
      "Nothing left in the box"
    ]
  },
  temperature: {
    title: "CPU temperature",
    unit: "°",
    calm: [
      "Cool as a cucumber",
      "Running chilly",
      "Comfortably tepid",
      "Room temperature-ish",
      "Nothing to fan about"
    ],
    busy: [
      "Working up a sweat",
      "Getting toasty",
      "Warm to the touch",
      "Radiating gently",
      "Shedding joules"
    ],
    alarm: [
      "Toasting marshmallows",
      "Baking the die",
      "Approaching lava",
      "Thermal drama",
      "Searing the paste"
    ]
  },
  memory: {
    title: "Memory",
    unit: "%",
    calm: [
      "Acres of RAM",
      "Pages to spare",
      "Plenty of headroom",
      "Half-empty shelves",
      "Loafing in cache"
    ],
    busy: [
      "Stacking pages",
      "Filling the shelves",
      "Hoarding bytes",
      "Packing gigabytes",
      "Squirrelling away"
    ],
    alarm: [
      "Elbow to elbow",
      "Gigabytes gasping",
      "Swap is circling",
      "Out of shelf space",
      "The OOM killer stirs"
    ]
  },
  fan: {
    title: "Cooling",
    unit: " RPM",
    calm: [
      "Silent running",
      "Barely breathing",
      "Holding its breath",
      "Lazy Sunday spin",
      "Idling on the breeze"
    ],
    busy: [
      "Moving air",
      "Whirring along",
      "Pushing a breeze",
      "Working the blades",
      "Exhaling warmth"
    ],
    alarm: [
      "Screaming for air",
      "Full gale",
      "Jet on the desk",
      "Achieving lift",
      "Hovering imminent"
    ]
  },
  disk: {
    title: "Storage",
    unit: "%",
    calm: [
      "Room to roam",
      "Empty shelves",
      "Acres of platter",
      "Barely unpacked",
      "Space to spare"
    ],
    busy: [
      "Stacking crates",
      "Filling the shelves",
      "Getting cozy",
      "Boxes in the hallway",
      "Packing it in"
    ],
    alarm: [
      "Scraping the platter",
      "Crumbs left",
      "Nearly wedged",
      "One download from doom",
      "Time to delete something"
    ]
  }
}

function statDef(stat) {
  return STATS[String(stat || "")] || STATS.cpu
}

function statIds() {
  return ["cpu", "gpu", "egpu", "temperature", "memory", "fan", "disk"]
}

// Pick a tier from the same ratio the meter draws, then a phrase within it.
// The index is rotated by the caller's timer, so a tier change is visible
// immediately while a steady state keeps cycling its own pool.
function phraseFor(stat, ratio, warnRatio, critRatio, index) {
  var def = statDef(stat)
  var pool = def.calm
  if (ratio >= critRatio) pool = def.alarm
  else if (ratio >= warnRatio) pool = def.busy
  if (!pool || pool.length === 0) return ""
  var i = Math.abs(Math.floor(index || 0)) % pool.length
  return pool[i]
}

function phraseCount(stat, ratio, warnRatio, critRatio) {
  var def = statDef(stat)
  if (ratio >= critRatio) return def.alarm.length
  if (ratio >= warnRatio) return def.busy.length
  return def.calm.length
}

function clamp(value, lo, hi) {
  return Math.max(lo, Math.min(hi, value))
}

function formatKb(kb) {
  if (kb === undefined || kb === null || kb < 0) return "—"
  var gib = kb / 1024 / 1024
  if (gib >= 1) return gib.toFixed(1) + " GiB"
  return Math.round(kb / 1024) + " MiB"
}

function formatMhz(mhz) {
  if (mhz === undefined || mhz < 0) return "—"
  if (mhz >= 1000) return (mhz / 1000).toFixed(2) + " GHz"
  return Math.round(mhz) + " MHz"
}

function formatBytes(bytes) {
  if (bytes === undefined || bytes === null || bytes < 0) return "—"
  return formatKb(bytes / 1024)
}

function formatWatts(w) {
  if (w === undefined || w < 0) return "—"
  return w.toFixed(w >= 100 ? 0 : 1) + " W"
}

// Watts drawn by all CPU cores together, from an AMD APU's gpu_metrics table
// (an ArrayBuffer), or -1. Only format 3.0 is understood: its
// average_all_core_power is a little-endian u32 of milliwatts at byte 132, all
// ones when the firmware does not report it.
function corePowerWatts(buffer) {
  if (!buffer || buffer.byteLength < 136) return -1
  var view = new DataView(buffer)
  if (view.getUint8(2) !== 3 || view.getUint8(3) !== 0) return -1
  var mw = view.getUint32(132, true)
  return mw === 0xffffffff ? -1 : mw / 1000
}

function formatRpm(rpm) {
  if (rpm === undefined || rpm < 0) return "—"
  return rpm + " RPM"
}

// ---- sampling cadence -------------------------------------------------------

// What one sample reads, from the pills on the bar: `users` holds one
// {stat, open} per pill. A pill needs its own reading; an open card also needs
// the detail rows only it shows (load, clock and power for the CPU, the
// GPU's sensors, and the fan speed and other sensors the temperature card
// lists). Disk usage comes from the slow discovery pass, not the sample.
function sampleNeeds(users) {
  var needs = { cpu: false, cpuDetail: false, memory: false, temperature: false, sensors: false, fan: false, gpu: false, gpuDetail: false, egpu: false, egpuDetail: false }
  var list = users || []
  for (var i = 0; i < list.length; i++) {
    var stat = String(list[i].stat || "")
    var open = !!list[i].open
    if (stat === "cpu") {
      needs.cpu = true
      if (open) needs.cpuDetail = true
    } else if (stat === "memory") {
      needs.memory = true
    } else if (stat === "temperature") {
      needs.temperature = true
      if (open) {
        needs.fan = true
        needs.sensors = true
      }
    } else if (stat === "fan") {
      needs.fan = true
    } else if (stat === "gpu") {
      needs.gpu = true
      if (open) needs.gpuDetail = true
    } else if (stat === "egpu") {
      needs.egpu = true
      if (open) needs.egpuDetail = true
    }
  }
  return needs
}

// Milliseconds between samples, 0 to stop. `state` is {locked, viewers, idle,
// onBattery}. Nothing is drawn while the session is locked. An open card stays
// live whatever the power source; the bar alone can wait longer on battery,
// and longer still once nobody has touched the machine for a while.
function sampleIntervalMs(state) {
  if (state.locked) return 0
  if (state.viewers > 0) return 2000
  if (state.idle) return 15000
  if (state.onBattery) return 4000
  return 2000
}

// Milliseconds between discovery passes (a shell, df, and a walk of the
// thermal zones), 0 to stop. Disk usage moves slowly, so the bar can wait.
function discoverIntervalMs(state) {
  if (state.locked) return 0
  if (state.viewers > 0) return 5000
  if (state.idle || state.onBattery) return 120000
  return 30000
}

// The bar meter has no room for a number, so the tooltip carries it.
function shortValue(stat, service, mount) {
  switch (String(stat)) {
  case "gpu":
    return service.gpuPercent >= 0 ? service.gpuPercent + "%" : "—"
  case "egpu":
    return service.egpu && service.egpu.gpuPercent >= 0 ? service.egpu.gpuPercent + "%" : "—"
  case "temperature":
    return service.tempC >= 0 ? service.tempC + "°C" : "—"
  case "memory":
    return service.memPercent >= 0 ? service.memPercent + "%" : "—"
  case "fan":
    return service.fanRpm >= 0 ? formatRpm(service.fanRpm) : "—"
  case "disk":
    var pct = diskPercentFor(service, mount)
    return pct >= 0 ? pct + "%" : "—"
  default:
    return service.cpuPercent >= 0 ? service.cpuPercent + "%" : "—"
  }
}

function diskEntryFor(service, mount) {
  var wanted = String(mount || "/")
  var disks = service.disks || []
  for (var i = 0; i < disks.length; i++)
    if (String(disks[i].mount) === wanted) return disks[i]
  return disks.length > 0 ? disks[0] : null
}

function diskPercentFor(service, mount) {
  var entry = diskEntryFor(service, mount)
  return entry ? entry.percent : -1
}

// Sensor paths are long and the card only has room for the interesting tail:
// /sys/class/hwmon/hwmon5/temp1_input -> hwmon5/temp1.
function sensorLabel(path) {
  var s = String(path || "")
  if (s.length === 0) return "—"
  var parts = s.split("/")
  var leaf = parts[parts.length - 1].replace(/_input$/, "")
  var parent = parts.length > 1 ? parts[parts.length - 2] : ""
  return parent ? parent + "/" + leaf : leaf
}
