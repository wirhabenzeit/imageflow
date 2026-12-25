import XCTest
@testable import ImageFlowBook

/// Which sites a template may reach, when the user is asked and what is kept of the answer: the rules of `editorNetwork` in desktop/document-session.ts.
final class TemplateTrustTests: XCTestCase {
    private let tiles = "https://tiles.example", maps = "https://*.maps.example", more = "https://more.example"
    private func template(_ hash: String? = "a", _ sites: [String]? = nil, isOwn: Bool = false) -> TemplateSites {
        TemplateSites(hash: hash, declared: sites ?? [tiles, maps], isOwn: isOwn)
    }
    private let unknown = TemplateTrust(nil)

    func testAnUnknownTemplateReachesNothingAndIsAskedAbout() {
        let gate = TemplateGate()
        XCTAssertEqual(gate.look(at: template(), unknown), TemplateGate.Step(question: [tiles, maps]))
    }

    func testATrustedBookReachesEverySiteWithoutAQuestion() {
        let gate = TemplateGate()
        let trust = TemplateTrust(TemplateTrust.adding([tiles, maps], hash: "a", to: nil))
        XCTAssertEqual(gate.look(at: template(), trust), TemplateGate.Step(allowed: [tiles, maps]))
        XCTAssertEqual(gate.look(at: template("b"), trust), TemplateGate.Step(allowed: [tiles, maps]), "nor once its template has changed")
    }

    func testANewSiteOfATrustedBookIsRecordedAndNamed() {
        let gate = TemplateGate()
        let trust = TemplateTrust(TemplateTrust.adding([tiles], hash: "a", to: nil))
        let step = gate.look(at: template("b", [tiles, more]), trust)
        XCTAssertEqual(step.allowed, [tiles, more])
        XCTAssertEqual(step.question, [])
        XCTAssertEqual(step.record, [more])
        XCTAssertEqual(step.recordHash, "b")
        XCTAssertEqual(step.notice, "This book’s template now also loads maps or data from https://more.example.")
        XCTAssertEqual(gate.look(at: template("b", [tiles, more]), trust.trusting([more])), TemplateGate.Step(allowed: [tiles, more]), "said once")
    }

    /// As one that was made or downloaded here: it has the mark, and no site yet.
    func testTheFirstSitesOfATrustedBookAreNoNews() {
        let gate = TemplateGate()
        let step = gate.look(at: template(), TemplateTrust(Data(#"{"trust:book":{"path":"trusted"}}"#.utf8)))
        XCTAssertEqual(step.allowed, [tiles, maps])
        XCTAssertEqual(step.record, [tiles, maps])
        XCTAssertNil(step.notice)
    }

    func testNotNowIsAskedAgainForAnotherTemplateAndAfterReopening() {
        var gate = TemplateGate()
        _ = gate.look(at: template(), unknown)
        gate.decline(template())
        XCTAssertEqual(gate.look(at: template(), unknown), TemplateGate.Step(), "not again for the same one")
        XCTAssertEqual(gate.look(at: template("b"), unknown).question, [tiles, maps], "its code changed")
        gate.decline(template("b"))
        XCTAssertEqual(gate.look(at: template("b", [tiles, maps, more]), unknown).question, [tiles, maps, more], "it wants more sites")
        XCTAssertEqual(gate.look(at: template(), unknown), TemplateGate.Step(), "back to the first one")
        let reopened = TemplateGate()
        XCTAssertEqual(reopened.look(at: template(), unknown).question, [tiles, maps])
    }

    func testAnOwnTemplateNeedsNoQuestionButItsBookIsNotTrustedForIt() {
        let gate = TemplateGate()
        XCTAssertEqual(gate.look(at: template(isOwn: true), unknown), TemplateGate.Step(allowed: [tiles, maps]), "and nothing is recorded")
        XCTAssertEqual(gate.look(at: template("edited", [tiles, maps, more]), unknown), TemplateGate.Step(question: [tiles, maps, more]), "changed while open: asked as any other")
        XCTAssertEqual(gate.look(at: template("edited"), unknown), TemplateGate.Step(question: [tiles, maps]), "also with the same sites")
        XCTAssertEqual(gate.look(at: template(isOwn: true), unknown), TemplateGate.Step(allowed: [tiles, maps]), "back to the own one")
    }

    func testNothingIsReachedWhileTheDeclarationsCannotBeRead() {
        let gate = TemplateGate(), trust = TemplateTrust(TemplateTrust.adding([tiles, maps], hash: "a", to: nil))
        XCTAssertEqual(gate.look(at: template(), trust).allowed, [tiles, maps])
        XCTAssertEqual(gate.look(at: nil, trust), TemplateGate.Step())
        XCTAssertEqual(gate.look(at: template("b"), trust), TemplateGate.Step(allowed: [tiles, maps]), "mended")
    }

    func testATemplateWithoutSitesOrWithoutAHashReachesNothing() {
        let gate = TemplateGate()
        XCTAssertEqual(gate.look(at: template("a", []), unknown), TemplateGate.Step())
        XCTAssertEqual(gate.look(at: template(nil), TemplateTrust(TemplateTrust.adding([tiles], hash: nil, to: nil))), TemplateGate.Step())
    }

    // MARK: The record

    func testTheRecordHasTheFormOfElectronsAndKeepsWhatElseIsInIt() {
        let before = Data(#"{"photo:one":{"path":"/a.jpg"},"network:https://old.example":{"path":"https://old.example","hash":"x"}}"#.utf8)
        let after = TemplateTrust.adding([tiles, "https://old.example"], hash: "a", to: before)
        XCTAssertEqual(String(decoding: after, as: UTF8.self), #"{"photo:one":{"path":"/a.jpg"},"network:https://old.example":{"path":"https://old.example","hash":"x"},"#
            + #""network:https://tiles.example":{"path":"https://tiles.example","hash":"a"},"trust:book":{"path":"trusted"}}"#)
        XCTAssertEqual(TemplateTrust(after).sites, ["https://old.example", tiles])
        XCTAssertEqual(String(decoding: TemplateTrust.withoutTrust(after), as: UTF8.self), #"{"photo:one":{"path":"/a.jpg"}}"#)
        let plain = Data(#"{ "photo:one": {"path":"/a.jpg"} }"#.utf8)
        XCTAssertEqual(TemplateTrust.withoutTrust(plain), plain)
    }

    func testABookWithSitesFromBeforeTheMarkIsTrusted() {
        XCTAssertTrue(TemplateTrust(Data(#"{"network:https://tiles.example":{"path":"https://tiles.example"}}"#.utf8)).isTrusted)
        XCTAssertFalse(TemplateTrust(Data(#"{"photo:one":{"path":"/a.jpg"},"folder:/b":{"path":"/b"}}"#.utf8)).isTrusted)
    }

    func testARecordThatCannotBeReadTrustsNothing() {
        for text in ["", "{", "[]", #""trust:book""#, #"{"trust:book":true}"#, #"{"trust:book":{}}"#, #"{"network:https://a.example":7}"#] {
            XCTAssertEqual(TemplateTrust(Data(text.utf8)), unknown, text)
        }
        let gate = TemplateGate()
        XCTAssertEqual(gate.look(at: template(), TemplateTrust(Data("{".utf8))).question, [tiles, maps])
    }
}
