import QtQuick
import Quickshell.Io

// Reads an external amdgpu card's sysfs files. The readings carry the same
// names as Service.qml's built-in GPU ones, so the card draws either from the
// same rows. sysmon-discover fills in the paths; with no eGPU attached they
// are empty and every reading is -1.
Item {
  id: root

  // Injected by Service.qml: reads one number from a FileView, or -1.
  property var readNumber: null

  property string gpuDevice: ""
  property string gpuCard: ""
  property string gpuDriver: ""
  property string gpuTempPath: ""
  property string gpuPowerPath: ""
  property string gpuClockPath: ""

  property int gpuPercent: -1
  property int gpuVideoPercent: -1
  property real gpuVramUsed: -1
  property real gpuVramTotal: -1
  property real gpuGttUsed: -1
  property real gpuGttTotal: -1
  property int gpuTempC: -1
  property real gpuPowerW: -1
  property real gpuClockMhz: -1
  // A discrete card's PPT sensor is the card's own power, not a package.
  readonly property string gpuPowerLabel: "power"

  function percent(view) {
    var v = readNumber(view)
    return v >= 0 ? Math.round(Math.min(100, v)) : -1
  }

  function sample() {
    gpuPercent = gpuDevice.length > 0 ? percent(busyFile) : -1
  }

  function sampleDetail() {
    var on = gpuDevice.length > 0
    gpuVideoPercent = on ? percent(videoFile) : -1
    gpuVramUsed = on ? readNumber(vramUsedFile) : -1
    gpuVramTotal = on ? readNumber(vramTotalFile) : -1
    gpuGttUsed = on ? readNumber(gttUsedFile) : -1
    gpuGttTotal = on ? readNumber(gttTotalFile) : -1
    var mc = gpuTempPath.length > 0 ? readNumber(tempFile) : -1
    gpuTempC = mc > 0 && mc < 130000 ? Math.floor(mc / 1000) : -1
    var uw = gpuPowerPath.length > 0 ? readNumber(powerFile) : -1
    gpuPowerW = uw >= 0 ? uw / 1e6 : -1
    // Hertz. 0 is real: the shaders are asleep.
    var hz = gpuClockPath.length > 0 ? readNumber(clockFile) : -1
    gpuClockMhz = hz >= 0 ? Math.round(hz / 1e6) : -1
  }

  function file(name) { return gpuDevice.length > 0 ? gpuDevice + "/" + name : "" }

  FileView { id: busyFile; path: root.file("gpu_busy_percent"); blockAllReads: true; printErrors: false }
  FileView { id: videoFile; path: root.file("vcn_busy_percent"); blockAllReads: true; printErrors: false }
  FileView { id: vramUsedFile; path: root.file("mem_info_vram_used"); blockAllReads: true; printErrors: false }
  FileView { id: vramTotalFile; path: root.file("mem_info_vram_total"); blockAllReads: true; printErrors: false }
  FileView { id: gttUsedFile; path: root.file("mem_info_gtt_used"); blockAllReads: true; printErrors: false }
  FileView { id: gttTotalFile; path: root.file("mem_info_gtt_total"); blockAllReads: true; printErrors: false }
  FileView { id: tempFile; path: root.gpuTempPath; blockAllReads: true; printErrors: false }
  FileView { id: powerFile; path: root.gpuPowerPath; blockAllReads: true; printErrors: false }
  FileView { id: clockFile; path: root.gpuClockPath; blockAllReads: true; printErrors: false }
}
