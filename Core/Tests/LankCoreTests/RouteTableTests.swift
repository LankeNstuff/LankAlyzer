import XCTest
@testable import LankCore

final class RouteTableTests: XCTestCase {
    func message(index: UInt8, dst: [UInt8], gateway: [UInt8]) -> [UInt8] {
        func sockaddr(_ ip: [UInt8]) -> [UInt8] { [16, 2, 0, 0] + ip + [UInt8](repeating: 0, count: 8) }
        var h = [UInt8](repeating: 0, count: 92)
        let body = sockaddr(dst) + sockaddr(gateway)
        h[0] = UInt8(92 + body.count); h[4] = index; h[12] = 0b111
        return h + body
    }
    func testDefaultGateway() {
        let all = message(index: 9, dst: [0, 0, 0, 0], gateway: [10, 8, 0, 1]) + message(index: 4, dst: [172, 16, 0, 0], gateway: [192, 168, 1, 9])
            + message(index: 4, dst: [0, 0, 0, 0], gateway: [192, 168, 1, 1])
        XCTAssertEqual(RouteTable.defaultGateway(in: all[...], interfaceIndex: 4), IPv4("192.168.1.1"))
        XCTAssertNil(RouteTable.defaultGateway(in: all[...], interfaceIndex: 5))
        for n in 0 ..< all.count { XCTAssertNil(RouteTable.defaultGateway(in: all.prefix(n), interfaceIndex: 4)) }
        XCTAssertNil(RouteTable.defaultGateway(in: [UInt8](repeating: 0, count: 200)[...], interfaceIndex: 0))
    }
}
