import FBSimulatorControl
import Testing
@testable import AXe

@Suite("Agent native button selector index")
struct AgentModeNativeIdentityIndexTests {
    @Test func resolvesEachChainInTraversalOrder() throws {
        let chains = (0..<64).map { index in
            button(id: "id-\(index)", label: "Action \(index)", children: [
                button(id: "id-\(index)", label: "Action \(index)")
            ])
        }
        let index = try makeIndex(chains)
        for chain in chains.indices {
            for type in [nil, "Button"] {
                let id = index.entry(kind: .id, value: " id-\(chain) ", type: type)
                let label = index.entry(kind: .label, value: "Action \(chain)", type: type)
                #expect(id?.index == 2 * chain + 1 && id?.buttonLeaf == true)
                #expect(label?.index == id?.index && label?.buttonLeaf == true)
            }
            #expect(index.isButtonChainAncestor(at: 2 * chain))
            #expect(!index.isButtonChainAncestor(at: 2 * chain + 1))
        }
    }

    @Test func typeFiltersAndRawIdentifierAmbiguityRemainIndependent() throws {
        let chain = button(children: [button()])
        let matchingLabel = AXNodeFixture(type: "Group", identifier: "other", label: "Action")
        let paddedIdentifier = AXNodeFixture(type: "Group", identifier: " action ")
        let index = try makeIndex([chain, matchingLabel, paddedIdentifier])
        #expect(index.entry(kind: .label, value: "Action", type: nil)?.count == 3)
        #expect(index.entry(kind: .label, value: "Action", type: "Button")?.index == 1)
        #expect(index.entry(kind: .id, value: "action", type: nil)?.count == 3)
        #expect(index.entry(kind: .id, value: "action", type: "Button")?.index == 1)

        let sameRawIdentifier = AXNodeFixture(type: "Group", identifier: "action")
        let ambiguous = try makeIndex([chain, sameRawIdentifier])
        #expect(ambiguous.entry(kind: .id, value: "action", type: "Button")?.count == 2)
        #expect(ambiguous.entry(kind: .label, value: "Action", type: "Button")?.count == 2)
        #expect(!ambiguous.isButtonChainAncestor(at: 0))
    }

    @Test func incompleteTraversalCannotResolveAnEarlierChain() throws {
        let chain = button(children: [button()])
        let filler = Array(repeating: AXNodeFixture(type: "Group"), count: 4095)
        let index = try makeIndex([chain] + filler)
        #expect(index.entry(kind: .id, value: "action", type: "Button")?.count == 2)
        #expect(!index.isButtonChainAncestor(at: 0))
    }

    private func makeIndex(_ fixtures: [AXNodeFixture]) throws -> AgentModeSnapshot.NativeIdentityIndex {
        func flatten(_ node: FBSimulatorAXNode) -> [FBSimulatorAXNode] {
            [node] + node.children.flatMap(flatten)
        }
        let roots = try AXNodeFixture.decode(fixtures)
        return AgentModeSnapshot.NativeIdentityIndex(nodes: roots.flatMap(flatten), roots: roots)
    }

    private func button(id: String = "action", label: String = "Action", children: [AXNodeFixture] = []) -> AXNodeFixture {
        AXNodeFixture(type: "Button", identifier: id, label: label, role: "AXButton",
            frame: .init(x: 10, y: 20, width: 100, height: 40), pid: 17, enabled: true, hidden: false, children: children)
    }
}
