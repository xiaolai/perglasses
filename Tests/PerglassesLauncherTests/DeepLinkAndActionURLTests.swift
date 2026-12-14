import Foundation
import Testing
@testable import PerglassesLauncher

@Suite("Sweep 1: Deep-Link & Action URL Encoding Across CJK, Spaces & Punctuation")
struct DeepLinkAndActionURLTests {
    @Test func dictionaryAppURLHandlesASCIICJKSpacesAccentsAndPunctuation() {
        #expect(NativeDictionary.dictionaryAppURL(for: "") == nil)
        #expect(NativeDictionary.dictionaryAppURL(for: "   \n\t  ") == nil)

        let ascii = NativeDictionary.dictionaryAppURL(for: "ephemeral")
        #expect(ascii?.absoluteString == "dict:///ephemeral")
        #expect(ascii?.scheme == "dict")

        let cjk = NativeDictionary.dictionaryAppURL(for: "多才多艺")
        #expect(cjk?.absoluteString == "dict:///%E5%A4%9A%E6%89%8D%E5%A4%9A%E8%89%BA")
        #expect(cjk?.path == "/多才多艺")

        let multiWord = NativeDictionary.dictionaryAppURL(for: "hello world")
        #expect(multiWord?.absoluteString == "dict:///hello%20world")
        #expect(multiWord?.path == "/hello world")

        let accented = NativeDictionary.dictionaryAppURL(for: "café")
        #expect(accented?.absoluteString == "dict:///caf%C3%A9")
        #expect(accented?.path == "/café")

        // Colons, brackets, %, #, ?, /, &, +, = must NEVER break URL(string:) or authority parsing.
        for tricky in ["C++", "100%", "a/b?c#d", "foo:bar", "[bracket]", "A&B=C@D"] {
            let url = NativeDictionary.dictionaryAppURL(for: tricky)
            #expect(url != nil, "Expected valid dict:/// URL for \(tricky)")
            #expect(url?.scheme == "dict")
            #expect(url?.host == nil)
            #expect(url?.path == "/\(tricky)")
        }
    }

