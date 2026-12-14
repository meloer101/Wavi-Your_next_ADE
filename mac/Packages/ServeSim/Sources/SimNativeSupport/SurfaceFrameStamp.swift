// From serve-sim 0.1.49 (https://github.com/EvanBacon/serve-sim, packages/serve-sim/Sources/SimNativeSupport/SurfaceFrameStamp.swift),
// Copyright (c) Evan Bacon, Apache License 2.0 (LICENSE in mac/Packages/ServeSim). Unmodified apart from this header.

/// Identifies the pixels capture last emitted for a descriptor. IOSurface
/// seeds are per-surface counters, so when SimulatorKit swaps a descriptor's
/// surface the new one can carry the same seed as the old one; comparing the
/// seed alone would then skip the first frame of the new surface.
public struct SurfaceFrameStamp: Equatable, Sendable {
    public let surfaceID: UInt32
    public let seed: UInt32

    public init(surfaceID: UInt32, seed: UInt32) {
        self.surfaceID = surfaceID
        self.seed = seed
    }
}
