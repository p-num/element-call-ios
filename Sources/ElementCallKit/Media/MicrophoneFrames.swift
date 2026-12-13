//
// Copyright 2026 Element Creations Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

/// Owned by the drainer alone. A frame can only contain samples from one unmuted interval.
final nonisolated class MicrophoneFrames {
    private var generation: UInt64?
    private var pending = [Int16]()
    
    func read(from ring: PCMRingBuffer, tap: MicrophoneTap, resample: ([Int16]) -> [Int16]) -> Bool {
        guard let current = tap.activeGeneration else {
            pending.removeAll(keepingCapacity: true)
            generation = nil
            return false
        }
        if generation != current {
            pending.removeAll(keepingCapacity: true)
            guard tap.beginReading(current) else { return false }
            generation = current
        }
        let available = ring.availableToRead
        guard available >= 64 else { return false }
        var chunk = [Int16](repeating: 0, count: available)
        chunk.withUnsafeMutableBufferPointer { ring.read(into: $0) }
        pending += resample(chunk)
        return true
    }
    
    func isCurrent(tap: MicrophoneTap) -> Bool {
        generation != nil && tap.activeGeneration == generation
    }
    
    func nextFrame(tap: MicrophoneTap) -> [Int16]? {
        guard isCurrent(tap: tap), pending.count >= AudioFormat.samplesPerFrame else { return nil }
        defer { pending.removeFirst(AudioFormat.samplesPerFrame) }
        return Array(pending.prefix(AudioFormat.samplesPerFrame))
    }
}
