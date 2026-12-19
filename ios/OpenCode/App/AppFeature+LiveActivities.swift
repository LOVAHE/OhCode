import ComposableArchitecture
import Foundation

extension AppFeature {
  private struct LiveActivityWatchedValues {
    var hadDictationActivity: Bool

    init(_ state: inout State) {
      hadDictationActivity = state.home?.dictationActivity != nil
    }
  }

  /// Home's Live Activities that can't outlive it: leaving Home (or another
  /// server's replacing it) ends them here, since Home never sees itself go.
  func endingLiveActivitiesWithHome<Base: Reducer<State, Action>>(_ base: Base) -> some Reducer<State, Action> {
    Reduce { state, action in
      let old = Self.makeLiveActivityWatches(&state)
      let effect = base._reduce(into: &state, action: action)
      return .merge(effect, applyLiveActivityWatches(from: old, into: &state))
    }
  }

  @inline(never)
  private static func makeLiveActivityWatches(_ state: inout State) -> ReducerWatchBox<LiveActivityWatchedValues> {
    ReducerWatchBox(LiveActivityWatchedValues(&state))
  }

  @inline(never)
  private func applyLiveActivityWatches(
    from oldBox: ReducerWatchBox<LiveActivityWatchedValues>,
    into state: inout State
  ) -> Effect<Action> {
    let old = oldBox.value
    var effects: [Effect<Action>] = []
    // Leaving Home ends a recording's without Home seeing it end.
    let hasDictationActivity = state.home?.dictationActivity != nil
    if old.hadDictationActivity != hasDictationActivity, old.hadDictationActivity, state.home == nil {
      let dictationLiveActivity = dictationLiveActivity
      effects.append(.run { _ in await dictationLiveActivity.update(nil, nil) })
    }
    return effects.isEmpty ? .none : .merge(effects)
  }
}
