import Darwin
import Foundation

nonisolated struct PerfProcessReading: Equatable, Sendable {
  var uptimeNs: UInt64
  var cpuNs: UInt64
  var footprintBytes: UInt64
  var residentBytes: UInt64
  var interruptWakeups: UInt64
  var idleWakeups: UInt64
  var timerWakeups: UInt64
  var energyNanojoules: UInt64?
  var gpuNs: UInt64?
}

nonisolated struct PerfDeviceState: Equatable, Sendable {
  var batteryLevel: Double?
  var batteryState = "unknown"
}

nonisolated enum PerfProcessProbe {
  static func read(now: UInt64 = PerfClock.now()) -> PerfProcessReading {
    var reading = PerfProcessReading(
      uptimeNs: now, cpuNs: 0, footprintBytes: 0, residentBytes: 0,
      interruptWakeups: 0, idleWakeups: 0, timerWakeups: 0
    )
    var basic = mach_task_basic_info()
    if taskInfo(&basic, flavor: MACH_TASK_BASIC_INFO) {
      reading.cpuNs += nanoseconds(basic.user_time) + nanoseconds(basic.system_time)
      reading.residentBytes = UInt64(basic.resident_size)
    }
    var times = task_thread_times_info()
    if taskInfo(&times, flavor: TASK_THREAD_TIMES_INFO) {
      reading.cpuNs += nanoseconds(times.user_time) + nanoseconds(times.system_time)
    }
    var vm = task_vm_info_data_t()
    if taskInfo(&vm, flavor: TASK_VM_INFO) {
      reading.footprintBytes = UInt64(vm.phys_footprint)
    }
    var power = task_power_info_v2_data_t()
    if taskInfo(&power, flavor: TASK_POWER_INFO_V2) {
      reading.interruptWakeups = power.cpu_energy.task_interrupt_wakeups
      reading.idleWakeups = power.cpu_energy.task_platform_idle_wakeups
      reading.timerWakeups = power.cpu_energy.task_timer_wakeups_bin_1 + power.cpu_energy.task_timer_wakeups_bin_2
      reading.gpuNs = power.gpu_energy.task_gpu_utilisation
#if arch(arm64)
      reading.energyNanojoules = power.task_energy
#endif
    }
    return reading
  }

  static func sample(
    from previous: PerfProcessReading, to current: PerfProcessReading, atMs: Double,
    device: PerfDeviceState, background: Bool,
    thermal: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState,
    lowPower: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled
  ) -> PerfProcessSample {
    let intervalMs = Double(current.uptimeNs &- previous.uptimeNs) / 1e6
    let cpuMs = Double(current.cpuNs > previous.cpuNs ? current.cpuNs - previous.cpuNs : 0) / 1e6
    func delta(_ a: UInt64, _ b: UInt64) -> Int { b > a ? Int(b - a) : 0 }
    var energy: Double?
    if let before = previous.energyNanojoules, let after = current.energyNanojoules, after >= before {
      energy = Double(after - before)
    }
    var gpuMs: Double?
    if let before = previous.gpuNs, let after = current.gpuNs, after >= before {
      gpuMs = Double(after - before) / 1e6
    }
    return PerfProcessSample(
      t: atMs.rounded(),
      intervalMs: intervalMs.rounded(),
      cpuMs: (cpuMs * 10).rounded() / 10,
      cpuPercent: intervalMs > 0 ? (cpuMs / intervalMs * 1_000).rounded() / 10 : 0,
      footprintMB: (Double(current.footprintBytes) / 1_048_576 * 10).rounded() / 10,
      residentMB: (Double(current.residentBytes) / 1_048_576 * 10).rounded() / 10,
      interruptWakeups: delta(previous.interruptWakeups, current.interruptWakeups),
      idleWakeups: delta(previous.idleWakeups, current.idleWakeups),
      timerWakeups: delta(previous.timerWakeups, current.timerWakeups),
      energyNanojoules: energy,
      gpuMs: gpuMs.map { ($0 * 10).rounded() / 10 },
      thermal: thermalName(thermal),
      lowPower: lowPower,
      batteryLevel: device.batteryLevel,
      batteryState: device.batteryState,
      background: background
    )
  }

  static func thermalName(_ state: ProcessInfo.ThermalState) -> String {
    switch state {
    case .nominal: "nominal"
    case .fair: "fair"
    case .serious: "serious"
    case .critical: "critical"
    @unknown default: "unknown"
    }
  }

  private static func nanoseconds(_ time: time_value_t) -> UInt64 {
    UInt64(max(0, time.seconds)) * 1_000_000_000 + UInt64(max(0, time.microseconds)) * 1_000
  }

  private static func taskInfo<Info>(_ info: inout Info, flavor: Int32) -> Bool {
    var count = mach_msg_type_number_t(MemoryLayout<Info>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) { pointer in
      pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(flavor), $0, &count)
      }
    }
    return result == KERN_SUCCESS
  }
}

nonisolated enum PerfClock {
  @inline(__always) static func now() -> UInt64 {
    clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
  }
}
