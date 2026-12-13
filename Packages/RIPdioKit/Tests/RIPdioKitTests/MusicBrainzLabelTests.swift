import Foundation
import Testing
@testable import RIPdioKit

@Suite struct MusicBrainzLabelTests {
    static let subPop = "38dc88de-7720-4100-9d5b-3cdc41b0c474"
    static let warner = "7306f7ec-97d1-45d8-bda5-d51c5c901b4c"

    /// Same rig as the artist tests: a stubbed session, no throttle wait, a temp cache directory.
    func rig(fixture name: String? = nil, body: String = "{}", status: Int = 200) throws
        -> (MusicBrainzLookup, Stub) {
        let (mb, stub, _, _) = try MusicBrainzLookupTests().rig(fixture: name, body: body, status: status)
        return (mb, stub)
    }

    // MARK: Types

    @Test func detailLineJoinsNonEmptyParts() {
        #expect(RecordLabel(id: "a", name: "A", type: "Original Production", area: "United States", beginYear: 1979).detailLine
                == "Original Production \u{00B7} United States \u{00B7} since 1979")
        #expect(RecordLabel(id: "a", name: "A", beginYear: 1979, endYear: 2004).detailLine == "1979\u{2013}2004")
        #expect(RecordLabel(id: "a", name: "A", area: "Japan", endYear: 2004).detailLine == "Japan \u{00B7} until 2004")
        #expect(RecordLabel(id: "a", name: "A").detailLine == "")
    }

    // MARK: Search

    @Test func labelSearchQueryShapeAndFilter() async throws {
        let (mb, stub) = try rig(fixture: "label-search-sub-pop")
        let found = try await mb.searchLabels("Sub Pop", limit: 6)
        let req = try #require(stub.requests.first)
        #expect(req.url?.path == "/ws/2/label")
        let q = SpotifyAPITests.query(req)
        #expect(q["query"] == #"label:"Sub Pop""#)
        #expect(q["limit"] == "18")
        #expect(found.first == RecordLabel(id: Self.subPop, name: "Sub Pop Records", type: "Original Production",
                                           area: "United States", beginYear: 1979))
        // The 45 and 90 Publishers and the score-59 label are dropped; the score-60 Imprint stays.
        #expect(found.map(\.name) == ["Sub Pop Records", "Sub Pop Japan"])
        #expect(try await rig(fixture: "label-search-sub-pop").0.searchLabels("Sub Pop", limit: 1).count == 1)
    }

    @Test func labelSearchLimitSentIsCappedAtTwentyFive() async throws {
        let (mb, stub) = try rig(fixture: "label-search-sub-pop")
        _ = try await mb.searchLabels("Sub Pop", limit: 20)
        #expect(SpotifyAPITests.query(try #require(stub.requests.first))["limit"] == "25")
    }

    @Test func labelSearchEscapesQuotes() async throws {
        let (mb, stub) = try rig(body: #"{"labels":[]}"#)
        _ = try await mb.searchLabels(#"Don't "Look" Back"#, limit: 6)
        #expect(SpotifyAPITests.query(try #require(stub.requests.first))["query"] == #"label:"Don't \"Look\" Back""#)
        let (mb2, stub2) = try rig()
        #expect(try await mb2.searchLabels("   ", limit: 6) == [])
        #expect(stub2.requests.isEmpty)
    }

    // MARK: Lookup

    @Test func labelLookupCachedInMemory() async throws {
        let (mb, stub) = try rig(fixture: "label-lookup-sub-pop")
        let a = try await mb.label(id: Self.subPop)
        let b = try await mb.label(id: Self.subPop)
        #expect(a == b)
        #expect(a?.name == "Sub Pop Records")
        #expect(a?.beginYear == 1979)
        #expect(stub.requests.count == 1)
        #expect(stub.requests.first?.url?.path == "/ws/2/label/\(Self.subPop)")
        #expect(try await mb.label(id: "not-an-mbid") == nil)
        #expect(stub.requests.count == 1)
    }

    @Test func labelLookup404ReturnsNil() async throws {
        let (mb, stub) = try rig(body: "{}", status: 404)
        #expect(try await mb.label(id: Self.subPop) == nil)
        #expect(try await mb.label(id: Self.subPop) == nil)
        #expect(stub.requests.count == 1)
    }

    @Test func labelLookupFailureIsNotCached() async throws {
        let (mb, stub) = try rig(body: "{}", status: 500)
        await #expect(throws: DiscoveryError.self) { _ = try await mb.label(id: Self.subPop) }
        await #expect(throws: DiscoveryError.self) { _ = try await mb.label(id: Self.subPop) }
        #expect(stub.requests.count == 2)
    }

    // MARK: Catalog

    @Test func labelReleasesQueryShape() async throws {
        let (mb, stub) = try rig(fixture: "release-search-label-sub-pop")
        let page = try await mb.labelReleases(labelID: Self.subPop, years: 2024...2027, offset: 100)
        let req = try #require(stub.requests.first)
        #expect(req.url?.path == "/ws/2/release")
        let q = SpotifyAPITests.query(req)
        #expect(q["query"] == "laid:\(Self.subPop) AND primarytype:album AND status:official AND date:[2024 TO 2027]")
        #expect(q["limit"] == "100")
        #expect(q["offset"] == "100")
        #expect(page.total == 198)
        #expect(page.releases.count == 4)
        let first = page.releases[0]
        #expect(first.groupID == "56c79d5a-49e4-4506-b3f1-fbb13896b9dc")
        #expect(first.artist == "Quasi")
        #expect(first.title == "Breaking the Balls of History")
        #expect(first.date == "2023-02-10")
        #expect(first.secondaryTypes == ["Live"])
        #expect(page.releases[1].date == "")
        #expect(page.releases[1].secondaryTypes == [])
        #expect(page.releases[2].secondaryTypes == ["Compilation", "DJ-mix"])
    }

    @Test func labelReleasesUndatedProbeHasNoDateClause() async throws {
        let (mb, stub) = try rig(fixture: "release-search-label-sub-pop")
        let page = try await mb.labelReleases(labelID: Self.subPop, years: nil, offset: 0)
        let q = SpotifyAPITests.query(try #require(stub.requests.first))
        #expect(q["query"] == "laid:\(Self.subPop) AND primarytype:album AND status:official")
        #expect(q["limit"] == "100")
        #expect(q["offset"] == nil)
        #expect(page.total == 198)
    }

    @Test func labelReleasesBadIDSendsNothing() async throws {
        let (mb, stub) = try rig()
        let page = try await mb.labelReleases(labelID: "nope", years: 2024...2027, offset: 0)
        #expect(page == LabelReleasePage(releases: [], total: 0))
        #expect(stub.requests.isEmpty)
    }

    // MARK: Album labels

    @Test func barcodeLabelsMajority() async throws {
        let (mb, stub) = try rig(fixture: "release-search-barcode-bleach")
        let labels = try await mb.releaseLabels(barcode: "098787003420")
        let q = SpotifyAPITests.query(try #require(stub.requests.first))
        #expect(q["query"] == "barcode:098787003420")
        #expect(q["limit"] == "10")
        #expect(stub.requests.first?.url?.path == "/ws/2/release")
        // Warner Music Canada is on 1 of 4 releases: under half.
        #expect(labels.map(\.id) == [Self.subPop])
        #expect(labels.first?.name == "Sub Pop Records")
    }

    @Test func barcodeNoLabelAndInputCleaning() async throws {
        let (mb, _) = try rig(fixture: "release-search-no-label")
        #expect(try await mb.releaseLabels(barcode: "098787003420") == [])
        let (mb2, stub2) = try rig(fixture: "release-search-barcode-bleach")
        _ = try await mb2.releaseLabels(barcode: "0987-8700 3420")
        #expect(SpotifyAPITests.query(try #require(stub2.requests.first))["query"] == "barcode:098787003420")
        let (mb3, stub3) = try rig()
        #expect(try await mb3.releaseLabels(barcode: " - ") == [])
        #expect(stub3.requests.isEmpty)
    }

    @Test func titleArtistFallbackNormalized() async throws {
        let (mb, stub) = try rig(fixture: "release-search-title-bleach")
        let labels = try await mb.releaseLabels(artist: "Nirvana", title: "Bleach")
        let q = SpotifyAPITests.query(try #require(stub.requests.first))
        #expect(q["query"] == #"release:"Bleach" AND artist:"Nirvana" AND status:official"#)
        #expect(q["limit"] == "10")
        // "Bleach (Deluxe Edition)" by Nirvana counts; "Bleach" by "Nirvana Tribute Band" does not.
        #expect(labels.map(\.id) == [Self.subPop])
    }

    @Test(arguments: [
        ("Abbey Road (Remastered 2009)", "Abbey Road"),
        ("Bleach (Deluxe Edition)", "Bleach"),
        ("Sgt. Pepper's Lonely Hearts Club Band - Remastered 2009", "Sgt. Pepper's Lonely Hearts Club Band"),
        ("Nevermind [30th Anniversary Super Deluxe]", "Nevermind"),
        ("Live (at Leeds)", "Live (at Leeds)"),
        ("Blue - Live", "Blue - Live"),
        ("(Deluxe Edition)", "(Deluxe Edition)"),
    ])
    func titleFallbackDropsOneEditionSuffix(spotifyTitle: String, sent: String) async throws {
        let (mb, stub) = try rig(body: #"{"releases":[]}"#)
        _ = try await mb.releaseLabels(artist: "A", title: spotifyTitle)
        #expect(SpotifyAPITests.query(try #require(stub.requests.first))["query"]
                == "release:\"\(sent)\" AND artist:\"A\" AND status:official")
    }

    @Test func titleFallbackMatchesAgainstTheShortenedTitle() async throws {
        // MusicBrainz has "Bleach" and "Bleach (Deluxe Edition)": both still count.
        let (mb, _) = try rig(fixture: "release-search-title-bleach")
        #expect(try await mb.releaseLabels(artist: "Nirvana", title: "Bleach (Remastered 2009)").map(\.id) == [Self.subPop])
    }

    @Test func titleArtistEscapesAndSkipsBlank() async throws {
        let (mb, stub) = try rig(body: #"{"releases":[]}"#)
        #expect(try await mb.releaseLabels(artist: #"The "Fall""#, title: "X") == [])
        #expect(SpotifyAPITests.query(try #require(stub.requests.first))["query"]
                == #"release:"X" AND artist:"The \"Fall\"" AND status:official"#)
        let (mb2, stub2) = try rig()
        #expect(try await mb2.releaseLabels(artist: "", title: "X") == [])
        #expect(stub2.requests.isEmpty)
    }

    @Test func labelChoiceRule() async throws {
        func release(_ labels: [(String, String)]) -> String {
            let info = labels.map { #"{"label":{"id":"\#($0.0)","name":"\#($0.1)"}}"# }.joined(separator: ",")
            return #"{"id":"r","title":"T","artist-credit":[{"name":"A"}],"release-group":{"id":"g"},"label-info":[\#(info)]}"#
        }
        let a = ("a0000000-0000-4000-8000-000000000001", "A"), b = ("b0000000-0000-4000-8000-000000000002", "B")
        let c = ("c0000000-0000-4000-8000-000000000003", "C"), none = (MusicBrainzLookup.noLabelID, "[no label]")
        // 5 releases: A on 3 (listed twice on one, counted once), B on 3, C on 2 (under ceil(5/2)=3), no-label on 5.
        let rs = [release([a, a, none]), release([b, a, none]), release([b, c, none]), release([a, b, c, none]), release([none])]
        let (mb, _) = try rig(body: #"{"releases":[\#(rs.joined(separator: ","))]}"#)
        let got = try await mb.releaseLabels(barcode: "123")
        // A and B tie on 3: A appeared first. C and the no-label ID drop out.
        #expect(got.map(\.name) == ["A", "B"])
        // At most two.
        let three = [release([a, b, c]), release([a, b, c])]
        let (mb2, _) = try rig(body: #"{"releases":[\#(three.joined(separator: ","))]}"#)
        #expect(try await mb2.releaseLabels(barcode: "123").map(\.name) == ["A", "B"])
    }
}
