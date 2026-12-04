import CoreAudio
import Foundation
import NookletCore
import os

actor IslandOutputMeter {
    private var tap: AnyObject?

    static var supported: Bool {
        if #available(macOS 14.2, *) { true } else { false }
    }

    func start() -> Bool {
        guard #available(macOS 14.2, *) else { return false }
        if tap == nil { tap = OutputTap() }
        return tap != nil
    }

    func stop() { tap = nil }

    func level() -> Float {
        guard #available(macOS 14.2, *), let tap = tap as? OutputTap else { return 0 }
        let level = tap.level
        return level > 0 && Self.outputIsAudible() ? level : 0
    }

    private static func outputIsAudible() -> Bool {
        var device: AudioObjectID = 0
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = audioProperty(kAudioHardwarePropertyDefaultOutputDevice)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
              device != kAudioObjectUnknown else { return false }
        address = audioProperty(kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeOutput)
        var mute: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        if AudioObjectHasProperty(device, &address), AudioObjectGetPropertyData(device, &address, 0, nil, &size, &mute) == noErr,
           mute != 0 { return false }
        address = audioProperty(kAudioDevicePropertyVolumeScalar, scope: kAudioDevicePropertyScopeOutput)
        var volume: Float32 = 1
        size = UInt32(MemoryLayout<Float32>.size)
        if AudioObjectHasProperty(device, &address), AudioObjectGetPropertyData(device, &address, 0, nil, &size, &volume) == noErr {
            return volume > 0.001
        }
        return true
    }
}

private func audioProperty(_ selector: AudioObjectPropertySelector,
                           scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
    .init(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}

@available(macOS 14.2, *)
private final class OutputTap {
    private struct Sample: Sendable {
        var level: Float = 0
        var sampledAt = ContinuousClock.now
    }

    private let meter = OSAllocatedUnfairLock(initialState: Sample())
    private var tap: AudioObjectID = 0
    private var device: AudioObjectID = 0
    private var callback: AudioDeviceIOProcID?
    private var started = false

    init?() {
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        description.name = "Nooklet Output Activity"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        guard AudioHardwareCreateProcessTap(description, &tap) == noErr else { return nil }

        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var address = audioProperty(kAudioTapPropertyFormat)
        guard AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &format) == noErr,
              format.mFormatID == kAudioFormatLinearPCM, format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              format.mBitsPerChannel == 32 else { return nil }

        let config: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Nooklet Output Meter",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString]],
        ]
        guard AudioHardwareCreateAggregateDevice(config as CFDictionary, &device) == noErr else { return nil }
        let levels = meter
        guard AudioDeviceCreateIOProcIDWithBlock(&callback, device, nil, { _, input, _, _, _ in
            let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            var energy: Float = 0
            var count: Int = 0
            for buffer in buffers {
                guard let data = buffer.mData else { continue }
                let samples = data.assumingMemoryBound(to: Float.self)
                let length = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
                for index in stride(from: 0, to: length, by: 3) {
                    let sample = samples[index]
                    energy += sample * sample
                    count += 1
                }
            }
            let magnitude = IslandSoundLevel.magnitude(energy: energy, samples: count)
            guard magnitude > 0 else { return }
            _ = levels.withLockIfAvailable { sample in
                sample = Sample(level: magnitude, sampledAt: .now)
            }
        }) == noErr, let callback, AudioDeviceStart(device, callback) == noErr else { return nil }
        started = true
    }

    deinit {
        if let callback {
            if started { AudioDeviceStop(device, callback) }
            AudioDeviceDestroyIOProcID(device, callback)
        }
        if device != 0 { AudioHardwareDestroyAggregateDevice(device) }
        if tap != 0 { AudioHardwareDestroyProcessTap(tap) }
    }

    var level: Float {
        meter.withLock { sample in
            guard sample.sampledAt.duration(to: .now) < .milliseconds(600) else { return 0 }
            return sample.level
        }
    }
}
