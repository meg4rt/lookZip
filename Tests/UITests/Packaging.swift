import ArchiveCore
import ArchiveUI
import Foundation
import Testing

@Test func documentAndExtensionTypesAgree() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()
    func plist(_ file: String) throws -> [String: Any] {
        let data = try Data(contentsOf: root.appendingPathComponent(file))
        return try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }
    let app = try plist("LookZip/Info.plist")
    let preview = try plist("LookZipPreview/Info.plist")
    let docs = try #require(app["CFBundleDocumentTypes"] as? [[String: Any]])
    let ext = try #require(preview["NSExtension"] as? [String: Any])
    let attributes = try #require(ext["NSExtensionAttributes"] as? [String: Any])
    #expect(ext["NSExtensionPointIdentifier"] as? String == "com.apple.quicklook.preview")
    let ids = try #require(attributes["QLSupportedContentTypes"] as? [String])
    #expect(ids == docs.first?["LSItemContentTypes"] as? [String])
    #expect(ids.contains("public.zip-archive"))
    #expect(ids.contains("org.7-zip.7-zip-archive"))
    #expect(
        try plist("LookZipPreview/LookZipPreview.entitlements")["com.apple.security.app-sandbox"] as? Bool
            == true)
}
