import XCTest
@testable import MesclaCore

final class MesclaCoreTests: XCTestCase {
    var root: URL!, a: URL!, b: URL!
    let fm = FileManager.default
    let old = Date(timeIntervalSince1970: 1_600_000_000), recent = Date(timeIntervalSince1970: 1_700_000_000)

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        a = root.appendingPathComponent("a/Projeto"); b = root.appendingPathComponent("b/Projeto")
        try fm.createDirectory(at: a, withIntermediateDirectories: true)
        try fm.createDirectory(at: b, withIntermediateDirectories: true)
        root = root.resolvingSymlinksInPath(); a = a.resolvingSymlinksInPath(); b = b.resolvingSymlinksInPath()
    }
    override func tearDown() { _ = try? fm.removeItem(at: root) }

    func write(_ base: URL, _ path: String, _ text: String, _ date: Date? = nil) throws {
        let url = base.appendingPathComponent(path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        try fm.setAttributes([.modificationDate: date ?? old], ofItemAtPath: url.path)
    }
    func read(_ base: URL, _ path: String) -> String? { try? String(contentsOf: base.appendingPathComponent(path), encoding: .utf8) }
    func plan(_ comparison: Comparison = .sizeAndDate) throws -> CopyPlan {
        try Planner.analyse(source: a, target: b, comparison: comparison)
    }
    func run(_ policy: ConflictPolicy, trash: Bool = false, verify: Bool = false) throws -> CopyReport {
        Copier.run(try plan(), options: .init(policy: policy, trashReplaced: trash, verify: verify))
    }
    func assertNoLeftovers() {
        let all = fm.enumerator(atPath: b.path)?.compactMap { $0 as? String } ?? []
        XCTAssertFalse(all.contains { $0.contains(partialPrefix) }, "\(all)")
    }

    func testMergeAddsMissingAndKeepsTheRest() throws {
        try write(a, "novo/dentro/x.txt", "x"); try write(a, "igual.txt", "i"); try write(a, "Canção.txt", "ç")
        try write(b, "igual.txt", "i"); try write(b, "so-no-destino.txt", "fica")
        try fm.createDirectory(at: a.appendingPathComponent("vazia"), withIntermediateDirectories: true)
        let report = try run(.keepExisting, verify: true)
        XCTAssertEqual(report.copied, 2); XCTAssertTrue(report.failures.isEmpty)
        XCTAssertEqual(read(b, "novo/dentro/x.txt"), "x"); XCTAssertEqual(read(b, "so-no-destino.txt"), "fica")
        XCTAssertTrue(fm.fileExists(atPath: b.appendingPathComponent("vazia").path))
        XCTAssertTrue(try plan().items.allSatisfy { $0.status == .identical })
        assertNoLeftovers()
    }

    func testPolicies() throws {
        func reset() throws {
            try write(a, "origem-nova.txt", "origem", recent); try write(b, "origem-nova.txt", "destino!", old)
            try write(a, "origem-velha.txt", "origem", old); try write(b, "origem-velha.txt", "destino!", recent)
        }
        try reset(); _ = try run(.keepExisting)
        XCTAssertEqual(read(b, "origem-nova.txt"), "destino!"); XCTAssertEqual(read(b, "origem-velha.txt"), "destino!")
        try reset(); XCTAssertEqual(try run(.keepNewest).replaced, 1)
        XCTAssertEqual(read(b, "origem-nova.txt"), "origem"); XCTAssertEqual(read(b, "origem-velha.txt"), "destino!")
        try reset(); XCTAssertEqual(try run(.replace).replaced, 2)
        XCTAssertEqual(read(b, "origem-velha.txt"), "origem")
        XCTAssertEqual(read(a, "origem-velha.txt"), "origem")
        assertNoLeftovers()
    }

    func testKeepBothDoesNotPileUp() throws {
        try write(a, "f.txt", "origem", recent); try write(b, "f.txt", "destino!")
        XCTAssertEqual(try run(.keepBoth).duplicated, 1)
        XCTAssertEqual(try run(.keepBoth).duplicated, 0)
        XCTAssertEqual(read(b, "f.txt"), "destino!"); XCTAssertEqual(read(b, "f (2).txt"), "origem")
        XCTAssertNil(read(b, "f (3).txt"))
    }

    func testReplaceWithTrash() throws {
        try write(a, "mescla-teste.txt", "nova", recent); try write(b, "mescla-teste.txt", "antiga")
        let report = try run(.replace, trash: true)
        // Se o sistema não tiver Lixo, o arquivo antigo tem de ficar intacto.
        XCTAssertEqual(read(b, "mescla-teste.txt"), report.failures.isEmpty ? "nova" : "antiga")
        assertNoLeftovers()
    }

    func testTruncatedFileIsDetected() throws {
        try write(a, "video.mp4", "conteudo completo"); try write(b, "video.mp4", "conte")
        let item = try XCTUnwrap(plan().items.first)
        XCTAssertEqual(item.status, .different)
        XCTAssertEqual(item.action(.keepNewest), .keep); XCTAssertEqual(item.action(.replace), .replace)
    }

    func testContentComparison() throws {
        try write(a, "f", "abc", recent); try write(b, "f", "abc"); try write(a, "g", "abc"); try write(b, "g", "abd")
        XCTAssertEqual(try plan().items.map(\.status), [.different, .identical])
        XCTAssertEqual(try plan(.contents).items.map(\.status), [.identical, .different])
    }

    func testTypeConflictAndSymlinks() throws {
        try write(a, "coisa/x.txt", "x"); try write(b, "coisa", "sou arquivo")
        try fm.createSymbolicLink(atPath: a.appendingPathComponent("link").path, withDestinationPath: "nao-existe")
        // Um link no destino a apontar para fora não pode ser seguido.
        let outside = root.appendingPathComponent("fora")
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try write(a, "sub/y.txt", "y")
        try fm.createSymbolicLink(at: b.appendingPathComponent("sub"), withDestinationURL: outside)
        let report = try run(.replace)
        XCTAssertTrue(report.failures.isEmpty)
        XCTAssertEqual(read(b, "coisa"), "sou arquivo")
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: b.appendingPathComponent("link").path), "nao-existe")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: outside.path), [])
        XCTAssertEqual(try plan().items.filter { $0.status == .typeConflict }.count, 2)
    }

    func testPackagesAreAtomic() throws {
        try write(a, "P.app/Contents/novo.txt", "n", recent); try write(b, "P.app/Contents/antigo.txt", "a")
        let items = try plan().items
        XCTAssertEqual(items.map(\.source.kind), [.package]); XCTAssertEqual(items.first?.status, .different)
        XCTAssertEqual(try run(.replace, verify: true).replaced, 1)
        XCTAssertEqual(read(b, "P.app/Contents/novo.txt"), "n"); XCTAssertNil(read(b, "P.app/Contents/antigo.txt"))
        XCTAssertEqual(try plan().items.first?.status, .identical)
        assertNoLeftovers()
    }

    func testLockedFileAndMetadata() throws {
        try write(a, "pasta/preso.txt", "x")
        let from = a.appendingPathComponent("pasta/preso.txt"), to = b.appendingPathComponent("pasta/preso.txt")
        try fm.setAttributes([.immutable: true], ofItemAtPath: from.path)
        try fm.setAttributes([.modificationDate: old], ofItemAtPath: a.appendingPathComponent("pasta").path)
        XCTAssertTrue(try run(.keepExisting).failures.isEmpty)
        XCTAssertEqual(try fm.attributesOfItem(atPath: to.path)[.immutable] as? Bool, true)
        XCTAssertEqual(try fm.attributesOfItem(atPath: to.path)[.modificationDate] as? Date, old)
        XCTAssertEqual(try fm.attributesOfItem(atPath: b.appendingPathComponent("pasta").path)[.modificationDate] as? Date, old)
        for url in [from, to] { try fm.setAttributes([.immutable: false], ofItemAtPath: url.path) }
    }

    func testChangesAfterAnalysisAreNotOverwritten() throws {
        try write(a, "novo.txt", "origem"); try write(a, "rep.txt", "origem", recent); try write(b, "rep.txt", "antes!!")
        let stale = try plan()
        try write(b, "novo.txt", "apareceu"); try write(b, "rep.txt", "editado agora", recent)
        let report = Copier.run(stale, options: .init(policy: .replace, trashReplaced: false))
        XCTAssertEqual(report.failures.count, 2)
        XCTAssertEqual(read(b, "novo.txt"), "apareceu"); XCTAssertEqual(read(b, "rep.txt"), "editado agora")
        assertNoLeftovers()
    }

    func testCancelLeavesNoPartialFile() throws {
        let big = a.appendingPathComponent("grande.bin")
        try Data(count: 64 << 20).write(to: big)
        let token = CancelToken()
        let report = Copier.run(try plan(), options: .init(), cancel: token) { if $0.bytesDone > 0 || $0.filesTotal > 0 { token.cancel() } }
        XCTAssertTrue(report.cancelled)
        XCTAssertFalse(fm.fileExists(atPath: b.appendingPathComponent("grande.bin").path))
        assertNoLeftovers()
    }

    func testTargetRules() throws {
        let disk = root.appendingPathComponent("b")
        XCTAssertEqual(Planner.target(source: a, chosen: disk, contentsOnly: false).path, b.path)
        XCTAssertEqual(Planner.target(source: a, chosen: b, contentsOnly: false).path, b.path)
        XCTAssertEqual(Planner.target(source: a, chosen: disk, contentsOnly: true).path, disk.path)
        XCTAssertThrowsError(try Planner.analyse(source: a, target: a))
        XCTAssertThrowsError(try Planner.analyse(source: a, target: a.appendingPathComponent("dentro")))
        XCTAssertThrowsError(try Planner.analyse(source: a, target: a.deletingLastPathComponent()))
        XCTAssertThrowsError(try Planner.analyse(source: a, target: root.appendingPathComponent("sem/disco")))
    }

    func testCreatesTargetWhenMissing() throws {
        try write(a, "x.txt", "x")
        let fresh = root.appendingPathComponent("b/Outro")
        let report = Copier.run(try Planner.analyse(source: a, target: fresh), options: .init())
        XCTAssertEqual(report.copied, 1); XCTAssertEqual(read(fresh, "x.txt"), "x")
    }
}
