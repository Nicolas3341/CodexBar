import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

struct WidgetPlanNameCompatibilityTests {
    @Test
    func `snapshots without a plan name decode with no plan`() throws {
        let data = Data(#"""
        {
          "entries": [{
            "provider": "codex", "updatedAt": "2025-12-20T12:00:00Z",
            "primary": {"usedPercent": 25}, "dailyUsage": []
          }],
          "generatedAt": "2025-12-20T12:00:00Z"
        }
        """#.utf8)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let snapshot = try decoder.decode(WidgetSnapshot.self, from: data)

        #expect(snapshot.entries.first?.planName == nil)
    }

    @Test
    func `plan name survives a snapshot round trip`() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let snapshot = WidgetSnapshot(
            entries: [
                WidgetSnapshot.ProviderEntry(
                    provider: .codex,
                    updatedAt: now,
                    primary: nil,
                    secondary: nil,
                    planName: "Plus"),
            ],
            enabledProviders: [.codex],
            generatedAt: now)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(WidgetSnapshot.self, from: WidgetSnapshotStore.encodedData(snapshot))

        #expect(decoded.entries.first?.planName == "Plus")
    }
}

@Suite(.serialized, ProviderTransportRegressionFixtures())
@MainActor
struct WidgetPlanNameSnapshotTests {
    @Test
    func `widget snapshot carries the plan label of each provider`() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let root = ProviderTransportRegressionFixtures.root.appendingPathComponent(UUID().uuidString)
        let environment = ["HOME": root.path, "CODEX_HOME": root.appendingPathComponent("codex").path]
        let settings = testSettingsStore(
            suiteName: "WidgetPlanNameSnapshotTests-\(UUID().uuidString)",
            userDefaults: InMemoryUserDefaults(),
            config: testConfigWithAllProvidersDisabled())
        settings._test_codexReconciliationEnvironment = environment
        settings.statusChecksEnabled = false
        settings.refreshFrequency = .manual
        enableTestProviders([.codex, .claude, .openrouter], settings: settings)
        let store = UsageStore(
            fetcher: UsageFetcher(environment: environment),
            browserDetection: BrowserDetection(homeDirectory: root.path, fileExists: { _ in false }),
            settings: settings,
            historicalUsageHistoryStore: HistoricalUsageHistoryStore(fileURL: root
                .appendingPathComponent("history.json")),
            planUtilizationHistoryStore: PlanUtilizationHistoryStore(directoryURL: nil),
            startupBehavior: .testing,
            environmentBase: environment,
            widgetSnapshotURL: root.appendingPathComponent("widget.json"),
            widgetTimelineReloader: {})

        func usage(_ provider: UsageProvider, loginMethod: String) -> UsageSnapshot {
            UsageSnapshot(
                primary: RateWindow(usedPercent: 10, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
                secondary: nil,
                updatedAt: now,
                identity: ProviderIdentitySnapshot(
                    providerID: provider.instanceID,
                    accountEmail: nil,
                    accountOrganization: nil,
                    loginMethod: loginMethod))
        }
        store._setSnapshotForTesting(usage(.codex, loginMethod: "plus"), provider: .codex)
        store._setSnapshotForTesting(usage(.claude, loginMethod: "Claude Max 20x"), provider: .claude)
        store._setSnapshotForTesting(usage(.openrouter, loginMethod: "Balance: $9.01"), provider: .openrouter)

        var widgetSnapshots: [WidgetSnapshot] = []
        store._test_widgetSnapshotSaveOverride = { widgetSnapshots.append($0) }
        defer { store._test_widgetSnapshotSaveOverride = nil }

        store.persistWidgetSnapshot(reason: "widget-plan-name-test")
        await store.widgetSnapshotPersistTask?.value

        let entries = try #require(widgetSnapshots.last?.entries)
        #expect(entries.first { $0.provider == .codex }?.planName == "Plus")
        #expect(entries.first { $0.provider == .claude }?.planName == "Max 20x")
        // Balance providers keep the balance as their headline instead of repeating it as a plan.
        #expect(entries.first { $0.provider == .openrouter }?.planName == nil)
    }
}
