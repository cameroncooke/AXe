import Testing
@testable import AXe

@Suite("Connection set-up log")
struct ConnectionSetUpLogTests {
    @Test func aBatchReadsTheLogOnlyWhenAStepSendsKeys() {
        #expect(ConnectionSetUpLog.sendsKeys(["tap -x 1 -y 2", "type 'hello'"]))
        #expect(ConnectionSetUpLog.sendsKeys(["key 40"]))
        #expect(ConnectionSetUpLog.sendsKeys(["sleep 0.2", "key-sequence --keycodes 4,5"]))
        #expect(ConnectionSetUpLog.sendsKeys(["key-combo --modifiers 227 --key 4"]))
        #expect(ConnectionSetUpLog.sendsKeys(["\ttype 'indented'"]))
    }

    @Test func aBatchOfTouchesAndButtonsStartsNoReader() {
        #expect(!ConnectionSetUpLog.sendsKeys([]))
        #expect(!ConnectionSetUpLog.sendsKeys([
            "tap --label type", "sleep 0.2", "swipe --start-x 1 --start-y 2 --end-x 3 --end-y 4",
            "button home", "touch -x 1 -y 2 --down --up", "gesture scroll-up", "draw --points 1,2,3,4",
        ]))
        // A step the batch will reject is not a reason to read the log.
        #expect(!ConnectionSetUpLog.sendsKeys(["typed 'x'"]))
    }
}
