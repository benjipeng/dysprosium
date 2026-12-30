import Foundation

extension BrowserInjectedScripts {
    /// Shared by the page-world attribute scriptlets and isolated cosmetic rules.
    /// A feed often inserts a card, then populates several descendants in the same turn.
    /// Keep one subtree per card and treat an attribute mutation as a single-element edit.
    static let mutationBatchJS = #"""
        function makeMutationBatch() {
            const trees = new Set(), singles = new Set();
            function add(node, subtree) {
                if (!node || node.nodeType !== 1 || trees.has(document)) return;
                if (subtree) trees.add(node);
                else singles.add(node);
                if (trees.size + singles.size > 512) {
                    // Bound retained DOM while scrolling or hidden. One recovery pass covers the batch.
                    trees.clear();
                    singles.clear();
                    trees.add(document);
                }
            }
            function covered(node) {
                if (node.isConnected === false) return true;
                for (let p = node.parentElement; p; p = p.parentElement) {
                    if (trees.has(p)) return true;
                }
                return false;
            }
            function take() {
                const roots = [], elements = [];
                if (trees.has(document)) {
                    roots.push(document);
                } else {
                    trees.forEach(function(n) { if (!covered(n)) roots.push(n); });
                    singles.forEach(function(n) { if (!trees.has(n) && !covered(n)) elements.push(n); });
                }
                trees.clear();
                singles.clear();
                return { roots: roots, elements: elements };
            }
            return { add: add, take: take, pending: function() { return trees.size || singles.size; } };
        }
        """#
}
