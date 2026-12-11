import Foundation
import Testing

struct BundleIdentityTests {
    @Test func localizedAppNamesDistinguishTheTestHost() throws {
        let app = Bundle.main
        let names = [
            "com.prakashjoshipax.VoiceInk": "VoiceInk",
            "com.prakashjoshipax.VoiceInk.dev": "VoiceInkTestsHost"
        ]
        let expected = try #require(app.bundleIdentifier.flatMap { names[$0] })
        let keys = ["CFBundleName", "CFBundleDisplayName"]
        for key in keys {
            #expect(app.infoDictionary?[key] as? String == expected)
        }
        for language in app.localizations {
            guard let url = app.url(forResource: "InfoPlist", withExtension: "strings",
                                    subdirectory: nil, localization: language) else { continue }
            let strings = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
            let overrides = try #require(strings as? [String: String])
            for key in keys {
                #expect((overrides[key] ?? expected) == expected, "\(language) \(key)")
            }
        }
    }
}
