import Foundation

package enum IslandSoundLevel {
    package static func magnitude(energy: Float, samples: Int) -> Float {
        guard samples > 0, energy.isFinite, energy > 0 else { return 0 }
        let rms = sqrt(energy / Float(samples))
        return rms >= 0.002 ? min(1, sqrt(rms)) : 0
    }
}
