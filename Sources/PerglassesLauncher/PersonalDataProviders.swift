import Foundation
import PerglassesCore
#if canImport(Contacts)
import Contacts
#endif
#if canImport(EventKit)
import EventKit
#endif

// MARK: - Authorization Status (Zero-Prompt Read + Opt-In Request)

/// Normalized TCC authorization status for opt-in Apple personal data stores.
public enum PersonalDataAuthorizationStatus: String, Equatable, Sendable {
    case notRequested
    case authorized
    case denied
    case restricted

    public var label: String {
        switch self {
        case .notRequested: "Not Requested"
        case .authorized: "Granted"
        case .denied: "Denied"
        case .restricted: "Restricted"
        }
    }

    public var isGranted: Bool { self == .authorized }
    public var isBlocked: Bool { self == .denied || self == .restricted }
}

// MARK: - Shared Multilingual Field Matcher

enum PersonalDataMatcher {
    static func score(
        query: MultilingualSearchNormalizer.PreparedQuery,
        keys: MultilingualSearchNormalizer.CombinedSearchKeys
    ) -> Double? {
        let q = query.folded
        let qc = query.compact
        guard !q.isEmpty else { return nil }

        var best: Double?
        func consider(_ score: Double) {
            if best == nil || score > best! { best = score }
        }

        // 1. Korean Hangul Choseong initial-consonant queries
        if query.isChoseongOnly, !query.choseong.isEmpty {
            let qCho = query.choseong
            for cho in keys.hangulChoseongs {
                if cho == qCho {
                    consider(112)
                } else if cho.hasPrefix(qCho) {
                    consider(98 - Double(cho.count - qCho.count) * 0.2)
                } else if cho.contains(qCho) {
                    consider(82 - Double(cho.count - qCho.count) * 0.2)
                }
            }
            if let best { return best }
        }

        // 2. Primary display title/name
        if keys.primaryFolded == q || (!qc.isEmpty && keys.primaryCompact == qc) {
            consider(120)
        } else if keys.primaryFolded.hasPrefix(q) {
            consider(102 - Double(keys.primaryFolded.count - q.count) * 0.1)
        } else if !qc.isEmpty && keys.primaryCompact.hasPrefix(qc) {
            consider(100 - Double(keys.primaryCompact.count - qc.count) * 0.1)
        }

        // 3. All folded & compact aliases (exact / prefix / word boundary / contains)
        for folded in keys.foldedNames {
            if folded == q {
                consider(114)
            } else if folded.hasPrefix(q) {
                consider(96 - Double(folded.count - q.count) * 0.1)
            } else if folded.contains(" " + q) || folded.contains("/" + q) || folded.contains("." + q) {
                consider(84)
            } else if folded.contains(q) {
                consider(72)
            }
        }
        if !qc.isEmpty {
            for compact in keys.compactNames {
                if compact == qc {
                    consider(112)
                } else if compact.hasPrefix(qc) {
                    consider(94 - Double(compact.count - qc.count) * 0.1)
                } else if qc.count >= 3, compact.contains(qc) {
                    consider(68)
                }
            }
        }

        // 4. Transliterated Latin forms (Pinyin, Japanese Romaji, Korean Revised Romanization) & initials
        if query.isASCIIAlphaNumeric {
            for latin in keys.latinCompact {
                if latin == qc {
                    consider(96)
                } else if latin.hasPrefix(qc) {
                    consider(89 - Double(latin.count - qc.count) * 0.1)
                } else if qc.count >= 3, latin.contains(qc) {
                    consider(70)
                }
            }
            for spaced in keys.latinSpaced {
                if spaced == q {
                    consider(95)
                } else if spaced.hasPrefix(q) {
                    consider(88 - Double(spaced.count - q.count) * 0.1)
                } else if spaced.contains(" " + q) {
                    consider(80)
                }
            }
            if qc.count >= 2 {
                for initials in keys.initials {
                    if initials == qc {
                        consider(91)
                    } else if initials.hasPrefix(qc) {
                        consider(83 - Double(initials.count - qc.count) * 0.2)
                    }
                }
            }
        }

        // 5. Multi-token AND match (e.g. "alice acme", "github swift")
        let tokens = q.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        if tokens.count >= 2 {
            let haystack = (keys.foldedNames + keys.latinSpaced + keys.latinCompact).joined(separator: " ")
            if tokens.allSatisfy({ haystack.contains($0) }) {
                consider(86)
            }
        }

        return best
    }
}

// MARK: - Contacts Model & Opt-In Index

public struct ContactLabeledValue: Equatable, Hashable, Sendable {
    public let label: String
    public let value: String

    public init(label: String, value: String) {
        self.label = label
        self.value = value
    }
}

public struct ContactRecord: Identifiable, Equatable, Sendable {
    public let id: String
    public let displayName: String
    public let nickname: String?
    public let organization: String?
    public let jobTitle: String?
    public let emails: [ContactLabeledValue]
    public let phones: [ContactLabeledValue]
    public let thumbnailData: Data?
    public let initials: String
    public let searchKeys: MultilingualSearchNormalizer.CombinedSearchKeys
    public let phoneDigits: [String]

    public var primaryEmail: String? { emails.first?.value }
    public var primaryPhone: String? { phones.first?.value }

    public var primarySubtitle: String {
        var parts: [String] = []
        if let phone = primaryPhone, !phone.isEmpty {
            parts.append(phone)
        }
        if let email = primaryEmail, !email.isEmpty {
            parts.append(email)
        }
        if parts.isEmpty, let org = organization, !org.isEmpty {
            parts.append(org)
        }
        return parts.joined(separator: " · ")
    }

    public var contactsAppURL: URL? {
        guard !id.isEmpty, !id.hasPrefix("fixture:") else { return nil }
        let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        return URL(string: "addressbook://\(encoded)")
    }

