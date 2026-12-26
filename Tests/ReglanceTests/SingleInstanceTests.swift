import Foundation
import Testing
@testable import Reglance

@Suite struct SingleInstanceTests {
    private func instance(_ pid: pid_t, _ version: String?, at seconds: TimeInterval) -> SingleInstance.Instance {
        .init(pid: pid, version: version.flatMap(AppVersion.init), launched: Date(timeIntervalSince1970: seconds))
    }

    @Test func theNewerVersionStaysWhicheverStartedFirst() {
        let old = instance(1, "0.9.0", at: 0), new = instance(2, "0.11.3", at: 5)
        #expect(SingleInstance.winner(over: new, among: [old]) == nil)
        #expect(SingleInstance.winner(over: old, among: [new]) == new)
    }

    @Test func theFirstOfTwoEqualCopiesStays() {
        let first = instance(9, "0.11.3", at: 0), second = instance(2, "0.11.3", at: 5)
        #expect(SingleInstance.winner(over: first, among: [second]) == nil)
        #expect(SingleInstance.winner(over: second, among: [first]) == first)
    }

    @Test func copiesThatStartTogetherAgreeOnExactlyOne() {
        let copies = [instance(3, "0.11.3", at: 0), instance(1, "0.11.3", at: 0), instance(2, nil, at: 0)]
        let staying = copies.filter { copy in
            SingleInstance.winner(over: copy, among: copies.filter { $0 != copy }) == nil
        }
        #expect(staying == [copies[1]])
        #expect(SingleInstance.winner(over: copies[2], among: [copies[0], copies[1]]) == copies[1])
    }
}
