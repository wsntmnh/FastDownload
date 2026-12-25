import XCTest
@testable import FastDownload

final class FastDownloadTests: XCTestCase {
    func testMagnetParse() {
        let info = MagnetInfo.parse("magnet:?xt=urn:btih:ABCDEF0123456789ABCDEF0123456789ABCDEF01&dn=test.iso")
        XCTAssertEqual(info?.name, "test.iso")
    }
}