    public var mailtoURL: URL? {
        guard let email = primaryEmail, !email.isEmpty else { return nil }
        var comps = URLComponents()
        comps.scheme = "mailto"
        comps.path = email
        return comps.url
    }

    public var faceTimeURL: URL? {
        guard let target = primaryPhone ?? primaryEmail, !target.isEmpty else { return nil }
        let cleaned = target.replacingOccurrences(of: " ", with: "")
        let encoded = cleaned.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? cleaned
        return URL(string: "facetime://\(encoded)")
    }

    public var messagesURL: URL? {
        guard let target = primaryPhone ?? primaryEmail, !target.isEmpty else { return nil }
        let cleaned = target.replacingOccurrences(of: " ", with: "")
        let encoded = cleaned.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? cleaned
        return URL(string: "sms://\(encoded)")
    }

    public init(
        id: String,
        displayName: String,
        nickname: String? = nil,
        organization: String? = nil,
        jobTitle: String? = nil,
        emails: [ContactLabeledValue] = [],
        phones: [ContactLabeledValue] = [],
        thumbnailData: Data? = nil
    ) {
        self.id = id
        let cleanName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.displayName = cleanName.isEmpty
            ? (organization?.trimmingCharacters(in: .whitespacesAndNewlines)
               ?? emails.first?.value
               ?? phones.first?.value
               ?? "Contact")
            : cleanName
        self.nickname = nickname?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        self.organization = organization?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        self.jobTitle = jobTitle?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        self.emails = emails.filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        self.phones = phones.filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        self.thumbnailData = thumbnailData
        self.initials = Self.computeInitials(for: self.displayName)
        self.phoneDigits = self.phones.map { Self.digitsOnly($0.value) }.filter { !$0.isEmpty }

        var aliases: [String] = []
        if let nick = self.nickname { aliases.append(nick) }
        if let org = self.organization { aliases.append(org) }
        if let role = self.jobTitle { aliases.append(role) }
        for email in self.emails {
            aliases.append(email.value)
            if let local = email.value.split(separator: "@").first {
                aliases.append(String(local))
            }
        }
        for phone in self.phones {
            aliases.append(phone.value)
        }
        self.searchKeys = MultilingualSearchNormalizer.combinedSearchKeys(
            primaryName: self.displayName,
            aliases: aliases
        )
    }

    public static func digitsOnly(_ text: String) -> String {
        String(text.unicodeScalars.filter { $0.value >= 48 && $0.value <= 57 })
    }

    public static func computeInitials(for name: String) -> String {
        let primarySegment = name
            .components(separatedBy: "·")
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmed = primarySegment.isEmpty ? name.trimmingCharacters(in: .whitespacesAndNewlines) : primarySegment
        guard !trimmed.isEmpty else { return "?" }
        if let firstScalar = trimmed.unicodeScalars.first, firstScalar.value >= 0x4E00 && firstScalar.value <= 0x9FFF {
            let hanChars = trimmed.filter { ch in
                ch.unicodeScalars.first.map { $0.value >= 0x4E00 && $0.value <= 0x9FFF } == true
            }
            let chars = Array(hanChars)
            if chars.count >= 2 {
                return String(chars.suffix(2))
            }
            if let first = chars.first {
                return String(first)
            }
        }
        let parts = trimmed.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        if parts.count >= 2, let first = parts.first?.first, let last = parts.last?.first {
            return (String(first) + String(last)).uppercased()
        }
        let chars = Array(trimmed)
        if chars.count >= 2 {
            return String(chars.prefix(2)).uppercased()
        }
        return String(chars[0]).uppercased()
    }
}

/// Strictly opt-in Contacts index backed by macOS `Contacts.framework` (`CNContactStore`).
/// Never instantiates `CNContactStore` or requests macOS TCC permission while disabled.
public final class ContactsIndex: @unchecked Sendable {
    private let lock = NSLock()
    private var _isEnabled: Bool
    private var _records: [ContactRecord] = []
    private var _lastRefresh: Date = .distantPast
    private var _isFixtureMode = false
    private let refreshQueue = DispatchQueue(label: "Perglasses.personal.contacts", qos: .utility)

    public init(enabled: Bool = false) {
        self._isEnabled = enabled
    }

    public var isEnabled: Bool {
        get { lock.withLock { _isEnabled } }
        set {
            lock.withLock {
                _isEnabled = newValue
                if !newValue && !_isFixtureMode {
                    _records = []
                    _lastRefresh = .distantPast
                }
            }
        }
    }

    public var count: Int { lock.withLock { _records.count } }
    public var allContacts: [ContactRecord] { lock.withLock { _records } }

