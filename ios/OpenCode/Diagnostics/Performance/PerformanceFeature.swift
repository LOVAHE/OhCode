import ComposableArchitecture
import Foundation

@Reducer
struct PerformanceFeature {
  @ObservableState
  struct State: Equatable {
    var server: OpenCodeServer
    var live: PerfLiveStatus?
    var reports: [PerfStoredReport] = []
    var reportURLs: [String: URL] = [:]
    var frameProbe = false
    var isStopping = false
    var sendingID: String?

    var isRecording: Bool { live != nil }
  }

  enum Action: Equatable {
    case rowAppeared(OpenCodeServer)
    case task
    case liveUpdated(PerfLiveStatus?)
    case reportsLoaded([PerfStoredReport])
    case frameProbeChanged(Bool)
    case startTapped
    case stopTapped
    case stopFinished
    case sendTapped(String)
    case sendFinished
  }

  @Dependency(\.performanceRecorder) var recorder

  var body: some Reducer<State, Action> {
    Reduce { state, action in
      switch action {
      case let .rowAppeared(server):
        state.server = server
        state.live = recorder.status()
        return .none

      case .task:
        state.live = recorder.status()
        let recorder = recorder
        return .merge(
          .run { send in
            for await status in recorder.liveStatus() {
              await send(.liveUpdated(status))
            }
          },
          loadReports()
        )

      case let .liveUpdated(status):
        state.live = status
        return .none

      case let .reportsLoaded(reports):
        state.reports = reports
        state.reportURLs = Dictionary(uniqueKeysWithValues: reports.map { ($0.id, recorder.fileURL($0.id)) })
        return .none

      case let .frameProbeChanged(isOn):
        state.frameProbe = isOn
        return .none

      case .startTapped:
        guard state.live == nil, !state.isStopping else { return .none }
        recorder.start(state.frameProbe, state.server.persistenceID)
        state.live = recorder.status()
        return .none

      case .stopTapped:
        guard state.live != nil, !state.isStopping else { return .none }
        state.isStopping = true
        let (recorder, server) = (recorder, state.server)
        return .run { send in
          _ = await recorder.stopAndSend(server)
          await send(.stopFinished)
        }

      case .stopFinished:
        state.isStopping = false
        state.live = recorder.status()
        return loadReports()

      case let .sendTapped(id):
        guard state.sendingID == nil else { return .none }
        state.sendingID = id
        let (recorder, server) = (recorder, state.server)
        return .run { send in
          _ = await recorder.send(id, server)
          await send(.sendFinished)
        }

      case .sendFinished:
        state.sendingID = nil
        return loadReports()
      }
    }
  }

  private func loadReports() -> Effect<Action> {
    let recorder = recorder
    return .run { send in
      await send(.reportsLoaded(await recorder.reports()))
    }
  }
}
