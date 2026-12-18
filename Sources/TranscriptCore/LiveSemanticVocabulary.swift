import Accelerate
import Foundation
import NaturalLanguage

/// Only terms in this meeting can be neighbors. Nothing is downloaded, sent or
/// written to disk. Keep the exact matcher usable while the system model loads.
final class LiveSemanticVocabulary: @unchecked Sendable {
    private static let worker = DispatchQueue(label: "LiveTranscript.answer-vocabulary", qos: .utility)
    private let lock = NSLock()
    private var ready = false
    private var model: NLEmbedding?
    private var vectors: [String: [Float]] = [:]
    private var cache: [String: [String: Double]] = [:]

    var isReady: Bool { lock.withLock { ready } }
    var isEnabled: Bool { lock.withLock { model != nil } }

    init(words: Set<String>) {
        guard !words.isEmpty else { ready = true; return }
        Self.worker.async { [weak self] in
            guard self != nil else { return }
            let model = NLEmbedding.wordEmbedding(for: .english)
            var vectors: [String: [Float]] = [:]
            if let model {
                for word in words {
                    // Typed notes can invalidate an index several times per second.
                    guard self != nil else { return }
                    vectors[word] = Self.vector(word, model: model)
                }
            }
            guard let self else { return }
            self.lock.withLock {
                self.model = model
                self.vectors = vectors
                self.ready = true
            }
        }
    }

    private static func vector(_ word: String, model: NLEmbedding) -> [Float]? {
        guard word.count >= 4, word.count <= 36, word.allSatisfy(\.isLetter),
              let raw = model.vector(for: word) else { return nil }
        let data = raw.map(Float.init)
        let norm = sqrt(vDSP.dot(data, data))
        guard norm > 0 else { return nil }
        return vDSP.divide(data, norm)
    }

    /// A similar term is partial evidence. Keep the nearest few and require
    /// independent corroboration in the same prompt or answer passage.
    func neighbors(of word: String) -> [String: Double] {
        lock.withLock {
            guard let model else { return [:] }
            if let hit = cache[word] { return hit }
            if cache.count >= 256 { cache.removeAll(keepingCapacity: true) }
            var result = [String: Double]()
            if let query = vectors[word] ?? Self.vector(word, model: model) {
                for (term, candidate) in vectors where term != word {
                    let cosine = vDSP.dot(query, candidate)
                    if cosine >= 0.54 { result[term] = min(0.85, Double(cosine)) }
                }
            }
            if result.count > 4 {
                let threshold = result.values.sorted(by: >)[3]
                result = result.filter { $0.value >= threshold }
            }
            cache[word] = result
            return result
        }
    }
}
