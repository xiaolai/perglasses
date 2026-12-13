import Foundation
import Testing
@testable import PerglassesLauncher

@Suite struct BrowserProviderTests {
    @Test func chromiumBookmarksParserExtractsNestedFoldersAndSkipsUnsafeSchemes() {
        let sampleJSON = """
        {
          "checksum": "abc",
          "roots": {
            "bookmark_bar": {
              "name": "Bookmarks Bar",
              "type": "folder",
              "children": [
                {
                  "name": "Engineering",
                  "type": "folder",
                  "children": [
                    {
                      "name": "Swift.org Documentation",
                      "type": "url",
                      "url": "https://www.swift.org/documentation/"
                    },
                    {
                      "name": "中文技术博客",
                      "type": "url",
                      "url": "https://blog.example.cn/swift-concurrency"
                    },
                    {
                      "name": "Duplicate Swift",
                      "type": "url",
                      "url": "https://www.swift.org/documentation"
                    },
                    {
                      "name": "Bookmarklet",
                      "type": "url",
                      "url": "javascript:void(0)"
                    },
                    {
                      "name": "Chrome Settings",
                      "type": "url",
                      "url": "chrome://settings"
                    }
                  ]
                }
              ]
            },
            "other": {
              "name": "Other Bookmarks",
              "type": "folder",
              "children": [
                {
                  "name": "Café Guide München",
                  "type": "url",
                  "url": "https://guide.example.de/cafe"
                }
              ]
            }
          }
        }
        """

        let parsed = ChromiumBookmarksParser.parse(data: Data(sampleJSON.utf8), browser: .chrome)
        #expect(parsed.count == 3)
        #expect(parsed[0].title == "Swift.org Documentation")
        #expect(parsed[0].domain == "swift.org")
        #expect(parsed[0].folderPath == "Bookmarks Bar › Engineering")
        #expect(parsed[0].browser == .chrome)
        #expect(parsed[1].title == "中文技术博客")
        #expect(parsed[2].title == "Café Guide München")
        #expect(parsed[2].folderPath == "Other Bookmarks")
    }

