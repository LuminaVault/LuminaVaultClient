// LuminaVaultClient/LuminaVaultClientTests/VaultExportFileTests.swift
//
// "Export my data": the file handed to the share sheet. Its extension is what
// Files and the share sheet go by, so it has to match what the server sent.

import XCTest
@testable import LuminaVaultClient

@MainActor
final class VaultExportFileTests: XCTestCase {
    private static let archive = Data([0x50, 0x4B, 0x03, 0x04, 0x00, 0xFF])

    /// Exports through the real client, with the server answering `contentType`.
    private func export(contentType: String?) async throws -> URL {
        let lastExport = UserDefaults.standard.string(forKey: "her212.lastExportAt")
        defer { UserDefaults.standard.set(lastExport, forKey: "her212.lastExportAt") }
        let archive = Self.archive
        MockURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.path, "/v1/vault/export")
            XCTAssertNil(request.value(forHTTPHeaderField: "Accept"), "no format is asked for")
            let response = try HTTPURLResponse(
                url: XCTUnwrap(request.url),
                statusCode: 200,
                httpVersion: nil,
                headerFields: contentType.map { ["content-type": $0] },
            )
            return try (XCTUnwrap(response), archive)
        }
        defer { MockURLProtocol.handler = nil }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let http = BaseHTTPClient(session: URLSession(configuration: config))
        let vm = PrivacyDataViewModel(
            vaultClient: VaultHTTPClient(client: http),
            accountClient: MockAccountClient(),
            appState: AppState(),
            clearDevice: {},
        )

        await vm.exportData()

        var file: URL?
        if case let .ready(url) = vm.exportPhase {
            file = url
        }
        return try XCTUnwrap(file, "no file: \(vm.exportPhase)")
    }

    func testTheExtensionFollowsTheContentType() async throws {
        let cases: [(String?, String)] = [
            ("application/zip", ".zip"),
            ("Application/ZIP; charset=binary", ".zip"),
            ("application/x-zip-compressed", ".zip"),
            ("application/zip; name=start.zip", ".zip"),
            ("application/gzip", ".tar.gz"),
            ("application/x-tar", ".tar.gz"),
            ("application/X-GZIP", ".tar.gz"),
            ("application/octet-stream", ".bin"),
            (nil, ".bin"),
        ]
        for (contentType, ending) in cases {
            let url = try await export(contentType: contentType)
            defer { try? FileManager.default.removeItem(at: url) }

            XCTAssertTrue(
                url.lastPathComponent.hasSuffix(ending),
                "\(contentType ?? "no header"): \(url.lastPathComponent)",
            )
            XCTAssertEqual(try Data(contentsOf: url), Self.archive)
        }
    }
}
