/// Seeded generator so randomized tests are reproducible.
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

func randomText(from alphabet: [String], maxPieces: Int, using rng: inout SplitMix64) -> String {
    let count = Int.random(in: 0...maxPieces, using: &rng)
    return (0..<count).map { _ in alphabet.randomElement(using: &rng)! }.joined()
}

extension String {
    /// Code-point view for exact comparisons (String == treats canonically equivalent text as equal).
    var scalarValues: [UInt32] { unicodeScalars.map(\.value) }
}
