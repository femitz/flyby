import Foundation
import Testing
@testable import Flyby

@Suite struct PanelNavigationTests {
    @Test func goingBackClimbsOnePageAtATime() {
        let state = PanelState()
        state.page = .appPicker(profileID: UUID())

        #expect(state.goBack())
        #expect(state.page == .dockProfiles)
        #expect(state.goBack())
        #expect(state.page == .preferences)
        #expect(state.goBack())
        #expect(state.page == .main)
    }

    @Test func thereIsNothingAboveTheMainPage() {
        let state = PanelState()
        #expect(!state.goBack())
        #expect(state.page == .main)
    }
}
