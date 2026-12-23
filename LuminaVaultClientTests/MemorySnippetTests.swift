import Testing
@testable import LuminaVaultClient

struct MemorySnippetTests {
    @Test(arguments: [
        (
            "# City notes Tram line along the river. ## Related - [[coast-weekend]] - [[coffee-ratios]]",
            "City notes Tram line along the river. Related - coast-weekend - coffee-ratios",
        ),
        ("See [[weekly-review|my review]] and [the site](https://example.com/a).", "See my review and the site."),
        ("Cut short by the server [[coffee-rat…", "Cut short by the server coffee-rat…"),
        ("Cut in its label [[weekly-review|my rev…", "Cut in its label my rev…"),
        ("A picture ![[photo.png]] here", "A picture photo.png here"),
        ("**Bold** and `code`", "Bold and code"),
        ("Learn C# next, ticket #42, 2 * 3 * 4, snake_case", "Learn C# next, ticket #42, 2 * 3 * 4, snake_case"),
        ("Plain words stay as they are.", "Plain words stay as they are."),
        ("", ""),
    ])
    func `keeps the words and drops the marks`(source: String, expected: String) {
        #expect(source.plainMemorySnippet == expected)
    }
}
