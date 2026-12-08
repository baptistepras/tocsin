import Testing
@testable import TocsinTestSupport
@testable import TocsinCore

@Suite("Level")
struct LevelTests {
    @Test("Precedence is red > orange > yellow > normal")
    func precedence() {
        #expect(Level.normal < .yellow)
        #expect(Level.yellow < .orange)
        #expect(Level.orange < .red)
        #expect([Level.yellow, .red, .normal, .orange].max() == .red)
    }

    @Test("Levels round-trip through JSON as lowercase names")
    func jsonNames() throws {
        let data: Data = try JSONEncoder().encode([Level.red, .normal])
        #expect(String(decoding: data, as: UTF8.self) == #"["red","normal"]"#)
        #expect(try JSONDecoder().decode([Level].self, from: data) == [.red, .normal])
    }
}