    /// Reads Contacts TCC status without ever prompting the user.
    public static func authorizationStatus() -> PersonalDataAuthorizationStatus {
        #if canImport(Contacts)
        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .authorized: return .authorized
        case .denied: return .denied
        case .restricted: return .restricted
        case .notDetermined: return .notRequested
        @unknown default: return .notRequested
        }
        #else
        return .restricted
        #endif
    }

    /// Explicitly requests Contacts access ONLY when the user toggles Contacts ON in Settings.
    /// Wrapped `nonisolated` so Swift 6 `@MainActor` callers never trap on background XPC callback threads.
    public static func requestAuthorization() async -> PersonalDataAuthorizationStatus {
        let current = authorizationStatus()
        if current == .authorized || current == .denied || current == .restricted {
            return current
        }
        #if canImport(Contacts)
        let store = CNContactStore()
        let granted: Bool = await withCheckedContinuation { cont in
            store.requestAccess(for: .contacts) { ok, _ in
                cont.resume(returning: ok)
            }
        }
        return granted ? .authorized : authorizationStatus()
        #else
        return .restricted
        #endif
    }

    /// Injects deterministic fixture records for unit tests and visual verification (never triggers TCC).
    public func loadFixtures(_ contacts: [ContactRecord], enable: Bool = true) {
        lock.withLock {
            _isFixtureMode = true
            _isEnabled = enable
            _records = contacts
            _lastRefresh = Date()
        }
    }

    /// Refreshes contacts off the main thread ONLY when enabled AND already authorized.
    public func refreshIfEnabled(force: Bool = false, completion: (@Sendable () -> Void)? = nil) {
        let shouldRun: Bool = lock.withLock {
            guard _isEnabled, !_isFixtureMode else { return false }
            if !force && Date().timeIntervalSince(_lastRefresh) < 120 && !_records.isEmpty {
                return false
            }
            return true
        }
        guard shouldRun else {
            completion?()
            return
        }
        guard Self.authorizationStatus() == .authorized else {
            completion?()
            return
        }
        refreshQueue.async { [weak self] in
            guard let self else { return }
            let loaded = Self.fetchSystemContacts()
            self.lock.withLock {
                guard self._isEnabled, !self._isFixtureMode else { return }
                self._records = loaded
                self._lastRefresh = Date()
            }
            completion?()
        }
    }

    private static func fetchSystemContacts() -> [ContactRecord] {
        #if canImport(Contacts)
        guard authorizationStatus() == .authorized else { return [] }
        let store = CNContactStore()
        let keys: [CNKeyDescriptor] = [
            CNContactIdentifierKey as CNKeyDescriptor,
            CNContactGivenNameKey as CNKeyDescriptor,
            CNContactFamilyNameKey as CNKeyDescriptor,
            CNContactMiddleNameKey as CNKeyDescriptor,
            CNContactNicknameKey as CNKeyDescriptor,
            CNContactOrganizationNameKey as CNKeyDescriptor,
            CNContactJobTitleKey as CNKeyDescriptor,
            CNContactEmailAddressesKey as CNKeyDescriptor,
            CNContactPhoneNumbersKey as CNKeyDescriptor,
            CNContactThumbnailImageDataKey as CNKeyDescriptor,
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
        ]
        let request = CNContactFetchRequest(keysToFetch: keys)
        var out: [ContactRecord] = []
        do {
            try store.enumerateContacts(with: request) { contact, _ in
                let formatted = CNContactFormatter.string(from: contact, style: .fullName)
                    ?? "\(contact.givenName) \(contact.familyName)".trimmingCharacters(in: .whitespaces)
                let emails = contact.emailAddresses.map { item in
                    ContactLabeledValue(
                        label: Self.cleanLabel(item.label),
                        value: item.value as String
                    )
                }
                let phones = contact.phoneNumbers.map { item in
                    ContactLabeledValue(
                        label: Self.cleanLabel(item.label),
                        value: item.value.stringValue
                    )
                }
                guard !formatted.isEmpty || !contact.organizationName.isEmpty || !emails.isEmpty || !phones.isEmpty else {
                    return
                }
                out.append(ContactRecord(
                    id: contact.identifier,
                    displayName: formatted,
                    nickname: contact.nickname,
                    organization: contact.organizationName,
                    jobTitle: contact.jobTitle,
                    emails: emails,
                    phones: phones,
                    thumbnailData: contact.thumbnailImageData
                ))
            }
        } catch {
            return []
        }
        return out.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
        #else
        return []
        #endif
    }

    #if canImport(Contacts)
    private static func cleanLabel(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "Other" }
        let localized = CNLabeledValue<NSString>.localizedString(forLabel: raw)
        return localized.isEmpty ? "Other" : localized.capitalized
    }
    #endif

    /// Instant `<5 ms` in-memory search across enabled contacts using `G1` multilingual normalization.
    public func match(_ rawQuery: String, frecency: FrecencyStore? = nil, limit: Int = 5) -> [ContactRecord] {
        guard limit > 0 else { return [] }
        let (enabled, snapshot) = lock.withLock { (_isEnabled, _records) }
        guard enabled, !snapshot.isEmpty else { return [] }

        let prepared = MultilingualSearchNormalizer.prepareQuery(rawQuery)
        guard !prepared.folded.isEmpty else { return [] }
        let queryDigits = ContactRecord.digitsOnly(rawQuery)

        var scored: [(ContactRecord, Double)] = []
        scored.reserveCapacity(12)

        for contact in snapshot {
            var score = PersonalDataMatcher.score(query: prepared, keys: contact.searchKeys)
            if queryDigits.count >= 3 {
                for digits in contact.phoneDigits {
                    if digits == queryDigits {
                        score = max(score ?? 0, 110)
                    } else if digits.hasSuffix(queryDigits) || digits.hasPrefix(queryDigits) {
                        score = max(score ?? 0, 94)
                    } else if digits.contains(queryDigits) {
                        score = max(score ?? 0, 82)
                    }
                }
            }
            guard let base = score else { continue }
            let boost = frecency?.rankingBoost(for: "contact:\(contact.id)", query: rawQuery) ?? 0
            scored.append((contact, base + boost))
        }

        scored.sort {
            if $0.1 != $1.1 { return $0.1 > $1.1 }
            return $0.0.displayName.localizedCaseInsensitiveCompare($1.0.displayName) == .orderedAscending
        }
        return Array(scored.prefix(limit).map(\.0))
    }
}

// MARK: - Meeting Join URL Extractor

public enum MeetingProvider: String, Equatable, Hashable, CaseIterable, Sendable {
    case zoom
    case googleMeet
    case microsoftTeams
    case webex
    case feishu
    case lark
    case tencentMeeting
    case dingTalk
    case faceTime

