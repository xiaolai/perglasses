import Testing
@testable import PerglassesCore

@Suite struct ResultGroupKindTests {
    @Test func imagesUnifiesScreenshotsAndImages() {
        #expect(ResultGroupKind(.screenshot) == .images)
        #expect(ResultGroupKind(.image) == .images)
        #expect(ResultGroupKind.images.kinds == Set([.screenshot, .image]))
        #expect(ResultGroupKind.files == [.images, .documents, .video, .audio])
        #expect(ResultGroupKind.allCases == [.images, .documents, .video, .audio, .code])
    }

    @Test func legacyScreenshotsFilterMigratesToImagesAndDefaultsToAll() {
        #expect(ResultGroupKind(scopeName: "screenshots") == .images)
        #expect(ResultGroupKind(scopeName: "Screenshots") == .images)
        #expect(ResultGroupKind(scopeName: "screenshot") == .images)
        #expect(ResultGroupKind(scopeName: "images") == .images)
        #expect(ResultGroupKind(scopeName: "documents") == .documents)
        #expect(ResultGroupKind(scopeName: "video") == .video)
        #expect(ResultGroupKind(scopeName: "audio") == .audio)
        #expect(ResultGroupKind(scopeName: "code") == .code)
        #expect(ResultGroupKind(scopeName: "all") == nil)
        #expect(ResultGroupKind(scopeName: "") == nil)

        #expect(ResultGroupKind.resolvedFilter(persistedName: nil, hasCode: true) == nil)
        #expect(ResultGroupKind.resolvedFilter(persistedName: "all", hasCode: true) == nil)
        #expect(ResultGroupKind.resolvedFilter(persistedName: "screenshots", hasCode: false) == .images)
        #expect(ResultGroupKind.resolvedFilter(persistedName: "code", hasCode: false) == nil)
        #expect(ResultGroupKind.resolvedFilter(persistedName: "code", hasCode: true) == .code)
    }
}
