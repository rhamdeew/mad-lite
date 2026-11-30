import Testing
@testable import MacAutoDiag

@MainActor @Suite struct AppModelMessageTests {
    /// The alert closes by writing `false`; with a constant binding the message stayed set.
    @Test func closingAnAlertClearsItsMessage() {
        let model = AppModel()
        model.errorMessage = "сбой"
        model.infoMessage = "готово"
        #expect(model.errorShown && model.infoShown)
        model.errorShown = false
        #expect(model.errorMessage == nil && model.infoMessage == "готово")
        model.infoShown = false
        #expect(model.infoMessage == nil)
    }
}