    @Test func webSearchAndDirectURLHandleCJKAndSpecialQueryChars() throws {
        let googleAI = try #require(WebSearchTemplate(
            id: "gai",
            name: "Google AI",
            keyword: "ai",
            urlTemplate: "https://www.google.com/search?q={query}&udm=50"
        ))
        let resolved = googleAI.resolvedURL(for: "多才多艺 & C++ #1 100%")
        #expect(resolved != nil)
        let abs = resolved?.absoluteString ?? ""
        #expect(abs.contains("%E5%A4%9A%E6%89%8D%E5%A4%9A%E8%89%BA"))
        #expect(abs.contains("%26"))
        #expect(abs.contains("%2B%2B"))
        #expect(abs.contains("%231"))
        #expect(abs.contains("100%25"))
        #expect(abs.hasSuffix("&udm=50"))

        // CJK direct URLs & bare domains with Unicode paths must parse cleanly.
        let wikiFull = WebSearchTemplate.directURL(from: "https://zh.wikipedia.org/wiki/多才多艺")
        #expect(wikiFull != nil)
        #expect(wikiFull?.host == "zh.wikipedia.org")
        #expect(wikiFull?.absoluteString.contains("%E5%A4%9A%E6%89%8D%E5%A4%9A%E8%89%BA") == true)

        let wikiBare = WebSearchTemplate.directURL(from: "zh.wikipedia.org/wiki/多才多艺")
        #expect(wikiBare?.scheme == "https")
        #expect(wikiBare?.host == "zh.wikipedia.org")

        // Dangerous schemes remain strictly rejected.
        #expect(WebSearchTemplate.directURL(from: "javascript:alert(1)") == nil)
        #expect(WebSearchTemplate.directURL(from: "file:///etc/passwd") == nil)
        #expect(WebSearchTemplate.directURL(from: "data:text/html,hi") == nil)
    }

    @Test func textTransformerURLEncodeEscapesQueryDelimitersAndCJK() {
        let result = TextTransformer.evaluate("url a&b=c+d#e 多才多艺")
        #expect(result != nil)
        let out = result?.output ?? ""
        #expect(!out.contains("&"))
        #expect(!out.contains("="))
        #expect(!out.contains("+"))
        #expect(!out.contains("#"))
        #expect(out.contains("%26"))
        #expect(out.contains("%3D"))
        #expect(out.contains("%2B"))
        #expect(out.contains("%23"))
        #expect(out.contains("%E5%A4%9A%E6%89%8D%E5%A4%9A%E8%89%BA"))
    }

    @Test func contactDeepLinksHandleRealCNContactIDsAndNBSPPhones() {
        let contact = ContactRecord(
            id: "E4A3B2C1-1234-5678-9ABC-DEF012345678:ABPerson",
            displayName: "林清雅",
            emails: [ContactLabeledValue(label: "Work", value: " qingya+work@example.com ")],
            phones: [ContactLabeledValue(label: "Mobile", value: "+86\u{00A0}138 0013 8000")]
        )
        #expect(contact.contactsAppURL?.scheme == "addressbook")
        #expect(contact.contactsAppURL?.absoluteString.contains("%3AABPerson") == true)

        #expect(contact.mailtoURL?.scheme == "mailto")
        #expect(contact.mailtoURL?.absoluteString == "mailto:qingya+work@example.com")

        #expect(contact.faceTimeURL?.scheme == "facetime")
        #expect(contact.faceTimeURL?.absoluteString == "facetime:+8613800138000")

        #expect(contact.messagesURL?.scheme == "sms")
        #expect(contact.messagesURL?.absoluteString == "sms:+8613800138000")
    }

    @Test func browserParsersPreserveCJKBookmarksAndTabs() throws {
        let chromeJSON: [String: Any] = [
            "roots": [
                "bookmark_bar": [
                    "type": "folder",
                    "name": "中文书签",
                    "children": [
                        [
                            "type": "url",
                            "name": "多才多艺 - 维基百科",
                            "url": "https://zh.wikipedia.org/wiki/多才多艺",
                        ],
                    ],
                ],
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: chromeJSON)
        let bookmarks = ChromiumBookmarksParser.parse(data: data, browser: .chrome)
        #expect(bookmarks.count == 1)
        #expect(bookmarks.first?.url.host == "zh.wikipedia.org")
        #expect(bookmarks.first?.url.absoluteString.contains("%E5%A4%9A%E6%89%8D%E5%A4%9A%E8%89%BA") == true)

        let sep = String(BrowserTabScriptParser.fieldSeparator)
        let tabLine = "1\(sep)2\(sep)多才多艺\(sep)https://zh.wikipedia.org/wiki/多才多艺"
        let tabs = BrowserTabScriptParser.parseOutput(tabLine, browser: .safari)
        #expect(tabs.count == 1)
        #expect(tabs.first?.url.host == "zh.wikipedia.org")
    }

    @Test func all42SystemSettingsPanesHaveValidNonEmptyURLs() {
        let panes = AppCatalog.systemSettingsPanes
        #expect(panes.count == 42)
        for pane in panes {
            #expect(pane.isSystemSetting)
            #expect(pane.url.scheme == "x-apple.systempreferences")
            let hasWhitespace = pane.url.absoluteString.contains(where: \.isWhitespace)
            #expect(!hasWhitespace)
            #expect(pane.bundleID == "com.apple.systempreferences")
        }
    }

    @Test func shortcutsRunArgumentsPreserveCJKAndSpacesWithoutShellEscaping() {
        let argv = ShortcutsCatalog.buildRunArguments(
            shortcutName: "快速翻译 多才多艺 (中文)",
            inputFilePath: "/tmp/测试 输入.txt"
        )
        #expect(argv == ["run", "快速翻译 多才多艺 (中文)", "-i", "/tmp/测试 输入.txt"])
    }
}
