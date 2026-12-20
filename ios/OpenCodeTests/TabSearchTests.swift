import Testing
@testable import OpenCode

struct SettingsSearchTests {
  @Test
  func termsMatchASettingAndItsSectionInAnyOrder() throws {
    let index = SettingsSearchIndex()
    let results = index.matches("  SeNdS   composer  ")
    let result = try #require(results.first)
    #expect(results.count == 1)
    #expect(result.page == .sessions)
    #expect(result.title == "Return Key Sends")
    #expect(result.breadcrumb == "Settings › Sessions › Composer")
    #expect(result.anchor != nil)
    #expect(index.matches("  \n").isEmpty)
    #expect(index.matches("No such setting").isEmpty)
  }

  @Test
  func nestedRowsUseTheirActualPageAndHaveDistinctDestinations() throws {
    let index = SettingsSearchIndex()
    let theme = try #require(index.matches("rose pine").first)
    #expect(theme.title == "Rosé Pine")
    #expect(theme.breadcrumb == "Settings › Appearance › Theme")
    #expect(theme.anchor == AppTheme.rosepine.id)
    let images = index.matches("storage images")
    #expect(images.map(\.breadcrumb) == ["Settings › Storage", "Settings › Storage › Auto-Remove"])
    #expect(Set(images.compactMap(\.anchor)).count == 2)
    #expect(index.matches("remove images").map(\.title) == ["Images"])
    #expect(index.matches("spotlight").map(\.breadcrumb) == ["Settings › Controls & Shortcuts › Siri & Shortcuts"])
    #expect(index.matches("troubleshooting").map(\.page) == [.troubleshooting])
  }

  @Test
  func hiddenPagesAndConditionalControlsAreNotOffered() {
    let index = SettingsSearchIndex()
    #expect(index.matches("model picker").isEmpty)
    #expect(SettingsSearchIndex(showsModels: true).matches("model picker").map(\.page) == [.models])
    #expect(index.matches("frame hitches").map(\.page) == [.performance])
    #expect(SettingsSearchIndex(isRecording: true).matches("frame hitches").isEmpty)
    #expect(index.matches("motion watch").isEmpty)
#if APP_STORE
    #expect(index.matches("experimental").isEmpty)
    #expect(index.matches("developer mode").isEmpty)
    #expect(index.matches("support").map(\.page) == [.diagnostics])
#else
    #expect(index.matches("playgrounds").isEmpty)
    let developer = SettingsSearchIndex(developerMode: true, internalBuild: true)
    #expect(developer.matches("motion watch").map(\.title) == ["Motion Watch"])
    for group in ExperimentalGroup.allCases {
      for feature in group.features {
        #expect(index.matches(feature.title).contains { $0.page == .experimental && $0.anchor == feature.id })
      }
    }
#endif
  }
}

struct UsageSearchTests {
  private func limit(_ id: String, _ label: String, window: String? = nil) -> OMPUsageLimit {
    .init(id: id, label: label, window: window, usedFraction: nil, resetsAt: nil, status: "ok")
  }

  private var usage: OMPUsage {
    OMPUsage(generatedAt: 0, reports: [
      .init(provider: "anthropic", plan: "Max", limits: [
        limit("short", "5 Hours", window: "rolling"), limit("week", "Weekly"), limit("sonnet", "Sonnet Only"),
      ]),
      .init(provider: "openai-codex", plan: "Pro", limits: [limit("5h", "5 Hours"), limit("week", "Weekly")]),
    ])
  }

  @Test
  func providersAndPlansKeepTheWholeReportWhileWindowsNarrowIt() {
    let usage = usage
    func search(_ query: String) -> [OMPUsageReport] {
      UsageSearch(query: query).reports(in: usage, forecast: nil)
    }
    #expect(search("  ") == usage.reports)
    #expect(search("cLaUdE") == [usage.reports[0]])
    #expect(search("Max") == [usage.reports[0]])
    #expect(search("openai") == [usage.reports[1]])
    #expect(search("weekly").flatMap(\.limits).map(\.id) == ["week", "week"])
    #expect(search("Pro WEEK").flatMap(\.limits).map(\.id) == ["week"])
    #expect(search("rolling").flatMap(\.limits).map(\.id) == ["short"])
    #expect(search("weekly rolling").isEmpty)
    #expect(search("missing").isEmpty)
  }

  @Test
  func matchesModelNamesAndIDsWithoutCrossingProvidersOrWindows() {
    let usage = usage
    let models = [
      OpenCodeModel(modelID: "claude-opus-4-5", providerID: "anthropic", name: "Claude Opus 4.5"),
      OpenCodeModel(modelID: "claude-sonnet", providerID: "anthropic", name: "Claude Sonnet"),
      OpenCodeModel(modelID: "gpt-5", providerID: "openai", name: "GPT 5"),
    ]
    func search(_ query: String) -> [OMPUsageReport] {
      UsageSearch(query: query, models: models).reports(in: usage, forecast: nil)
    }
    #expect(search("opus 4.5") == [usage.reports[0]])
    #expect(search("opus weekly").flatMap(\.limits).map(\.id) == ["week"])
    #expect(search("sonnet").flatMap(\.limits).map(\.id) == ["sonnet"])
    #expect(search("gpt-5") == [usage.reports[1]])
    #expect(search("codex opus").isEmpty)
  }

  @Test
  func matchesForecastLabelsAndRememberedModelsBeforeTheCatalogArrives() {
    let forecast = OMPUsageForecast(generatedAt: 0, providers: [
      .init(provider: "anthropic", label: "Subscription", windows: [.init(limitId: "short", label: "Burst")]),
    ])
    let remembered = ModelDisplayNames.Entry(providerID: "anthropic", key: "alpha", modelID: "v1", name: "Opus")
    let matches = UsageSearch(query: "Opus Burst", rememberedModels: [remembered]).reports(in: usage, forecast: forecast)
    #expect(matches.map(\.provider) == ["anthropic"])
    #expect(matches.flatMap(\.limits).map(\.id) == ["short"])
  }
}
