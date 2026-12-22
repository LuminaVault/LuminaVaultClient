// LuminaVaultClient/LuminaVaultClientTests/DriveBackupClientTests.swift
// Paths, methods and bodies of `/v1/me/backup/drive*` against openapi.yaml.

import LuminaVaultShared
import XCTest
@testable import LuminaVaultClient

final class DriveBackupClientTests: XCTestCase {
    private var client: DriveBackupHTTPClient!

    override func setUp() {
        super.setUp()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        client = DriveBackupHTTPClient(client: BaseHTTPClient(session: URLSession(configuration: config)))
    }

    override func tearDown() {
        MockURLProtocol.handler = nil
        client = nil
        super.tearDown()
    }

    private func answer(_ method: String, _ path: String, status: Int = 200, _ json: String) {
        MockURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, method)
            XCTAssertEqual(request.url?.path, path)
            XCTAssertNil(request.url?.query)
            if method == "PUT" {
                let body = try JSONSerialization.jsonObject(with: request.bodyData() ?? Data()) as? [String: Int]
                XCTAssertEqual(body, ["enabled": 1, "intervalDays": 30])
            }
            let url = try XCTUnwrap(request.url)
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)
            return try (XCTUnwrap(response), Data(json.utf8))
        }
    }

    private static let status = """
    {"enabled":true,"intervalDays":30,"connected":true,"needsReauth":false,"accountEmail":"me@example.com",
     "lastRunAt":"2026-12-21T10:00:00Z","lastStatus":"failed","lastOkAt":"2026-12-20T10:00:00Z","lastBytes":5000000000}
    """

    func testStatus() async throws {
        answer("GET", "/v1/me/backup/drive", Self.status)
        let status = try await client.status()
        XCTAssertEqual(status.lastStatus, "failed")
        XCTAssertEqual(status.lastOkAt, ISO8601DateFormatter().date(from: "2026-12-20T10:00:00Z"))
        XCTAssertEqual(status.lastBytes, 5_000_000_000)
    }

    func testSave() async throws {
        answer("PUT", "/v1/me/backup/drive", Self.status)
        let status = try await client.save(DriveBackupPutRequest(enabled: true, intervalDays: 30))
        XCTAssertEqual(status.intervalDays, 30)
    }

    func testConnect() async throws {
        answer("POST", "/v1/me/backup/drive/connect", #"{"authorizeURL":"https://accounts.google.com/x"}"#)
        let start = try await client.connect()
        XCTAssertEqual(start.authorizeURL, "https://accounts.google.com/x")
    }

    func testRun() async throws {
        answer("POST", "/v1/me/backup/drive/run", status: 202, #"{"queued":false}"#)
        let response = try await client.run()
        XCTAssertFalse(response.queued)
    }

    func testDisconnect() async throws {
        answer("DELETE", "/v1/me/backup/drive", status: 204, "")
        try await client.disconnect()
    }
}

private extension URLRequest {
    /// MockURLProtocol strips httpBody when the request becomes a body-stream.
    /// Re-materialise it for assertion.
    func bodyData() -> Data? {
        if let body = httpBody {
            return body
        }
        guard let stream = httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
        defer { buf.deallocate() }
        while stream.hasBytesAvailable {
            let read = stream.read(buf, maxLength: 4096)
            if read <= 0 {
                break
            }
            data.append(buf, count: read)
        }
        return data
    }
}