    @Test func safariBookmarksParserExtractsPlistsAndSkipsMissingOrUnreadableFilesGracefully() throws {
        let plistObject: [String: Any] = [
            "WebBookmarkType": "WebBookmarkTypeList",
            "Title": "",
            "Children": [
                [
                    "WebBookmarkType": "WebBookmarkTypeList",
                    "Title": "BookmarksBar",
                    "Children": [
                        [
                            "WebBookmarkType": "WebBookmarkTypeLeaf",
                            "URLString": "https://developer.apple.com/design/",
                            "URIDictionary": ["title": "Apple Design Resources"],
                        ],
                        [
                            "WebBookmarkType": "WebBookmarkTypeLeaf",
                            "URLString": "javascript:alert(1)",
                            "URIDictionary": ["title": "Unsafe"],
                        ],
                    ],
                ],
                [
                    "WebBookmarkType": "WebBookmarkTypeList",
                    "Title": "com.apple.ReadingList",
                    "Children": [
                        [
                            "WebBookmarkType": "WebBookmarkTypeLeaf",
                            "URLString": "https://perglasses.com/roadmap",
                            "URIDictionary": ["title": "Perglasses Roadmap"],
                        ],
                    ],
                ],
            ],
        ]

        let binaryData = try PropertyListSerialization.data(fromPropertyList: plistObject, format: .binary, options: 0)
        let parsed = SafariBookmarksParser.parse(data: binaryData)
        #expect(parsed.count == 2)
        #expect(parsed[0].title == "Apple Design Resources")
        #expect(parsed[0].folderPath == "Favorites")
        #expect(parsed[0].browser == .safari)
        #expect(parsed[1].title == "Perglasses Roadmap")
        #expect(parsed[1].folderPath == "Reading List")

        // Missing file skips silently with zero crash
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("missing-safari-\(UUID().uuidString).plist")
        #expect(SafariBookmarksParser.parseFile(at: missing).isEmpty)

        // Unreadable file (simulating missing Full Disk Access) skips silently
        let locked = FileManager.default.temporaryDirectory
            .appendingPathComponent("locked-safari-\(UUID().uuidString).plist")
        try binaryData.write(to: locked)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: locked.path)
            try? FileManager.default.removeItem(at: locked)
        }
        #expect(SafariBookmarksParser.parseFile(at: locked).isEmpty)
    }

    @Test func browserIndexReloadsMultiBrowserHomeWithMtimeCacheAndMultilingualMatching() throws {
        let tempHome = FileManager.default.temporaryDirectory
            .appendingPathComponent("perglasses-browser-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempHome) }

        // Create mock Chrome Default/Bookmarks + Arc Default/Bookmarks + Safari Bookmarks.plist
        let chromeDir = tempHome.appendingPathComponent("Library/Application Support/Google/Chrome/Default", isDirectory: true)
        let arcDir = tempHome.appendingPathComponent("Library/Application Support/Arc/User Data/Default", isDirectory: true)
        let safariDir = tempHome.appendingPathComponent("Library/Safari", isDirectory: true)
        try FileManager.default.createDirectory(at: chromeDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: arcDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: safariDir, withIntermediateDirectories: true)

        let chromeJSON = """
        {
          "roots": {
            "bookmark_bar": {
              "name": "Bookmarks Bar",
              "type": "folder",
              "children": [
                { "name": "GitHub — Perglasses", "type": "url", "url": "https://github.com/xiaolai/perglasses" },
                { "name": "微信公众平台", "type": "url", "url": "https://mp.weixin.qq.com" }
              ]
            }
          }
        }
        """
        try Data(chromeJSON.utf8).write(to: chromeDir.appendingPathComponent("Bookmarks"))

        let arcJSON = """
        {
          "roots": {
            "bookmark_bar": {
              "name": "Favorites",
              "type": "folder",
              "children": [
                { "name": "Café Press Zürich", "type": "url", "url": "https://cafe.example.ch" }
              ]
            }
          }
        }
        """
        try Data(arcJSON.utf8).write(to: arcDir.appendingPathComponent("Bookmarks"))

        let safariPlist: [String: Any] = [
            "WebBookmarkType": "WebBookmarkTypeList",
            "Children": [
                [
                    "WebBookmarkType": "WebBookmarkTypeLeaf",
                    "URLString": "https://developer.apple.com/swift/",
                    "URIDictionary": ["title": "Swift Developer Portal"],
                ],
            ],
        ]
        let safariData = try PropertyListSerialization.data(fromPropertyList: safariPlist, format: .binary, options: 0)
        try safariData.write(to: safariDir.appendingPathComponent("Bookmarks.plist"))

        let index = BrowserIndex(bookmarksEnabled: true, openTabsEnabled: true, homeDirectory: tempHome)
        index.reloadBookmarksSync()
        #expect(index.allBookmarks.count == 4)

        // Multilingual Pinyin + Latin diacritic + domain matching
        #expect(index.matchBookmarks("weixin").first?.url.host == "mp.weixin.qq.com")
        #expect(index.matchBookmarks("wxgzpt").first?.url.host == "mp.weixin.qq.com")
        #expect(index.matchBookmarks("cafe zurich").first?.browser == .arc)
        #expect(index.matchBookmarks("developer.apple.com").first?.browser == .safari)

        // Open Tabs deduplication against bookmarks
        let openTab = BrowserTab(
            title: "GitHub — Perglasses",
            url: URL(string: "https://github.com/xiaolai/perglasses/")!,
            browser: .chrome,
            windowIndex: 1,
            tabIndex: 3
        )
        index.loadTabFixtures([openTab])
        let matchedTabs = index.matchTabs("perglasses")
        #expect(matchedTabs.count == 1)
        let dedupedBookmarks = index.matchBookmarks(
            "perglasses",
            excludingNormalizedURLs: Set(matchedTabs.map(\.normalizedURLKey))
        )
        #expect(dedupedBookmarks.isEmpty)

        // Per-browser toggle filtering
        index.enabledBrowsers = [.safari]
        #expect(index.matchBookmarks("weixin").isEmpty)
        #expect(index.matchBookmarks("swift").first?.browser == .safari)
        #expect(index.matchTabs("perglasses").isEmpty)
    }

    @Test func openTabScriptParserAndOptInDisabledState() {
        let rawOutput = """
        1\t1\tApple Developer\thttps://developer.apple.com
        1\t2\tLocal File\tfile:///tmp/secret.html
        2\t1\tPerglasses Docs\thttps://perglasses.com/docs
        """
        let tabs = BrowserTabScriptParser.parseOutput(rawOutput, browser: .safari)
        #expect(tabs.count == 2)
        #expect(tabs[0].windowIndex == 1 && tabs[0].tabIndex == 1)
        #expect(tabs[0].domain == "developer.apple.com")
        #expect(tabs[1].windowIndex == 2 && tabs[1].tabIndex == 1)

        // Disabled state is strictly opt-in (zero disk/AppleScript work, zero matches)
        let disabled = BrowserIndex(bookmarksEnabled: false, openTabsEnabled: false)
        disabled.refreshBookmarksIfEnabled()
        disabled.refreshOpenTabsIfEnabled(runningBundleIDs: ["com.apple.Safari", "com.google.Chrome"])
        #expect(disabled.matchBookmarks("apple").isEmpty)
        #expect(disabled.matchTabs("apple").isEmpty)
    }
}