    public var displayName: String {
        switch self {
        case .zoom: "Zoom"
        case .googleMeet: "Google Meet"
        case .microsoftTeams: "Microsoft Teams"
        case .webex: "Webex"
        case .feishu: "Feishu"
        case .lark: "Lark"
        case .tencentMeeting: "Tencent Meeting"
        case .dingTalk: "DingTalk"
        case .faceTime: "FaceTime"
        }
    }

    public var symbolName: String { "video.fill" }
}

public struct MeetingJoinLink: Equatable, Hashable, Sendable {
    public let url: URL
    public let provider: MeetingProvider

    public var providerName: String { provider.displayName }
    public var symbolName: String { provider.symbolName }

    public init(url: URL, provider: MeetingProvider) {
        self.url = url
        self.provider = provider
    }
}

/// Deterministic video-conferencing join URL extractor for Calendar events.
/// Supports Zoom, Google Meet, Microsoft Teams, Webex, Feishu, Lark, Tencent Meeting, DingTalk, and FaceTime.
public enum MeetingLinkExtractor {
    private static let allowedSchemes: Set<String> = ["https", "http", "zoommtg", "msteams", "facetime"]
    private static let urlRegex: NSRegularExpression = {
        let pattern = #"(?i)\b(?:https?|zoommtg|msteams|facetime)://[^\s<>\"\'\)\]\}，。；）】》]+"#
        return try! NSRegularExpression(pattern: pattern)
    }()

    public static func extract(url: URL?, location: String?, notes: String?) -> MeetingJoinLink? {
        if let url, let link = classify(url) {
            return link
        }
        return extract(from: [location, notes])
    }

    public static func extract(from texts: [String?]) -> MeetingJoinLink? {
        for text in texts {
            guard let text, !text.isEmpty else { continue }
            let ns = text as NSString
            let range = NSRange(location: 0, length: ns.length)
            for match in urlRegex.matches(in: text, range: range) {
                let raw = ns.substring(with: match.range)
                let cleaned = trimTrailingPunctuation(raw)
                if let url = URL(string: cleaned), let link = classify(url) {
                    return link
                }
            }
        }
        return nil
    }

    public static func classify(_ url: URL) -> MeetingJoinLink? {
        guard let scheme = url.scheme?.lowercased(), allowedSchemes.contains(scheme) else { return nil }
        if scheme == "zoommtg" { return MeetingJoinLink(url: url, provider: .zoom) }
        if scheme == "msteams" { return MeetingJoinLink(url: url, provider: .microsoftTeams) }
        if scheme == "facetime" { return MeetingJoinLink(url: url, provider: .faceTime) }

        guard let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        let path = url.path.lowercased()

        // Zoom
        if host == "zoom.us" || host.hasSuffix(".zoom.us") || host == "zoom.com" || host.hasSuffix(".zoom.com") {
            if path.hasPrefix("/j/") || path.hasPrefix("/my/") || path.hasPrefix("/w/") || path.hasPrefix("/s/") || path.hasPrefix("/wc/join/") {
                return MeetingJoinLink(url: url, provider: .zoom)
            }
        }

        // Google Meet
        if host == "meet.google.com" && path.count > 1 {
            return MeetingJoinLink(url: url, provider: .googleMeet)
        }

        // Microsoft Teams
        if (host == "teams.microsoft.com" && (path.contains("/meetup-join") || path.contains("/meet/")))
            || (host == "teams.live.com" && path.contains("/meet/")) {
            return MeetingJoinLink(url: url, provider: .microsoftTeams)
        }

        // Cisco Webex
        if (host == "webex.com" || host.hasSuffix(".webex.com"))
            && (path.contains("/meet/") || path.contains("/join/") || path.contains("/j.php") || path.contains("/wbxmjs/joinservice")) {
            return MeetingJoinLink(url: url, provider: .webex)
        }

        // Feishu
        if (host == "vc.feishu.cn" || host == "meetings.feishu.cn" || host.hasSuffix(".feishu.cn"))
            && (host.hasPrefix("vc.") || host.hasPrefix("meetings.") || path.contains("/vc/") || path.contains("/j/")) {
            return MeetingJoinLink(url: url, provider: .feishu)
        }

        // Lark
        if (host == "vc.larksuite.com" || host == "meetings.larksuite.com" || host.hasSuffix(".larksuite.com"))
            && (host.hasPrefix("vc.") || host.hasPrefix("meetings.") || path.contains("/vc/") || path.contains("/j/")) {
            return MeetingJoinLink(url: url, provider: .lark)
        }

        // Tencent Meeting / VooV Meeting
        if (host == "meeting.tencent.com" || host == "voovmeeting.com" || host.hasSuffix(".voovmeeting.com"))
            && (path.hasPrefix("/dm/") || path.hasPrefix("/s/") || path.hasPrefix("/dw/") || path.hasPrefix("/p/")) {
            return MeetingJoinLink(url: url, provider: .tencentMeeting)
        }

        // DingTalk Meeting
        if (host == "meeting.dingtalk.com" || host == "n.dingtalk.com") && path.count > 1 {
            return MeetingJoinLink(url: url, provider: .dingTalk)
        }

        // FaceTime Web Join
        if host == "facetime.apple.com" && path.hasPrefix("/join") {
            return MeetingJoinLink(url: url, provider: .faceTime)
        }

        return nil
    }

    private static func trimTrailingPunctuation(_ raw: String) -> String {
        var s = raw
        let trailing: Set<Character> = [".", ",", ";", ":", "!", "?", ")", "]", "}", ">", "\"", "'"]
        while let last = s.last, trailing.contains(last) {
            s.removeLast()
        }
        return s
    }
}

// MARK: - Calendar & Reminders Models

