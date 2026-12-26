import Testing
@testable import FlashCore

@Suite struct FidoTouchTests {
    let start = ContinuousClock.now

    @Test func frequentKeepalivesRefreshOneRequest() {
        var touch = FidoTouch()
        #expect(!touch.isPending(at: start))
        #expect(touch.keepalive(at: start) == .started)
        #expect(touch.keepalive(at: start + .seconds(4)) == .continued)
        #expect(touch.isPending(at: start + .seconds(8)))
        #expect(touch.keepalive(at: start + .seconds(8)) == .continued)
    }

    @Test func freshRequestAfterSilenceReplacesTheOldAlertBeforeTheLedgerCheck() {
        var touch = FidoTouch()
        #expect(touch.keepalive(at: start) == .started)
        #expect(!touch.isPending(at: start + .seconds(5)))
        #expect(touch.keepalive(at: start + .seconds(5)) == .replaced)
        #expect(touch.keepalive(at: start + .seconds(11)) == .replaced)
        #expect(touch.keepalive(at: start + .seconds(12)) == .continued)
    }

    @Test func explicitEndAllowsImmediateNewRequest() {
        var touch = FidoTouch()
        #expect(touch.keepalive(at: start) == .started)
        let ended = touch.end()
        let endedTwice = touch.end()
        #expect(ended && !endedTwice)
        #expect(!touch.isPending(at: start))
        #expect(touch.keepalive(at: start) == .started)
    }
}
