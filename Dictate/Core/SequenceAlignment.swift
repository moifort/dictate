import Foundation

/// The alignments the app runs on words and characters: the longest common
/// subsequence and the edit distance, once for every caller.
nonisolated enum SequenceAlignment {
    /// Index pairs of the elements both sequences share, in order.
    ///
    /// Trims matching prefix and suffix first, then runs DP on a single flat
    /// buffer: typical single-word edits touch a tiny inner table instead of
    /// `a.count * b.count`.
    static func commonSubsequence<Element: Equatable>(_ a: [Element], _ b: [Element]) -> [(Int, Int)] {
        let countA = a.count
        let countB = b.count
        guard countA > 0, countB > 0 else { return [] }

        var prefix = 0
        let minCount = min(countA, countB)
        while prefix < minCount, a[prefix] == b[prefix] { prefix += 1 }
        if prefix == countA && prefix == countB {
            return (0..<countA).map { ($0, $0) }
        }

        var suffix = 0
        let remainingMin = minCount - prefix
        while suffix < remainingMin, a[countA - 1 - suffix] == b[countB - 1 - suffix] { suffix += 1 }

        var pairs: [(Int, Int)] = []
        pairs.reserveCapacity(minCount)
        for index in 0..<prefix { pairs.append((index, index)) }

        let innerA = countA - prefix - suffix
        let innerB = countB - prefix - suffix
        if innerA > 0, innerB > 0 {
            let cols = innerB + 1
            var table = [Int](repeating: 0, count: (innerA + 1) * cols)
            for i in stride(from: innerA - 1, through: 0, by: -1) {
                let row = i * cols
                let nextRow = row + cols
                let elemA = a[prefix + i]
                for j in stride(from: innerB - 1, through: 0, by: -1) {
                    if elemA == b[prefix + j] {
                        table[row + j] = table[nextRow + j + 1] + 1
                    } else {
                        table[row + j] = max(table[nextRow + j], table[row + j + 1])
                    }
                }
            }
            var i = 0
            var j = 0
            while i < innerA, j < innerB {
                if a[prefix + i] == b[prefix + j] {
                    pairs.append((prefix + i, prefix + j))
                    i += 1
                    j += 1
                } else if table[(i + 1) * cols + j] >= table[i * cols + j + 1] {
                    i += 1
                } else {
                    j += 1
                }
            }
        }

        for offset in 0..<suffix {
            pairs.append((countA - suffix + offset, countB - suffix + offset))
        }
        return pairs
    }

    /// Levenshtein distance, every insertion, deletion or substitution costing one.
    static func editDistance<Element: Equatable>(_ a: [Element], _ b: [Element]) -> Int {
        let countA = a.count
        let countB = b.count
        guard countA > 0 else { return countB }
        guard countB > 0 else { return countA }

        var prefix = 0
        let minCount = min(countA, countB)
        while prefix < minCount, a[prefix] == b[prefix] { prefix += 1 }
        if prefix == countA && prefix == countB { return 0 }

        var suffix = 0
        let remainingMin = minCount - prefix
        while suffix < remainingMin, a[countA - 1 - suffix] == b[countB - 1 - suffix] { suffix += 1 }

        let innerA = countA - prefix - suffix
        let innerB = countB - prefix - suffix
        guard innerA > 0 else { return innerB }
        guard innerB > 0 else { return innerA }

        var previous = Array(0...innerB)
        var current = [Int](repeating: 0, count: innerB + 1)
        for i in 1...innerA {
            current[0] = i
            let elemA = a[prefix + i - 1]
            for j in 1...innerB {
                let substitution = previous[j - 1] + (elemA == b[prefix + j - 1] ? 0 : 1)
                current[j] = min(substitution, previous[j] + 1, current[j - 1] + 1)
            }
            swap(&previous, &current)
        }
        return previous[innerB]
    }
}
