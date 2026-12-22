import Testing
@testable import Flyby

@Suite struct TelemetryRingTests {
    @Test(arguments: SystemThermalState.allCases)
    func thermalRingLightsOneSegmentPerStep(state: SystemThermalState) {
        let arcs = TelemetryRing.arcs(segments: 4, fraction: Double(state.step) / 4)

        #expect(arcs.count == 4)
        #expect(arcs.map(\.isLit) == (1...4).map { $0 <= state.step })
    }

    @Test func thermalStepsClimbFromNominalToCritical() {
        #expect([SystemThermalState.nominal, .fair, .serious, .critical].map(\.step) == [1, 2, 3, 4])
    }

    @Test func segmentsNeverTouch() {
        let arcs = TelemetryRing.arcs(segments: 4, fraction: 1)

        for (arc, next) in zip(arcs, arcs.dropFirst()) {
            #expect(arc.start < arc.end)
            #expect(arc.end < next.start)
        }
        #expect(arcs.last!.end < 1 + arcs.first!.start)
    }
}
