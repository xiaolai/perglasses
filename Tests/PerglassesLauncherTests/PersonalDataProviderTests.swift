import Foundation
import Testing
@testable import PerglassesLauncher

@Suite struct PersonalDataProviderTests {
    private static func makeDate(year: Int, month: Int, day: Int, hour: Int, minute: Int = 0) -> Date {
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        return Calendar.current.date(from: comps)!
    }

    @Test func meetingJoinURLExtractionCoversAllMajorProvidersAndRejectsUnsafeSchemes() {
        let cases: [(String, MeetingProvider, String)] = [
            ("Join Zoom: https://us06web.zoom.us/j/89214402910?pwd=abc.", .zoom, "https://us06web.zoom.us/j/89214402910?pwd=abc"),
            ("App link zoommtg://zoom.us/join?confno=123456", .zoom, "zoommtg://zoom.us/join?confno=123456"),
            ("Google Meet (https://meet.google.com/abc-defg-hij), see you there!", .googleMeet, "https://meet.google.com/abc-defg-hij"),
            ("Teams call: https://teams.microsoft.com/l/meetup-join/19%3ameeting_xyz/0", .microsoftTeams, "https://teams.microsoft.com/l/meetup-join/19%3ameeting_xyz/0"),
            ("Cisco Webex: https://acme.webex.com/meet/alex.chen;", .webex, "https://acme.webex.com/meet/alex.chen"),
            ("飞书会议链接：https://vc.feishu.cn/j/123456789。", .feishu, "https://vc.feishu.cn/j/123456789"),
            ("Lark VC: https://vc.larksuite.com/j/987654321", .lark, "https://vc.larksuite.com/j/987654321"),
            ("腾讯会议：https://meeting.tencent.com/dm/9xK4mN2qP8）", .tencentMeeting, "https://meeting.tencent.com/dm/9xK4mN2qP8"),
            ("VooV Meeting: https://voovmeeting.com/s/abcdef123", .tencentMeeting, "https://voovmeeting.com/s/abcdef123"),
            ("钉钉会议 https://meeting.dingtalk.com/j/room42", .dingTalk, "https://meeting.dingtalk.com/j/room42"),
            ("Apple call: https://facetime.apple.com/join#v=1&p=abc", .faceTime, "https://facetime.apple.com/join#v=1&p=abc"),
        ]

        for (input, expectedProvider, expectedURL) in cases {
            let link = MeetingLinkExtractor.extract(from: [input])
            #expect(link?.provider == expectedProvider, "Failed provider for \(input)")
            #expect(link?.url.absoluteString == expectedURL, "Failed cleaned URL for \(input)")
        }

        // Reject non-meeting URLs & unsafe schemes
        #expect(MeetingLinkExtractor.extract(from: ["https://example.com/docs/meeting"]) == nil)
        #expect(MeetingLinkExtractor.extract(from: ["javascript:alert(1)"]) == nil)
        #expect(MeetingLinkExtractor.extract(from: ["file:///tmp/zoom.us/j/123"]) == nil)
    }

    @Test func contactsMultilingualMatchingCoversPinyinChoseongDiacriticsEmailAndPhoneDigits() {
        let index = ContactsIndex(enabled: false)
        index.loadFixtures([
            ContactRecord(
                id: "fixture:c1",
                displayName: "林清雅",
                nickname: "Qingya",
                organization: "Perglasses Labs",
                jobTitle: "Design Engineer",
                emails: [ContactLabeledValue(label: "Work", value: "qingya@perglasses.example")],
                phones: [ContactLabeledValue(label: "Mobile", value: "+1 (415) 555-0192")]
            ),
            ContactRecord(
                id: "fixture:c2",
                displayName: "François Müller",
                organization: "Zürich Studio",
                emails: [ContactLabeledValue(label: "Work", value: "francois@zurich.example")],
                phones: [ContactLabeledValue(label: "Work", value: "+41 44 555 0140")]
            ),
            ContactRecord(
                id: "fixture:c3",
                displayName: "김민수",
                organization: "Seoul AI",
                emails: [ContactLabeledValue(label: "Work", value: "minsu@seoul.example")],
                phones: [ContactLabeledValue(label: "Mobile", value: "+82 10-5555-8821")]
            ),
        ])

        // Chinese Pinyin full + initials + direct Han
        #expect(index.match("linqingya").first?.id == "fixture:c1")
        #expect(index.match("lqy").first?.id == "fixture:c1")
        #expect(index.match("林清雅").first?.id == "fixture:c1")

        // Latin diacritics folding
        #expect(index.match("francois muller").first?.id == "fixture:c2")
        #expect(index.match("zurich").first?.id == "fixture:c2")

        // Korean Hangul Choseong
        #expect(index.match("ㄱㅁㅅ").first?.id == "fixture:c3")

        // Email & phone digits matching
        #expect(index.match("qingya@perglasses").first?.id == "fixture:c1")
        #expect(index.match("4155550192").first?.id == "fixture:c1")
        #expect(index.match("0192").first?.id == "fixture:c1")

        // Quick action URLs & initials
        let lin = index.match("lqy").first
        #expect(lin?.initials == "清雅")
        #expect(lin?.mailtoURL?.absoluteString == "mailto:qingya@perglasses.example")
        #expect(lin?.faceTimeURL?.scheme == "facetime")
        #expect(lin?.messagesURL?.scheme == "sms")
        #expect(index.match("francois").first?.initials == "FM")
    }

