import Foundation
import XCTest
@testable import ToughTrialV2Core

final class V2SafeSiteSearchTests: XCTestCase {
    func testPublicSiteSearchSurvivesValidationAndTraceRoundTrip() throws {
        for query in ["site:swift.org Swift documentation", "Swift site:docs.swift.org", "SITE:developer.apple.com Swift"] {
            let safe = try XCTUnwrap(V2AgentSafeSearchQuery(query))
            XCTAssertEqual(safe.value, query)
            XCTAssertEqual(try JSONDecoder().decode(V2AgentSafeSearchQuery.self, from: JSONEncoder().encode(safe)), safe)
        }
    }

    func testSiteOperatorDoesNotPermitURLsPrivateHostsOrEnvelopeDelimiters() {
        for query in ["site:127.0.0.1", "site:10.0.0.1", "site:localhost", "site:router.local", "site:[::1]",
                      "site:swift.org/path", "site:swift.org:443", "site:user@swift.org", "site:swift..org",
                      "site:-swift.org", "site:swift.org/../", "mysite:swift.org", "site:swift.org key=value",
                      "https://swift.org", "{\"query\":\"site:swift.org\"}", "site:swift.org\nheader"] {
            XCTAssertNil(V2AgentSafeSearchQuery(query))
        }
    }

    func testCredentialLikeSearchIsRejectedInsteadOfOnlyRedactedInTrace() {
        for query in ["sk-0000000000000000", "site:swift.org sk-0000000000000000", "Authorization: Bearer example",
                      "site:swift.org api_key", String(repeating: "Aa1_", count: 10)] {
            XCTAssertNil(V2AgentSafeSearchQuery(query))
        }
    }
}
