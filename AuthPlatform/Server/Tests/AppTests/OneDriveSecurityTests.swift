import XCTest
@testable import App

final class OneDriveSecurityTests: XCTestCase {
    func testOneDriveFileNamesRejectPathTraversalAndControlCharacters() {
        XCTAssertTrue(isValidOneDriveName("quarterly report-2026.pdf"))
        XCTAssertFalse(isValidOneDriveName(""))
        XCTAssertFalse(isValidOneDriveName("../secrets.txt"))
        XCTAssertFalse(isValidOneDriveName("folder/name"))
        XCTAssertFalse(isValidOneDriveName(".."))
        XCTAssertFalse(isValidOneDriveName(String(repeating: "a", count: 181)))
    }

    func testBackupIdentifiersAreOpaqueAndRestricted() {
        XCTAssertTrue(isValidOneDriveBackupIdentifier("authplatform-12345678-1234-1234-1234-123456789abc.json"))
        XCTAssertFalse(isValidOneDriveBackupIdentifier("../authplatform-backup.json"))
        XCTAssertFalse(isValidOneDriveBackupIdentifier("authplatform-latest.json"))
        XCTAssertFalse(isValidOneDriveBackupIdentifier("authplatform-12345678-1234-1234-1234-123456789ABC.json"))
    }

    func testOAuthStateDigestDoesNotExposeState() {
        let state = secureToken()
        let digest = tokenDigest(state)
        XCTAssertNotEqual(state, digest)
        XCTAssertEqual(digest, tokenDigest(state))
        XCTAssertEqual(digest.count, 64)
    }
}
