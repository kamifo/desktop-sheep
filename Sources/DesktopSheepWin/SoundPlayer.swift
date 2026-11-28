import Foundation
import SheepCore
import WinSDK

/// Plays the synthesized sound effects with `PlaySound`, each one rendered once and cached.
/// (`PlaySound` plays one sound at a time; a new sound cuts off the previous one.)
final class SoundPlayer {
    /// WAV files in memory. They stay allocated for the whole run, since `PlaySound`
    /// reads from them asynchronously.
    private var wavs: [SoundEffect: UnsafeMutableRawPointer] = [:]
    private var lastPlayed: [SoundEffect: Double] = [:]

    func play(_ effect: SoundEffect, now: Double) {
        // Don't let a whole flock bleat in the same instant.
        if let last = lastPlayed[effect], now - last < 0.35 { return }
        lastPlayed[effect] = now
        let wav = wavs[effect] ?? {
            let data = Synth.wav(Synth.samples(effect).map { $0 * 0.45 })
            let buffer = UnsafeMutableRawPointer.allocate(byteCount: data.count, alignment: 4)
            data.withUnsafeBytes { buffer.copyMemory(from: $0.baseAddress!, byteCount: data.count) }
            wavs[effect] = buffer
            return buffer
        }()
        PlaySoundW(wav.assumingMemoryBound(to: WCHAR.self), nil, DWORD(SND_MEMORY | SND_ASYNC | SND_NODEFAULT))
    }
}