    @Test func calendarEventsMatchTitlesIntentsAndRankSoonestMeetingsFirst() {
        let now = Self.makeDate(year: 2026, month: 12, day: 13, hour: 14, minute: 0)
        let index = CalendarRemindersIndex(calendarEnabled: false, remindersEnabled: false)

        let endedEvent = CalendarEventRecord(
            id: "ev-past",
            title: "Morning Standup",
            startDate: now.addingTimeInterval(-3 * 3600),
            endDate: now.addingTimeInterval(-2 * 3600),
            calendarTitle: "Work"
        )
        let soonZoom = CalendarEventRecord(
            id: "ev-soon",
            title: "Spotlight Parity Review",
            startDate: now.addingTimeInterval(30 * 60),
            endDate: now.addingTimeInterval(90 * 60),
            notes: "Join at https://us06web.zoom.us/j/1122334455",
            calendarTitle: "Work"
        )
        let laterTencent = CalendarEventRecord(
            id: "ev-later",
            title: "周会同步",
            startDate: now.addingTimeInterval(25 * 3600),
            endDate: now.addingTimeInterval(26 * 3600),
            location: "https://meeting.tencent.com/dm/abc123XYZ",
            calendarTitle: "Team"
        )
        index.loadCalendarFixtures([endedEvent, laterTencent, soonZoom])

        // Ended events (>15m ago) are excluded
        #expect(index.matchEvents("Morning Standup", now: now).isEmpty)

        // Meeting link extraction & ranking
        let zoomMatches = index.matchEvents("spotlight", now: now)
        #expect(zoomMatches.first?.id == "ev-soon")
        #expect(zoomMatches.first?.meetingLink?.provider == .zoom)
        #expect(zoomMatches.first?.rowSubtitle(relativeTo: now).contains("Zoom") == true)

        // Multilingual Chinese Pinyin match
        let cnMatches = index.matchEvents("zhouhui", now: now)
        #expect(cnMatches.first?.id == "ev-later")
        #expect(cnMatches.first?.meetingLink?.provider == .tencentMeeting)

        // Intent keywords ("today", "join", "日程")
        #expect(index.matchEvents("today", now: now).map(\.id) == ["ev-soon"])
        #expect(index.matchEvents("join", now: now).map(\.id) == ["ev-soon", "ev-later"])
        #expect(index.matchEvents("日程", now: now).count == 2)
    }

    @Test func remindersMatchCompleteAndParseInlineQuickReminderCommands() {
        let now = Self.makeDate(year: 2026, month: 12, day: 13, hour: 10, minute: 0)
        let index = CalendarRemindersIndex(calendarEnabled: false, remindersEnabled: false)
        index.loadReminderFixtures([
            ReminderRecord(id: "r1", title: "Buy espresso beans", listTitle: "Groceries"),
            ReminderRecord(id: "r2", title: "提交季度报告", listTitle: "Work"),
        ])

        #expect(index.matchReminders("espresso").first?.id == "r1")
        #expect(index.matchReminders("jidu").first?.id == "r2")
        #expect(index.matchReminders("reminders").count == 2)

        // Toggle complete updates fixture store and excludes completed item from open search
        let toggled = index.toggleReminderCompleted(id: "r1")
        if case let .success(updated) = toggled {
            #expect(updated.isCompleted == true)
        } else {
            Issue.record("Expected toggleReminderCompleted to succeed in fixture mode")
        }
        #expect(index.matchReminders("espresso").isEmpty)

        // Quick reminder parser (English + Chinese + optional tomorrow/today)
        let cmd1 = CalendarRemindersIndex.parseQuickReminder("remind me to call dentist tomorrow", now: now)
        #expect(cmd1?.title == "call dentist")
        #expect(cmd1?.dueDate != nil)

        let cmd2 = CalendarRemindersIndex.parseQuickReminder("remind ship Wave 2", now: now)
        #expect(cmd2?.title == "ship Wave 2")
        #expect(cmd2?.dueDate == nil)

        let cmd3 = CalendarRemindersIndex.parseQuickReminder("提醒 整理会议纪要", now: now)
        #expect(cmd3?.title == "整理会议纪要")

        #expect(CalendarRemindersIndex.parseQuickReminder("remind   ", now: now) == nil)
        #expect(CalendarRemindersIndex.parseQuickReminder("reminders", now: now) == nil)

        // Creating a reminder adds it to searchable reminders immediately
        let created = index.createReminder(title: "Review PR #42")
        if case let .success(rec) = created {
            #expect(rec.title == "Review PR #42")
        } else {
            Issue.record("Expected createReminder to succeed in fixture mode")
        }
        #expect(index.matchReminders("Review PR").count == 1)
    }

    @Test func providersStayStrictlyOptInWithZeroTCCWhenDisabled() {
        let contacts = ContactsIndex(enabled: false)
        let calRem = CalendarRemindersIndex(calendarEnabled: false, remindersEnabled: false)

        #expect(contacts.isEnabled == false)
        #expect(calRem.isCalendarEnabled == false)
        #expect(calRem.isRemindersEnabled == false)

        // Refresh calls are instant no-ops when disabled (never trigger macOS TCC)
        contacts.refreshIfEnabled(force: true)
        calRem.refreshCalendarIfEnabled(force: true)
        calRem.refreshRemindersIfEnabled(force: true)

        #expect(contacts.match("alice").isEmpty)
        #expect(calRem.matchEvents("today").isEmpty)
        #expect(calRem.matchReminders("todo").isEmpty)

        // Reminder actions fail safely with .disabled when off
        if case .failure(.disabled) = calRem.createReminder(title: "Test") {
            // expected
        } else {
            Issue.record("Expected createReminder to return .failure(.disabled) when Reminders is disabled")
        }
    }
}
