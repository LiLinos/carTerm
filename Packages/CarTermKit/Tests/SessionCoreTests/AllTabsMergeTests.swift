import Foundation
import Testing
@testable import SessionCore

@Suite struct AllTabsMergeTests {
    @Test func precedenceMatchesWebMerge() {
        let id = "3F2504E0-4F89-41D3-9A0C-0305E82C3301"
        // Online beats offline even when offline has higher times.
        let offline = AllTabsMerge.Input(id: id, title: "old", serviceKey: "s1", serviceID: "zzzz", serviceName: "S1", reach: .offline, origin: .known, times: 9)
        let online = AllTabsMerge.Input(id: id.lowercased(), title: "live", serviceKey: "s2", serviceID: "aaaa", serviceName: "S2", reach: .online, origin: .watched, times: 1)
        let r1 = AllTabsMerge.merge([offline, online])
        #expect(r1.all.count == 1)
        #expect(r1.all[0].serviceKey == "s2" && r1.all[0].title == "live")

        // Same reach: higher times wins.
        let t1 = AllTabsMerge.Input(id: id, title: "before", serviceKey: "s1", serviceID: "zzzz", serviceName: "S1", reach: .online, origin: .watched, times: 1)
        let t2 = AllTabsMerge.Input(id: id, title: "after", serviceKey: "s2", serviceID: "aaaa", serviceName: "S2", reach: .online, origin: .watched, times: 2)
        let r2 = AllTabsMerge.merge([t1, t2])
        #expect(r2.all.count == 1 && r2.all[0].serviceKey == "s2" && r2.all[0].times == 2)

        // Same reach and times: lexicographically larger serviceID wins.
        let a = AllTabsMerge.Input(id: id, title: "a", serviceKey: "s1", serviceID: "1111", serviceName: "S1", reach: .online, origin: .watched, times: 2)
        let b = AllTabsMerge.Input(id: id, title: "b", serviceKey: "s2", serviceID: "9999", serviceName: "S2", reach: .online, origin: .watched, times: 2)
        let r3 = AllTabsMerge.merge([a, b])
        #expect(r3.all.count == 1 && r3.all[0].serviceKey == "s2")
    }

    @Test func foldsMacWindowWithKeeperWatchAndClearsShownElsewhere() {
        let id = "11111111-1111-4111-8111-111111111111"
        let remoteWatch = AllTabsMerge.Input(
            id: id, title: "remote-title", host: "gpu", serviceKey: "nas", serviceID: "svc-nas", serviceName: "nas",
            reach: .online, origin: .watched, state: .working, shown: true, readOnly: true, hangs: .kept, times: 1
        )
        let macWin = AllTabsMerge.Input(
            id: id.uppercased(), title: "My Custom Tab", host: "gpu", serviceKey: "nas", serviceID: "svc-nas", serviceName: "nas",
            reach: .online, origin: .macWindow, shownInMacWindow: true, isOnScreen: true, named: true
        )
        let r = AllTabsMerge.merge([remoteWatch, macWin])
        #expect(r.all.count == 1)
        let tab = r.all[0]
        #expect(tab.shownInMacWindow == true)
        #expect(tab.isOpenInVisibleWindow == true)
        #expect(tab.shownElsewhere == false)
        #expect(tab.title == "My Custom Tab")
        #expect(tab.named == true)
        #expect(tab.readOnly == true)
        #expect(tab.hangs == .kept)
    }

    @Test func takenStubDoesNotShadowLiveRemoteAndPreservesShownElsewhere() {
        let id = "22222222-2222-4222-8222-222222222222"
        let takenStub = AllTabsMerge.Input(
            id: id, title: "stale", serviceKey: "nas", serviceID: "svc-nas", serviceName: "nas",
            reach: .online, origin: .macWindow, shownInMacWindow: true, isTakenStub: true
        )
        let liveRemote = AllTabsMerge.Input(
            id: id, title: "active-on-other-mac", serviceKey: "nas", serviceID: "svc-nas", serviceName: "nas",
            reach: .online, origin: .watched, shown: true
        )
        let r = AllTabsMerge.merge([takenStub, liveRemote])
        #expect(r.all.count == 1)
        #expect(r.all[0].shownInMacWindow == false)
        #expect(r.all[0].shownElsewhere == true)
        #expect(r.all[0].title == "active-on-other-mac")
    }

    @Test func excludesClosingAndPendingEndIDs() {
        let closing = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
        let pending = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
        let kept = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
        let items = [closing, pending, kept].map {
            AllTabsMerge.Input(id: $0, title: $0, serviceKey: "nas", serviceID: "svc-nas", serviceName: "nas", reach: .online, origin: .watched)
        }
        let r = AllTabsMerge.merge(items, closingIDs: [closing.uppercased()], pendingEndIDs: [pending])
        #expect(r.all.map(\.id) == [kept])
    }

    @Test func flatListOrdersWaitingThenUnshownThenShownThenOffline() {
        let t0 = Date(timeIntervalSince1970: 1000)
        let t1 = Date(timeIntervalSince1970: 2000)
        let waitEarly = AllTabsMerge.Input(id: "w1", title: "wait-early", serviceKey: "nas", serviceID: "s1", serviceName: "nas", reach: .online, origin: .watched, state: .blocked, waitingSince: t0)
        let waitLate = AllTabsMerge.Input(id: "w2", title: "wait-late", serviceKey: "pc", serviceID: "s2", serviceName: "pc", reach: .online, origin: .watched, state: .blocked, waitingSince: t1)
        let openInMac = AllTabsMerge.Input(id: "m1", title: "open", serviceKey: "mac", serviceID: "s0", serviceName: "Mac", reach: .online, origin: .macWindow, started: t0, shownInMacWindow: true)
        let remoteUnshown = AllTabsMerge.Input(id: "r1", title: "remote", serviceKey: "nas", serviceID: "s1", serviceName: "nas", reach: .online, origin: .watched, started: t1)
        let offlineTab = AllTabsMerge.Input(id: "o1", title: "offline", serviceKey: "pc-off", serviceID: "s3", serviceName: "PC", reach: .offline, awaySince: t0, origin: .known, hangs: .tmux)

        let r = AllTabsMerge.merge([openInMac, waitLate, offlineTab, remoteUnshown, waitEarly])
        #expect(r.waiting.map(\.id) == ["w1", "w2"])
        #expect(r.online.map(\.id) == ["r1", "m1"])
        #expect(r.offline.count == 1 && r.offline[0].tabs.map(\.id) == ["o1"])
        #expect(r.offline[0].tabs[0].hangs == .tmux)
    }
}
