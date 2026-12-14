import XCTest
@testable import MeiConnectCore

final class MoveTests: XCTestCase {
    private func item(_ id: String, _ children: [Item]? = nil) -> Item {
        var item = Item(type: children == nil ? .ssh : .folder, name: id, children: children)
        item.id = id
        return item
    }

    private func document() -> MeiDocument {
        MeiDocument(name: "T", items: [item("f", [item("a"), item("b"), item("g", [item("c")])]), item("h", []), item("x")])
    }

    private func order(_ items: [Item]) -> String {
        items.map { $0.children == nil ? $0.id : "\($0.id)[\(order($0.children!))]" }.joined(separator: " ")
    }

    private func moved(_ id: String, _ place: DropPlace) -> String? {
        var document = document()
        let before = document
        guard document.move(id: id, to: place) else {
            XCTAssertEqual(document, before)
            return nil
        }
        return order(document.items)
    }

    func testOutOfAFolder() {
        XCTAssertEqual(moved("a", .bottom), "f[b g[c]] h[] x a")
        XCTAssertEqual(moved("c", .top), "c f[a b g[]] h[] x")
        XCTAssertEqual(moved("a", .before("x")), "f[b g[c]] h[] a x")
        XCTAssertEqual(moved("c", .after("a")), "f[a c b g[]] h[] x")
        XCTAssertEqual(moved("g", .after("f")), "f[a b] g[c] h[] x")
    }

    func testIntoAFolder() {
        XCTAssertEqual(moved("x", .into("f")), "f[a b g[c] x] h[]")
        XCTAssertEqual(moved("f", .into("h")), "h[f[a b g[c]]] x")
        XCTAssertNil(moved("a", .into("f")), "it is already there")
        XCTAssertNil(moved("a", .into("x")), "not a folder")
    }

    func testOrderWithinAFolder() {
        XCTAssertEqual(moved("b", .before("a")), "f[b a g[c]] h[] x")
        XCTAssertEqual(moved("a", .after("g")), "f[b g[c] a] h[] x")
        XCTAssertEqual(moved("f", .bottom), "h[] x f[a b g[c]]")
    }

    func testNeverIntoOrNextToItself() {
        for place in [DropPlace.into("f"), .into("g"), .before("f"), .after("f"), .before("a"), .after("c")] {
            XCTAssertNil(moved("f", place))
        }
        XCTAssertNil(moved("a", .after("a")))
        XCTAssertNil(moved("gone", .bottom))
        XCTAssertNil(moved("a", .before("gone")))
    }
}