public struct CalendarEventRecord: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let startDate: Date
    public let endDate: Date
    public let isAllDay: Bool
    public let location: String?
    public let notes: String?
    public let eventURL: URL?
    public let calendarTitle: String
    public let meetingLink: MeetingJoinLink?
    public let searchKeys: MultilingualSearchNormalizer.CombinedSearchKeys

    public init(
        id: String,
        title: String,
        startDate: Date,
        endDate: Date,
        isAllDay: Bool = false,
        location: String? = nil,
        notes: String? = nil,
        eventURL: URL? = nil,
        calendarTitle: String = "Calendar",
        meetingLink: MeetingJoinLink? = nil
    ) {
        self.id = id
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? "Untitled Event"
        self.startDate = startDate
        self.endDate = endDate
        self.isAllDay = isAllDay
        self.location = location?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        self.notes = notes?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        self.eventURL = eventURL
        self.calendarTitle = calendarTitle.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? "Calendar"
        self.meetingLink = meetingLink ?? MeetingLinkExtractor.extract(url: eventURL, location: self.location, notes: self.notes)

        var aliases: [String] = [self.calendarTitle]
        if let loc = self.location { aliases.append(loc) }
        if let provider = self.meetingLink?.providerName {
            aliases.append(provider)
            aliases.append("join")
            aliases.append("meeting")
        }
        self.searchKeys = MultilingualSearchNormalizer.combinedSearchKeys(
            primaryName: self.title,
            aliases: aliases
        )
    }

    public func timeSummary(relativeTo now: Date = Date(), calendar: Calendar = .current) -> String {
        let dayLabel: String
        if calendar.isDate(startDate, inSameDayAs: now) {
            dayLabel = "Today"
        } else if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
                  calendar.isDate(startDate, inSameDayAs: tomorrow) {
            dayLabel = "Tomorrow"
        } else {
            let df = DateFormatter()
            df.setLocalizedDateFormatFromTemplate("EEE MMM d")
            dayLabel = df.string(from: startDate)
        }
        if isAllDay {
            return "\(dayLabel) · All Day"
        }
        let tf = DateFormatter()
        tf.dateStyle = .none
        tf.timeStyle = .short
        let startStr = tf.string(from: startDate)
        let endStr = tf.string(from: endDate)
        return "\(dayLabel) · \(startStr)–\(endStr)"
    }

    public func rowSubtitle(relativeTo now: Date = Date()) -> String {
        let time = timeSummary(relativeTo: now)
        if let meeting = meetingLink {
            return "\(time) · \(meeting.providerName)"
        }
        if let loc = location, !loc.isEmpty {
            return "\(time) · \(loc)"
        }
        return "\(time) · \(calendarTitle)"
    }
}

public struct ReminderRecord: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let notes: String?
    public let dueDate: Date?
    public let listTitle: String
    public let priority: Int
    public let isCompleted: Bool
    public let searchKeys: MultilingualSearchNormalizer.CombinedSearchKeys

    public init(
        id: String,
        title: String,
        notes: String? = nil,
        dueDate: Date? = nil,
        listTitle: String = "Reminders",
        priority: Int = 0,
        isCompleted: Bool = false
    ) {
        self.id = id
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? "Reminder"
        self.notes = notes?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        self.dueDate = dueDate
        self.listTitle = listTitle.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? "Reminders"
        self.priority = priority
        self.isCompleted = isCompleted

        var aliases: [String] = [self.listTitle]
        if let notes = self.notes { aliases.append(notes) }
        self.searchKeys = MultilingualSearchNormalizer.combinedSearchKeys(
            primaryName: self.title,
            aliases: aliases
        )
    }

    public func rowSubtitle(relativeTo now: Date = Date(), calendar: Calendar = .current) -> String {
        if let due = dueDate {
            let dayPart: String
            if calendar.isDate(due, inSameDayAs: now) {
                dayPart = "Today"
            } else if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
                      calendar.isDate(due, inSameDayAs: tomorrow) {
                dayPart = "Tomorrow"
            } else {
                let df = DateFormatter()
                df.setLocalizedDateFormatFromTemplate("MMM d")
                dayPart = df.string(from: due)
            }
            let tf = DateFormatter()
            tf.dateStyle = .none
            tf.timeStyle = .short
            return "\(dayPart) \(tf.string(from: due)) · \(listTitle)"
        }
        return isCompleted ? "Completed · \(listTitle)" : listTitle
    }
}

public struct QuickReminderCommand: Equatable, Sendable {
    public let title: String
    public let dueDate: Date?

    public init(title: String, dueDate: Date? = nil) {
        self.title = title
        self.dueDate = dueDate
    }
}

/// Strictly opt-in Calendar & Reminders provider backed by macOS `EventKit` (`EKEventStore`).
/// Never instantiates `EKEventStore` or triggers macOS TCC prompts while disabled.
public final class CalendarRemindersIndex: @unchecked Sendable {
    private let lock = NSLock()
    private var _isCalendarEnabled: Bool
    private var _isRemindersEnabled: Bool
    private var _events: [CalendarEventRecord] = []
    private var _reminders: [ReminderRecord] = []
    private var _lastCalendarRefresh: Date = .distantPast
    private var _lastRemindersRefresh: Date = .distantPast
    private var _isCalendarFixtureMode = false
    private var _isRemindersFixtureMode = false
    private let refreshQueue = DispatchQueue(label: "Perglasses.personal.eventkit", qos: .utility)

    public static let defaultHorizonDays = 14

    public init(calendarEnabled: Bool = false, remindersEnabled: Bool = false) {
        self._isCalendarEnabled = calendarEnabled
        self._isRemindersEnabled = remindersEnabled
    }

    public var isCalendarEnabled: Bool {
        get { lock.withLock { _isCalendarEnabled } }
        set {
            lock.withLock {
                _isCalendarEnabled = newValue
                if !newValue && !_isCalendarFixtureMode {
                    _events = []
                    _lastCalendarRefresh = .distantPast
                }
            }
        }
    }

