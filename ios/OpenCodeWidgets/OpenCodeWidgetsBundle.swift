import SwiftUI
import WidgetKit

@main
struct OpenCodeWidgetsBundle: WidgetBundle {
  var body: some Widget {
    OpenSessionControl()
    NewSessionControl()
    DictationLiveActivity()
  }
}
