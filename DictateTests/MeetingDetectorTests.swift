import Foundation
import Testing

@testable import Dictate

struct MeetCallTests {
    private func page(_ url: String? = nil, title: String? = nil, app: String = "com.google.Chrome") -> FrontPage {
        FrontPage(bundleID: app, title: title, url: url.flatMap(URL.init(string:)))
    }

    @Test func aMeetingURLGivesItsCode() {
        #expect(MeetCall.code(in: page("https://meet.google.com/abc-defg-hij")) == "abc-defg-hij")
        #expect(MeetCall.code(in: page("https://meet.google.com/abc-defg-hij?authuser=1&pli=1")) == "abc-defg-hij")
    }

    /// Meet's home, its landing page and other Google pages are not a call.
    @Test func otherPagesAreNotACall() {
        #expect(MeetCall.code(in: page("https://meet.google.com/")) == nil)
        #expect(MeetCall.code(in: page("https://meet.google.com/landing")) == nil)
        #expect(MeetCall.code(in: page("https://mail.google.com/mail/u/0/#inbox")) == nil)
        #expect(MeetCall.code(in: page("https://example.com/abc-defg-hij")) == nil)
    }

    /// Chrome exposes the URL only on the web area holding the focus, which a
    /// call often lacks: the tab's title names the meeting too.
    @Test func theWindowTitleGivesTheCodeWithoutAURL() {
        #expect(MeetCall.code(in: page(title: "Meet - abc-defg-hij - Google Chrome")) == "abc-defg-hij")
        #expect(MeetCall.code(in: page(title: "Meet – abc-defg-hij")) == "abc-defg-hij")
    }

    @Test func aTitleWithoutMeetIsNotACall() {
        #expect(MeetCall.code(in: page(title: "Ticket abc-defg-hij - Jira")) == nil)
        #expect(MeetCall.code(in: page(title: "Google Meet")) == nil)
    }

    @Test func onlyBrowsersCount() {
        #expect(MeetCall.code(in: page(title: "Meet - abc-defg-hij", app: "com.apple.Notes")) == nil)
        #expect(MeetCall.code(in: page(title: "Meet - abc-defg-hij", app: "com.apple.Safari")) == "abc-defg-hij")
        // A Meet web app installed from Chrome runs under its own bundle.
        #expect(MeetCall.isBrowser("com.google.Chrome.app.kjgfgldnnfoeklkmfkjfagphfepbbdan"))
    }
}

@MainActor
final class FakePageReader: FrontPageReading {
    var page: FrontPage?
    func frontPage() async -> FrontPage? { page }
}

@MainActor
struct MeetingDetectorTests {
    private let call = FrontPage(bundleID: "com.google.Chrome", title: "Meet - abc-defg-hij", url: nil)
    private let other = FrontPage(bundleID: "com.google.Chrome", title: "Inbox - Gmail", url: nil)

    private func makeDetector(recording: Bool = false) -> (MeetingDetector, FakePageReader) {
        let reader = FakePageReader()
        let detector = MeetingDetector(reader: reader, isRecording: { recording })
        return (detector, reader)
    }

    @Test func aCallInFrontIsOffered() async {
        let (detector, reader) = makeDetector()
        reader.page = call
        await detector.check()
        #expect(detector.offer == "abc-defg-hij")
    }

    @Test func theOfferGoesWhenTheCallLeavesTheFront() async {
        let (detector, reader) = makeDetector()
        reader.page = call
        await detector.check()
        reader.page = other
        await detector.check()
        #expect(detector.offer == nil)
    }

    /// Answered once, a call is not offered again, even after another tab.
    @Test func aDismissedCallIsNotOfferedAgain() async {
        let (detector, reader) = makeDetector()
        reader.page = call
        await detector.check()
        detector.dismiss()
        #expect(detector.offer == nil)
        reader.page = other
        await detector.check()
        reader.page = call
        await detector.check()
        #expect(detector.offer == nil)
    }

    @Test func anAcceptedCallIsNotOfferedAgain() async {
        let (detector, reader) = makeDetector()
        reader.page = call
        await detector.check()
        #expect(detector.accept() == "abc-defg-hij")
        await detector.check()
        #expect(detector.offer == nil)
    }

    @Test func nothingIsOfferedWhileRecording() async {
        let (detector, reader) = makeDetector(recording: true)
        reader.page = call
        await detector.check()
        #expect(detector.offer == nil)
    }

    @Test func anotherCallIsOfferedAfterADismissedOne() async {
        let (detector, reader) = makeDetector()
        reader.page = call
        await detector.check()
        detector.dismiss()
        reader.page = FrontPage(bundleID: "com.google.Chrome", title: "Meet - xyz-abcd-efg", url: nil)
        await detector.check()
        #expect(detector.offer == "xyz-abcd-efg")
    }
}