    public var isRemindersEnabled: Bool {
        get { lock.withLock { _isRemindersEnabled } }
        set {
            lock.withLock {
                _isRemindersEnabled = newValue
                if !newValue && !_isRemindersFixtureMode {
                    _reminders = []
                    _lastRemindersRefresh = .distantPast
                }
            }
        }
    }

    public var allEvents: [CalendarEventRecord] { lock.withLock { _events } }
    public var allReminders: [ReminderRecord] { lock.withLock { _reminders } }

    // MARK: Zero-Prompt TCC Status & Opt-In Request

    public static func calendarAuthorizationStatus() -> PersonalDataAuthorizationStatus {
        #if canImport(EventKit)
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess, .authorized: return .authorized
        case .denied: return .denied
        case .restricted: return .restricted
        case .writeOnly, .notDetermined: return .notRequested
        @unknown default: return .notRequested
        }
        #else
        return .restricted
        #endif
    }

    public static func remindersAuthorizationStatus() -> PersonalDataAuthorizationStatus {
        #if canImport(EventKit)
        switch EKEventStore.authorizationStatus(for: .reminder) {
        case .fullAccess, .authorized: return .authorized
        case .denied: return .denied
        case .restricted: return .restricted
        case .writeOnly, .notDetermined: return .notRequested
        @unknown default: return .notRequested
        }
        #else
        return .restricted
        #endif
    }

    public static func requestCalendarAuthorization() async -> PersonalDataAuthorizationStatus {
        let current = calendarAuthorizationStatus()
        if current == .authorized || current == .denied || current == .restricted {
            return current
        }
        #if canImport(EventKit)
        let store = EKEventStore()
        do {
            let granted = try await store.requestFullAccessToEvents()
            return granted ? .authorized : calendarAuthorizationStatus()
        } catch {
            return calendarAuthorizationStatus()
        }
        #else
        return .restricted
        #endif
    }

    public static func requestRemindersAuthorization() async -> PersonalDataAuthorizationStatus {
        let current = remindersAuthorizationStatus()
        if current == .authorized || current == .denied || current == .restricted {
            return current
        }
        #if canImport(EventKit)
        let store = EKEventStore()
        do {
            let granted = try await store.requestFullAccessToReminders()
            return granted ? .authorized : remindersAuthorizationStatus()
        } catch {
            return remindersAuthorizationStatus()
        }
        #else
        return .restricted
        #endif
    }

    // MARK: Fixtures

    public func loadCalendarFixtures(_ events: [CalendarEventRecord], enable: Bool = true) {
        lock.withLock {
            _isCalendarFixtureMode = true
            _isCalendarEnabled = enable
            _events = events.sorted { $0.startDate < $1.startDate }
            _lastCalendarRefresh = Date()
        }
    }

    public func loadReminderFixtures(_ reminders: [ReminderRecord], enable: Bool = true) {
        lock.withLock {
            _isRemindersFixtureMode = true
            _isRemindersEnabled = enable
            _reminders = reminders
            _lastRemindersRefresh = Date()
        }
    }

    // MARK: Refresh (Strictly Gated on Enabled + Authorized)

    public func refreshCalendarIfEnabled(
        force: Bool = false,
        horizonDays: Int = defaultHorizonDays,
        completion: (@Sendable () -> Void)? = nil
    ) {
        let shouldRun: Bool = lock.withLock {
            guard _isCalendarEnabled, !_isCalendarFixtureMode else { return false }
            if !force && Date().timeIntervalSince(_lastCalendarRefresh) < 60 && !_events.isEmpty {
                return false
            }
            return true
        }
        guard shouldRun, Self.calendarAuthorizationStatus() == .authorized else {
            completion?()
            return
        }
        refreshQueue.async { [weak self] in
            guard let self else { return }
            let loaded = Self.fetchUpcomingEvents(horizonDays: horizonDays)
            self.lock.withLock {
                guard self._isCalendarEnabled, !self._isCalendarFixtureMode else { return }
                self._events = loaded
                self._lastCalendarRefresh = Date()
            }
            completion?()
        }
    }

    public func refreshRemindersIfEnabled(
        force: Bool = false,
        completion: (@Sendable () -> Void)? = nil
    ) {
        let shouldRun: Bool = lock.withLock {
            guard _isRemindersEnabled, !_isRemindersFixtureMode else { return false }
            if !force && Date().timeIntervalSince(_lastRemindersRefresh) < 60 && !_reminders.isEmpty {
                return false
            }
            return true
        }
        guard shouldRun, Self.remindersAuthorizationStatus() == .authorized else {
            completion?()
            return
        }
        refreshQueue.async { [weak self] in
            guard let self else { return }
            Self.fetchIncompleteReminders { loaded in
                self.lock.withLock {
                    guard self._isRemindersEnabled, !self._isRemindersFixtureMode else { return }
                    self._reminders = loaded
                    self._lastRemindersRefresh = Date()
                }
                completion?()
            }
        }
    }

    private static func fetchUpcomingEvents(horizonDays: Int) -> [CalendarEventRecord] {
        #if canImport(EventKit)
        guard calendarAuthorizationStatus() == .authorized else { return [] }
        let store = EKEventStore()
        let cal = Calendar.current
        let start = cal.startOfDay(for: Date())
        let end = cal.date(byAdding: .day, value: max(1, horizonDays), to: start) ?? start.addingTimeInterval(Double(horizonDays) * 86_400)
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        let ekEvents = store.events(matching: predicate)
        return ekEvents
            .sorted { $0.startDate < $1.startDate }
            .map { ev in
                CalendarEventRecord(
                    id: ev.eventIdentifier ?? UUID().uuidString,
                    title: ev.title ?? "Untitled Event",
                    startDate: ev.startDate,
                    endDate: ev.endDate,
                    isAllDay: ev.isAllDay,
                    location: ev.location,
                    notes: ev.notes,
                    eventURL: ev.url,
                    calendarTitle: ev.calendar?.title ?? "Calendar"
                )
            }
        #else
        return []
        #endif
    }

    private static func fetchIncompleteReminders(completion: @escaping @Sendable ([ReminderRecord]) -> Void) {
        #if canImport(EventKit)
        guard remindersAuthorizationStatus() == .authorized else {
            completion([])
            return
        }
        let store = EKEventStore()
        let predicate = store.predicateForIncompleteReminders(
            withDueDateStarting: nil,
            ending: nil,
            calendars: nil
        )
        store.fetchReminders(matching: predicate) { items in
            let mapped = (items ?? []).map { rem -> ReminderRecord in
                let due = rem.dueDateComponents.flatMap { Calendar.current.date(from: $0) }
                return ReminderRecord(
                    id: rem.calendarItemIdentifier,
                    title: rem.title ?? "Reminder",
                    notes: rem.notes,
                    dueDate: due,
                    listTitle: rem.calendar?.title ?? "Reminders",
                    priority: rem.priority,
                    isCompleted: rem.isCompleted
                )
            }.sorted { lhs, rhs in
                switch (lhs.dueDate, rhs.dueDate) {
                case let (a?, b?): return a < b
                case (_?, nil): return true
                case (nil, _?): return false
                case (nil, nil): return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
                }
            }
            completion(mapped)
        }
        #else
        completion([])
        #endif
    }

    // MARK: Actions (Complete & Inline Create)

    public enum ReminderActionError: Error, LocalizedError, Sendable {
        case disabled
        case unauthorized
        case notFound
        case saveFailed(String)

        public var errorDescription: String? {
            switch self {
            case .disabled: "Reminders search is turned off in Settings → Permissions & Trust."
            case .unauthorized: "Reminders permission is not granted."
            case .notFound: "Reminder could not be found."
            case let .saveFailed(msg): msg
            }
        }
    }

    /// Toggles completion state of a reminder (persists to `EKEventStore` or updates fixture store in tests).
    public func toggleReminderCompleted(id: String) -> Result<ReminderRecord, ReminderActionError> {
        let (enabled, fixtureMode) = lock.withLock { (_isRemindersEnabled, _isRemindersFixtureMode) }
        guard enabled else { return .failure(.disabled) }

        if fixtureMode {
            return lock.withLock {
                guard let idx = _reminders.firstIndex(where: { $0.id == id }) else {
                    return .failure(.notFound)
                }
                let old = _reminders[idx]
                let updated = ReminderRecord(
                    id: old.id,
                    title: old.title,
                    notes: old.notes,
                    dueDate: old.dueDate,
                    listTitle: old.listTitle,
                    priority: old.priority,
                    isCompleted: !old.isCompleted
                )
                _reminders[idx] = updated
                return .success(updated)
            }
        }

        #if canImport(EventKit)
        guard Self.remindersAuthorizationStatus() == .authorized else { return .failure(.unauthorized) }
        let store = EKEventStore()
        guard let item = store.calendarItem(withIdentifier: id) as? EKReminder else {
            return .failure(.notFound)
        }
        let nextCompleted = !item.isCompleted
        item.isCompleted = nextCompleted
        item.completionDate = nextCompleted ? Date() : nil
        do {
            try store.save(item, commit: true)
            let updated = ReminderRecord(
                id: item.calendarItemIdentifier,
                title: item.title ?? "Reminder",
                notes: item.notes,
                dueDate: item.dueDateComponents.flatMap { Calendar.current.date(from: $0) },
                listTitle: item.calendar?.title ?? "Reminders",
                priority: item.priority,
                isCompleted: nextCompleted
            )
            lock.withLock {
                if nextCompleted {
                    _reminders.removeAll { $0.id == id }
                } else if let idx = _reminders.firstIndex(where: { $0.id == id }) {
                    _reminders[idx] = updated
                }
            }
            return .success(updated)
        } catch {
            return .failure(.saveFailed(error.localizedDescription))
        }
        #else
        return .failure(.unauthorized)
        #endif
    }

    /// Creates a new macOS Reminder in the default list (or in fixture store when in fixture mode).
    public func createReminder(title: String, dueDate: Date? = nil) -> Result<ReminderRecord, ReminderActionError> {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { return .failure(.saveFailed("Reminder title cannot be empty.")) }
        let (enabled, fixtureMode) = lock.withLock { (_isRemindersEnabled, _isRemindersFixtureMode) }
        guard enabled else { return .failure(.disabled) }

        if fixtureMode {
            let record = ReminderRecord(
                id: "fixture:rem:\(UUID().uuidString)",
                title: cleanTitle,
                dueDate: dueDate,
                listTitle: "Reminders"
            )
            lock.withLock { _reminders.insert(record, at: 0) }
            return .success(record)
        }

        #if canImport(EventKit)
        guard Self.remindersAuthorizationStatus() == .authorized else { return .failure(.unauthorized) }
        let store = EKEventStore()
        guard let targetCalendar = store.defaultCalendarForNewReminders() else {
            return .failure(.saveFailed("No default Reminders list is configured."))
        }
        let reminder = EKReminder(eventStore: store)
        reminder.title = cleanTitle
        reminder.calendar = targetCalendar
        if let dueDate {
            reminder.dueDateComponents = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: dueDate)
        }
        do {
            try store.save(reminder, commit: true)
            let record = ReminderRecord(
                id: reminder.calendarItemIdentifier,
                title: cleanTitle,
                dueDate: dueDate,
                listTitle: targetCalendar.title
            )
            lock.withLock { _reminders.insert(record, at: 0) }
            return .success(record)
        } catch {
            return .failure(.saveFailed(error.localizedDescription))
        }
        #else
        return .failure(.unauthorized)
        #endif
    }

    // MARK: Instant Matching

    private static let calendarIntentKeywords: Set<String> = [
        "calendar", "schedule", "today", "tomorrow", "meeting", "meetings", "agenda", "events", "join",
        "日程", "日历", "会议", "今天", "明天",
    ]

    private static let reminderIntentKeywords: Set<String> = [
        "reminders", "reminder", "todo", "tasks", "待办", "提醒",
    ]

    public func matchEvents(
        _ rawQuery: String,
        now: Date = Date(),
        limit: Int = 5
    ) -> [CalendarEventRecord] {
        guard limit > 0 else { return [] }
        let (enabled, snapshot) = lock.withLock { (_isCalendarEnabled, _events) }
        guard enabled, !snapshot.isEmpty else { return [] }

        let prepared = MultilingualSearchNormalizer.prepareQuery(rawQuery)
        guard !prepared.folded.isEmpty else { return [] }
        let q = prepared.folded
        let cal = Calendar.current

        // Filter out events that ended more than 15 minutes ago
        let upcoming = snapshot.filter { $0.endDate >= now.addingTimeInterval(-900) }
        guard !upcoming.isEmpty else { return [] }

        // Intent shortcuts: "today" / "calendar" / "meeting" / "join" / "日程"
        if Self.calendarIntentKeywords.contains(q) {
            if q == "today" || q == "今天" {
                let todays = upcoming.filter { cal.isDate($0.startDate, inSameDayAs: now) }
                return Array((todays.isEmpty ? upcoming : todays).prefix(limit))
            }
            if q == "tomorrow" || q == "明天",
               let tomorrow = cal.date(byAdding: .day, value: 1, to: now) {
                let nextDay = upcoming.filter { cal.isDate($0.startDate, inSameDayAs: tomorrow) }
                return Array(nextDay.prefix(limit))
            }
            if q == "join" || q == "meeting" || q == "meetings" || q == "会议" {
                let withLinks = upcoming.filter { $0.meetingLink != nil }
                return Array((withLinks.isEmpty ? upcoming : withLinks).prefix(limit))
            }
            return Array(upcoming.prefix(limit))
        }

        var scored: [(CalendarEventRecord, Double)] = []
        for event in upcoming {
            guard let base = PersonalDataMatcher.score(query: prepared, keys: event.searchKeys) else { continue }
            // Boost soonest events & events with 1-click meeting join links
            let hoursAway = max(0, event.startDate.timeIntervalSince(now) / 3600)
            let soonBoost = max(0, 12.0 - min(hoursAway, 120.0) * 0.1)
            let joinBoost = event.meetingLink != nil ? 4.0 : 0.0
            scored.append((event, base + soonBoost + joinBoost))
        }

        scored.sort {
            if $0.1 != $1.1 { return $0.1 > $1.1 }
            return $0.0.startDate < $1.0.startDate
        }
        return Array(scored.prefix(limit).map(\.0))
    }

    public func matchReminders(_ rawQuery: String, limit: Int = 5) -> [ReminderRecord] {
        guard limit > 0 else { return [] }
        let (enabled, snapshot) = lock.withLock { (_isRemindersEnabled, _reminders) }
        guard enabled, !snapshot.isEmpty else { return [] }

        let prepared = MultilingualSearchNormalizer.prepareQuery(rawQuery)
        guard !prepared.folded.isEmpty else { return [] }
        let active = snapshot.filter { !$0.isCompleted }
        guard !active.isEmpty else { return [] }

        if Self.reminderIntentKeywords.contains(prepared.folded) {
            return Array(active.prefix(limit))
        }

        var scored: [(ReminderRecord, Double)] = []
        for rem in active {
            guard let base = PersonalDataMatcher.score(query: prepared, keys: rem.searchKeys) else { continue }
            scored.append((rem, base))
        }
        scored.sort {
            if $0.1 != $1.1 { return $0.1 > $1.1 }
            return $0.0.title.localizedCaseInsensitiveCompare($1.0.title) == .orderedAscending
        }
        return Array(scored.prefix(limit).map(\.0))
    }

    /// Parses inline quick reminder creation (`remind <task>`, `reminder <task>`, `提醒 <task>`).
    public static func parseQuickReminder(_ rawQuery: String, now: Date = Date(), calendar: Calendar = .current) -> QuickReminderCommand? {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        let rest: String
        if lower.hasPrefix("remind ") {
            rest = String(trimmed.dropFirst(7))
        } else if lower.hasPrefix("reminder ") {
            rest = String(trimmed.dropFirst(9))
        } else if trimmed.hasPrefix("提醒 ") || trimmed.hasPrefix("提醒:") || trimmed.hasPrefix("提醒：") {
            rest = String(trimmed.dropFirst(3))
        } else {
            return nil
        }

        var body = rest.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.lowercased().hasPrefix("me to ") {
            body = String(body.dropFirst(6)).trimmingCharacters(in: .whitespacesAndNewlines)
        } else if body.lowercased().hasPrefix("to ") {
            body = String(body.dropFirst(3)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !body.isEmpty else { return nil }

        // Optional simple trailing date hints ("tomorrow", "today")
        var dueDate: Date?
        let lowerBody = body.lowercased()
        if lowerBody.hasSuffix(" tomorrow") {
            let stripped = String(body.dropLast(9)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !stripped.isEmpty {
                body = stripped
                if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now) {
                    dueDate = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow)
                }
            }
        } else if lowerBody.hasSuffix(" today") {
            let stripped = String(body.dropLast(6)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !stripped.isEmpty {
                body = stripped
                dueDate = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: now)
            }
        }

        return QuickReminderCommand(title: body, dueDate: dueDate)
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
