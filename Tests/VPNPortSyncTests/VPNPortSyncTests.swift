import XCTest
@testable import VPNPortSync

final class QBittorrentFileTests: XCTestCase {
    private let sample = #"""
    [Application]
    FileLogger\Enabled=true

    [BitTorrent]
    Session\DefaultSavePath=/Users/me/Downloads
    Session\Port=1234
    Session\Interface=utun2
    Session\InterfaceName=utun2

    [Preferences]
    General\Locale=fr
    WebUI\Password_PBKDF2="@ByteArray(abc=def==)"

    """#

    func testParse() {
        let values = QBittorrentConfig.parse(sample)
        XCTAssertEqual(values.listenPort, 1234)
        XCTAssertEqual(values.networkInterface, "utun2")
    }

    func testOnlyTheWantedLinesChange() {
        let updated = QBittorrentConfig.updated(sample, port: 41756, interface: "utun4", silenceQuitPrompt: true)
        XCTAssertEqual(updated, #"""
        [Application]
        FileLogger\Enabled=true

        [BitTorrent]
        Session\DefaultSavePath=/Users/me/Downloads
        Session\Port=41756
        Session\Interface=utun4
        Session\InterfaceName=utun4

        [Preferences]
        General\Locale=fr
        WebUI\Password_PBKDF2="@ByteArray(abc=def==)"
        General\ExitConfirm=false

        [Network]
        PortForwardingEnabled=false

        """#)
    }

    func testSecondWriteChangesNothing() {
        let once = QBittorrentConfig.updated(sample, port: 41756, interface: "utun4", silenceQuitPrompt: true)
        let twice = QBittorrentConfig.updated(once, port: 41756, interface: "utun4", silenceQuitPrompt: true)
        XCTAssertEqual(once, twice)
    }

    func testInterfaceAndPromptLeftAlone() {
        let updated = QBittorrentConfig.updated(sample, port: 5000, interface: nil, silenceQuitPrompt: false)
        XCTAssertEqual(QBittorrentConfig.parse(updated).networkInterface, "utun2")
        XCTAssertFalse(updated.contains("ExitConfirm"))
    }

    func testEmptyFile() {
        let values = QBittorrentConfig.parse(
            QBittorrentConfig.updated("", port: 5000, interface: "utun4", silenceQuitPrompt: true))
        XCTAssertEqual(values.listenPort, 5000)
        XCTAssertEqual(values.networkInterface, "utun4")
    }
}

final class ParsingTests: XCTestCase {
    func testNATPMPAnswer() throws {
        // version 0, opcode 130 (TCP), result 0, epoch, internal 0, public 41756, lifetime 60
        let answer = Data([0, 130, 0, 0, 0, 0, 0, 1, 0, 0, 0xA3, 0x1C, 0, 0, 0, 60])
        let mapping = try NATPMP.parse(answer, proto: .tcp).get()
        XCTAssertEqual(mapping.publicPort, 41756)
        XCTAssertEqual(mapping.lifetime, 60)
        XCTAssertThrowsError(try NATPMP.parse(answer, proto: .udp).get())
        XCTAssertThrowsError(try NATPMP.parse(answer.prefix(8), proto: .tcp).get())
    }

    func testNATPMPRefusal() {
        let answer = Data([0, 130, 0, 3, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0])
        XCTAssertThrowsError(try NATPMP.parse(answer, proto: .tcp).get())
    }

    func testPIA() {
        XCTAssertEqual(PIA.parse("41756\n"), .port(41756))
        XCTAssertEqual(PIA.parse("Inactive\n"), .inactive)
        XCTAssertEqual(PIA.parse("Attempting"), .attempting)
        XCTAssertEqual(PIA.parse("Unavailable"), .unavailable)
        XCTAssertEqual(PIA.parse("Failed"), .failed)
        XCTAssertEqual(PIA.parse(""), .unknown)
        XCTAssertEqual(PIA.parse("0"), .unknown)
    }

    func testPortTestAnswer() {
        let yes = #"{ "ip": "192.0.2.1", "port": 41756, "reachable": true, "status": "open" }"#
        let no = #"{ "ip": "192.0.2.1", "port": 41756, "reachable": false, "status": "refused" }"#
        XCTAssertEqual(PortTest.parse(yes, port: 41756), .reachable)
        XCTAssertEqual(PortTest.parse(no, port: 41756), .unreachable("refused"))
        XCTAssertEqual(PortTest.parse(yes, port: 5000), .noAnswer)
        XCTAssertEqual(PortTest.parse("<html>Too many requests</html>", port: 41756), .noAnswer)
    }

    func testListener() {
        XCTAssertTrue(NetworkInfo.hasListener(lsofOutput: "p12\nf30\nn10.2.0.2:41756\n", port: 41756))
        XCTAssertTrue(NetworkInfo.hasListener(lsofOutput: "p12\nf30\nn*:41756\n", port: 41756))
        XCTAssertFalse(NetworkInfo.hasListener(lsofOutput: "p12\nn10.2.0.2:41756->1.2.3.4:51413\n", port: 41756))
        XCTAssertFalse(NetworkInfo.hasListener(lsofOutput: "", port: 41756))
    }

    /// Checks the real lsof on the machine running the tests.
    func testRealListener() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let port: Int = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { raw in
                guard Darwin.bind(fd, raw, length) == 0, Darwin.listen(fd, 1) == 0,
                      getsockname(fd, raw, &length) == 0 else { return 0 }
                return 1
            }
        } == 1 ? Int(UInt16(bigEndian: address.sin_port)) : 0
        XCTAssertGreaterThan(port, 0)
        let pid = ProcessInfo.processInfo.processIdentifier
        XCTAssertEqual(NetworkInfo.isListening(pid: pid, port: port), true)
        XCTAssertEqual(NetworkInfo.isListening(pid: pid, port: 1), false)
    }

    func testTunnelNames() {
        XCTAssertTrue(NetworkInfo.isTunnel("utun4"))
        XCTAssertFalse(NetworkInfo.isTunnel("en0"))
    }

    @MainActor
    func testVersions() {
        XCTAssertTrue(Updater.isNewer("0.6.0", than: "0.5.1"))
        XCTAssertTrue(Updater.isNewer("0.10.0", than: "0.9.9"))
        XCTAssertTrue(Updater.isNewer("0.6.0", than: "0.6.0-dev"))
        XCTAssertFalse(Updater.isNewer("0.6.0", than: "0.6.0"))
        XCTAssertFalse(Updater.isNewer("0.5.1", than: "0.6.0"))
    }
}

final class TranslationTests: XCTestCase {
    /// Same placeholders in the English key and its French translation.
    func testPlaceholdersMatch() throws {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/fr.lproj/Localizable.strings")
        let strings = try XCTUnwrap(NSDictionary(contentsOf: file) as? [String: String])
        XCTAssertGreaterThan(strings.count, 100)
        func placeholders(_ text: String) -> [String] {
            let regex = try! NSRegularExpression(pattern: #"%(?:\d\$)?(@|lld)"#)
            return regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
                .map { String(text[Range($0.range(at: 1), in: text)!]) }.sorted()
        }
        for (key, value) in strings {
            XCTAssertEqual(placeholders(key), placeholders(value), key)
        }
    }
}
