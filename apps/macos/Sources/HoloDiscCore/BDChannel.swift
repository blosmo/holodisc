import Foundation

/// BD channel layer: EDC, data-frame scrambler (and its inverse), verified Q
/// byte carriers and the rate-2:3 1-7PP (1,7) RLL modulator with DC control
/// and NRZI waveform synthesis. Mirrors `apps/holodisc/src/bd/channel.ts`.
public enum BDChannel {}

// MARK: - EDC

private let edcPoly: UInt32 = 0x8000_0011

private let edcTable: [UInt32] = (0..<256).map { i -> UInt32 in
    var crc = UInt32(i) << 24
    for _ in 0..<8 {
        crc = (crc & 0x8000_0000) != 0 ? (crc << 1) ^ edcPoly : crc << 1
    }
    return crc
}

/// CRC-32 (poly 0x80000011, MSB-first, init 0, xorout 0) as 4 big-endian bytes.
public func computeBluRayEdc<C: Collection>(_ sector: C) -> [UInt8] where C.Element == UInt8 {
    var crc: UInt32 = 0
    for byte in sector {
        crc = (crc << 8) ^ edcTable[Int(((crc >> 24) ^ UInt32(byte)) & 0xFF)]
    }
    return [UInt8(crc >> 24 & 0xFF), UInt8(crc >> 16 & 0xFF), UInt8(crc >> 8 & 0xFF), UInt8(crc & 0xFF)]
}

/// Bit-serial reference implementation used to verify the table path.
public func computeBluRayEdcBitwise(_ data: [UInt8]) -> UInt32 {
    var crc: UInt32 = 0
    for byte in data {
        for bit in stride(from: 7, through: 0, by: -1) {
            let inBit = UInt32(byte >> UInt8(bit)) & 1
            let top = (crc >> 31) & 1
            crc <<= 1
            if (top ^ inBit) != 0 { crc ^= edcPoly }
        }
    }
    return crc
}

// MARK: - Scrambler

/// One LFSR shift: x^16 + x^15 + x^13 + x^4 feedback taps (bits 15, 14, 12, 3).
@inline(__always)
public func scramblerStep(_ state: UInt16) -> UInt16 {
    let s = UInt32(state)
    let feedback = ((s >> 15) ^ (s >> 14) ^ (s >> 12) ^ (s >> 3)) & 1
    return UInt16(truncatingIfNeeded: (s << 1) | feedback)
}

@inline(__always)
public func scramblerSeed(psn: Int) -> UInt16 {
    UInt16(0x8000 | ((psn >> 5) & 0x7FFF))
}

private let step8Tables: (hi: [UInt16], lo: [UInt16]) = {
    var hi = [UInt16](repeating: 0, count: 256)
    var lo = [UInt16](repeating: 0, count: 256)
    for i in 0..<256 {
        var h = UInt16(i) << 8
        var l = UInt16(i)
        for _ in 0..<8 {
            h = scramblerStep(h)
            l = scramblerStep(l)
        }
        hi[i] = h
        lo[i] = l
    }
    return (hi, lo)
}()

public let clusterKeyBytes = BD.dataFrameBytes * BD.sectorsPerCluster

/// ISO/IEC 30190 §13.4 data-frame scrambler mask. The register is seeded
/// from PSN >> 5 and restarted at byte 0 for every data frame, so all 32
/// sectors of a cluster share one 2052-byte mask. Each key byte is the low
/// byte of the register, followed by eight shifts.
public func sectorKeystream(psn: Int, byteCount: Int = BD.dataFrameBytes) -> [UInt8] {
    var state = scramblerSeed(psn: psn)
    let hi = step8Tables.hi
    let lo = step8Tables.lo
    let n = max(0, byteCount)
    return [UInt8](unsafeUninitializedCapacity: n) { buffer, count in
        for i in 0..<n {
            buffer[i] = UInt8(truncatingIfNeeded: state)
            state = hi[Int(state >> 8)] ^ lo[Int(state & 0xFF)]
        }
        count = n
    }
}

/// Keystream for a whole cluster: the §13.4 byte-0 mask repeated for each
/// of the 32 data frames (2052 bytes apart).
public func clusterKeystream(psn: Int) -> [UInt8] {
    let sec = sectorKeystream(psn: psn, byteCount: BD.dataFrameBytes)
    var out = [UInt8]()
    out.reserveCapacity(clusterKeyBytes)
    for _ in 0..<BD.sectorsPerCluster { out.append(contentsOf: sec) }
    return out
}

/// Caches the most recent 2052-byte sector mask so streaming writers only
/// pay for one LFSR run per 64 KiB cluster.
public struct ClusterKeyCache: Sendable {
    private var seed: UInt16?
    private var key: [UInt8] = []

    public init() {}

    public mutating func key(for psn: Int) -> [UInt8] {
        let s = scramblerSeed(psn: psn)
        if seed != s {
            key = sectorKeystream(psn: psn, byteCount: BD.dataFrameBytes)
            seed = s
        }
        return key
    }
}

/// Bit-serial reference keystream (slow; used to verify the table path).
public func scramblerKeystreamBitwise(psn: Int, byteCount: Int) -> [UInt8] {
    var state = scramblerSeed(psn: psn)
    var out = [UInt8](repeating: 0, count: byteCount)
    for i in 0..<byteCount {
        out[i] = UInt8(truncatingIfNeeded: state)
        for _ in 0..<8 { state = scramblerStep(state) }
    }
    return out
}

/// Keystream bytes for the data frame at `psn` (starting at its first byte;
/// §13.4 resets the register for every frame).
public func scramblerKeystream(psn: Int, byteCount: Int) -> [UInt8] {
    if byteCount <= BD.dataFrameBytes {
        return sectorKeystream(psn: psn, byteCount: byteCount)
    }
    return scramblerKeystreamBitwise(psn: psn, byteCount: byteCount)
}

/// XOR a 2052-byte data frame (2048 user + 4 EDC) with the PSN keystream.
public func applyScrambler(_ frame: [UInt8], psn: Int) -> [UInt8] {
    let key = scramblerKeystream(psn: psn, byteCount: frame.count)
    return zip(frame, key).map { $0 ^ $1 }
}

/// Build the 2052-byte data frame (payload + EDC) the burner scrambles.
public func buildDataFrame(_ payload: [UInt8]) -> [UInt8] {
    var frame = [UInt8](repeating: 0, count: BD.dataFrameBytes)
    for i in 0..<min(payload.count, BD.bytesPerSector) { frame[i] = payload[i] }
    frame.replaceSubrange(BD.bytesPerSector..<BD.dataFrameBytes, with: computeBluRayEdc(frame[0..<BD.bytesPerSector]))
    return frame
}

public enum ScramblerError: Error, Equatable {
    case invalidLength(expected: Int, actual: Int)
}

/// Pre-invert the burner's hardware scrambler: returns the 2048-byte user
/// payload which, after EDC append and scrambling at `psn`, reproduces
/// `target` verbatim on disc.
public func invertSectorScrambler(_ target: [UInt8], psn: Int) throws -> [UInt8] {
    guard target.count == BD.bytesPerSector else {
        throw ScramblerError.invalidLength(expected: BD.bytesPerSector, actual: target.count)
    }
    let key = sectorKeystream(psn: psn, byteCount: BD.bytesPerSector)
    return (0..<BD.bytesPerSector).map { target[$0] ^ key[$0] }
}

/// In-place variant for streaming writers. `key` is the 2052-byte §13.4
/// sector mask (or a cluster keystream); every frame uses it from byte 0.
@inline(__always)
public func invertSectorScrambler(target: UnsafeBufferPointer<UInt8>, psn: Int, key: [UInt8],
                                  into out: UnsafeMutableRawBufferPointer, at outOffset: Int) {
    key.withUnsafeBufferPointer { k in
        for i in 0..<BD.bytesPerSector {
            out[outOffset + i] = target[i] ^ k[i]
        }
    }
}

public struct ScramblerVerification: Sendable {
    public var ok: Bool
    public var edc: [UInt8]
    public var scrambled: [UInt8]
}

/// Simulate the burner: EDC + scramble the payload and compare to the target.
public func verifyInvertedSector(payload: [UInt8], target: [UInt8], psn: Int) -> ScramblerVerification {
    let frame = buildDataFrame(payload)
    let scrambled = applyScrambler(frame, psn: psn)
    var ok = Array(scrambled[0..<BD.bytesPerSector]) == target
    let descrambled = applyScrambler(scrambled, psn: psn)
    let check = computeBluRayEdc(descrambled[0..<BD.bytesPerSector])
    if check != Array(descrambled[BD.bytesPerSector...]) { ok = false }
    return ScramblerVerification(ok: ok, edc: Array(frame[BD.bytesPerSector...]), scrambled: scrambled)
}

// MARK: - Byte patterns

public struct BytePattern: Sendable, Hashable, Identifiable {
    public var id: String
    public var label: String
    public var bytes: [UInt8]
    public var referenceDominantRun: Int
    public var referenceDensity: Double
    public var referenceMetric: String
    public var role: String
}

/// Verified Q byte carriers from DiscImageStudio burn sweeps.
public let presetBytePatterns: [BytePattern] = [
    BytePattern(id: "aa", label: "0xAA", bytes: [0xAA], referenceDominantRun: 3, referenceDensity: 0.854,
                referenceMetric: "3T cluster density", role: "Max 3T — densest short-period carrier; TIR dark field"),
    BytePattern(id: "44", label: "0x44", bytes: [0x44], referenceDominantRun: 6, referenceDensity: 0.627,
                referenceMetric: "6T cluster density", role: "Max 6T — mid-period carrier"),
    BytePattern(id: "11", label: "0x11", bytes: [0x11], referenceDominantRun: 6, referenceDensity: 1.0 / 6.0,
                referenceMetric: "transition density", role: "All 6T — clean single-period grating"),
    BytePattern(id: "09", label: "0x09", bytes: [0x09], referenceDominantRun: 6, referenceDensity: 0.192,
                referenceMetric: "transition density", role: "Lowest repeated byte density"),
    BytePattern(id: "9e", label: "0x9E", bytes: [0x9E], referenceDominantRun: 2, referenceDensity: 0.3861,
                referenceMetric: "transition density", role: "Highest repeated byte density"),
    BytePattern(id: "0b72", label: "0x0B 0x72", bytes: [0x0B, 0x72], referenceDominantRun: 8, referenceDensity: 0.125,
                referenceMetric: "transition density", role: "Pure 8T — longest escaping period, brightest +1 order"),
    BytePattern(id: "779de779de", label: "77 9D E7 79 DE", bytes: [0x77, 0x9D, 0xE7, 0x79, 0xDE],
                referenceDominantRun: 2, referenceDensity: 0.4667, referenceMetric: "transition density",
                role: "6×2T + 1×3T — near-Nyquist mixed carrier"),
]

public func parseHexBytes(_ text: String) throws -> [UInt8] {
    let cleaned = text.lowercased().replacingOccurrences(of: "0x", with: "").filter { $0.isHexDigit }
    guard !cleaned.isEmpty, cleaned.count % 2 == 0 else {
        throw ScramblerError.invalidLength(expected: 2, actual: cleaned.count)
    }
    var out: [UInt8] = []
    var index = cleaned.startIndex
    while index < cleaned.endIndex {
        let next = cleaned.index(index, offsetBy: 2)
        out.append(UInt8(cleaned[index..<next], radix: 16) ?? 0)
        index = next
    }
    return out
}

public func bytesToBits(_ bytes: [UInt8]) -> [UInt8] {
    var bits = [UInt8](repeating: 0, count: bytes.count * 8)
    for (i, byte) in bytes.enumerated() {
        for b in 0..<8 { bits[i * 8 + b] = (byte >> UInt8(7 - b)) & 1 }
    }
    return bits
}

public func repeatBytes(_ pattern: [UInt8], count: Int) -> [UInt8] {
    (0..<count).map { pattern[$0 % pattern.count] }
}

// MARK: - 1-7PP

/// ISO/IEC 30190 17PP conversion table (data word → channel word).
public let pp17Table: [String: String] = [
    "11": "*0*",
    "10": "001",
    "01": "010",
    "0011": "010100",
    "0010": "010000",
    "0001": "000100",
    "000011": "000100100",
    "000010": "000100000",
    "000001": "010100100",
    "000000": "010100000",
    "00001000": "000100100100",
    "00000000": "010100100100",
]
public let pp17RMTRData = "110111"
public let pp17RMTRCode = "001000000"
public let pp17Termination: [String: String] = ["00": "010", "0000": "010100"]

private func codeBits(_ s: String) -> [UInt8] { s.utf8.map { $0 == UInt8(ascii: "1") ? 1 : 0 } }

private struct PPWord {
    var dataLength: Int
    var code: [UInt8]
    var termination = false
}

private let ppCodes: [String: [UInt8]] = pp17Table.filter { $0.value != "*0*" }.mapValues(codeBits)
private let ppRMTRCode = codeBits(pp17RMTRCode)
private let ppRMTRData = codeBits(pp17RMTRData)

@inline(__always)
private func word(_ bits: [UInt8], _ i: Int, _ len: Int) -> String {
    var s = ""
    s.reserveCapacity(len)
    for k in i..<min(i + len, bits.count) { s.append(bits[k] == 1 ? "1" : "0") }
    return s
}

private func leadingZeros(_ code: [UInt8]) -> Int {
    code.firstIndex(of: 1) ?? code.count
}

/// Parse one data word at `i` (longest-prefix rules of the 17PP table).
private func parseWord(_ bits: [UInt8], _ i: Int, lastBit: UInt8) -> PPWord {
    let remain = bits.count - i
    if remain >= 8 {
        let w8 = word(bits, i, 8)
        if w8 == "00001000" || w8 == "00000000" { return PPWord(dataLength: 8, code: ppCodes[w8]!) }
    }
    let w2 = word(bits, i, 2)
    if remain >= 2 && w2 != "00" {
        if w2 == "11" { return PPWord(dataLength: 2, code: lastBit == 1 ? [0, 0, 0] : [1, 0, 1]) }
        return PPWord(dataLength: 2, code: ppCodes[w2]!)
    }
    if remain >= 4 {
        let w4 = word(bits, i, 4)
        if w4 != "0000" { return PPWord(dataLength: 4, code: ppCodes[w4]!) }
    }
    if remain >= 6 { return PPWord(dataLength: 6, code: ppCodes[word(bits, i, 6)]!) }
    if remain >= 4 { return PPWord(dataLength: 4, code: codeBits("010100"), termination: true) }
    return PPWord(dataLength: 2, code: codeBits("010"), termination: true)
}

public struct ModulationResult: Sendable {
    public var channelBits: [UInt8]
    public var rmtrSubstitutions: Int
    public var terminated: Bool
}

/// Rate-2:3 17PP modulation. An odd trailing bit is padded with 0. The RMTR
/// substitution (110111 → 001000000 after 010) is applied only when the
/// following word keeps the k = 7 limit (lookahead guard).
public func modulate17PPDetailed(_ input: [UInt8], initialLastBit: UInt8 = 0) -> ModulationResult {
    let src = input.count % 2 == 1 ? input + [0] : input
    var out: [UInt8] = []
    out.reserveCapacity(src.count * 3 / 2 + 12)
    var lastBit = initialLastBit & 1
    var prevEnds010 = false
    var i = 0
    var rmtr = 0
    var terminated = false
    while i < src.count {
        if prevEnds010 && src.count - i >= 6 && Array(src[i..<(i + 6)]) == ppRMTRData {
            let next: PPWord? = i + 6 < src.count ? parseWord(src, i + 6, lastBit: 0) : nil
            if next == nil || leadingZeros(next!.code) <= 1 {
                out.append(contentsOf: ppRMTRCode)
                prevEnds010 = false
                lastBit = 0
                i += 6
                rmtr += 1
                continue
            }
        }
        let w = parseWord(src, i, lastBit: lastBit)
        if w.termination { terminated = true }
        out.append(contentsOf: w.code)
        lastBit = w.code.last ?? 0
        let n = w.code.count
        prevEnds010 = n >= 3 && w.code[n - 3] == 0 && w.code[n - 2] == 1 && w.code[n - 1] == 0
        i += w.dataLength
    }
    return ModulationResult(channelBits: out, rmtrSubstitutions: rmtr, terminated: terminated)
}

public func modulate17PP(_ bits: [UInt8]) -> [UInt8] {
    modulate17PPDetailed(bits).channelBits
}

/// Running digital sum of the NRZI waveform (+1 land / −1 pit).
public func nrziDigitalSum(_ channelBits: [UInt8], startLevel: UInt8 = 0) -> (dsv: Int, level: UInt8) {
    var level = startLevel
    var dsv = 0
    for bit in channelBits {
        if bit != 0 { level ^= 1 }
        dsv += level != 0 ? 1 : -1
    }
    return (dsv, level)
}

/// Insert the 28 DC-control bits of a recording frame (after the first 25
/// data bits and after each following 45-bit block), choosing each bit to
/// minimise the |running digital sum| of the modulated stream.
public func insertDcControl(_ payloadBits: [UInt8]) -> (dataBits: [UInt8], dcBits: [UInt8]) {
    var blocks: [[UInt8]] = []
    var i = 0
    var inFrame = 0
    while i < payloadBits.count {
        let size = inFrame == 0 ? BD.dcFirstBlockBits : BD.dcBlockBits
        blocks.append(Array(payloadBits[i..<min(i + size, payloadBits.count)]))
        i += size
        inFrame = (inFrame + 1) % BD.dcControlBitsPerFrame
    }
    var chosen: [UInt8] = []
    var dcBits: [UInt8] = []
    for b in 0..<blocks.count {
        chosen.append(contentsOf: blocks[b])
        let lookahead = b + 1 < blocks.count ? blocks[b + 1] : []
        var best: UInt8 = 0
        var bestScore = Int.max
        for candidate: UInt8 in [0, 1] {
            let trial = modulate17PP(chosen + [candidate] + lookahead)
            let score = abs(nrziDigitalSum(trial).dsv)
            if score < bestScore {
                bestScore = score
                best = candidate
            }
        }
        chosen.append(best)
        dcBits.append(best)
    }
    return (chosen, dcBits)
}

public struct RunLengthHistogram: Sendable {
    /// Counts indexed by run length in T (index 0/1 unused; 9 collects ≥ 9T).
    public var counts: [Int]
    public var total: Int
}

public struct ChannelWaveform: Sendable {
    public var channelBits: [UInt8]
    public var levels: [UInt8]
    public var transitions: [Int]
    public var runLengths: [Int]
    public var histogram: RunLengthHistogram
    public var transitionDensity: Double
    public var dominantRun: Int
    public var meanRunT: Double
    public var dominantPeriodUm: Double
    public var dsv: Int
    public var minRun: Int
    public var maxRun: Int
    public var rllOk: Bool
}

/// NRZI differential synthesis: a channel 1 toggles the write level.
public func synthesizeWaveform(_ channelBits: [UInt8], startLevel: UInt8 = 0) -> ChannelWaveform {
    var levels = [UInt8](repeating: 0, count: channelBits.count)
    var transitions: [Int] = []
    var level = startLevel
    var ones = 0
    for (i, bit) in channelBits.enumerated() {
        if bit != 0 {
            level ^= 1
            transitions.append(i)
            ones += 1
        }
        levels[i] = level
    }
    var runLengths: [Int] = []
    if transitions.count > 1 {
        for t in 1..<transitions.count { runLengths.append(transitions[t] - transitions[t - 1]) }
    }
    var counts = [Int](repeating: 0, count: 10)
    for run in runLengths { counts[min(run, 9)] += 1 }
    var dominant = 0
    for t in 2...9 where counts[t] > counts[dominant] { dominant = t }
    let mean = runLengths.isEmpty ? 0 : Double(runLengths.reduce(0, +)) / Double(runLengths.count)
    return ChannelWaveform(
        channelBits: channelBits,
        levels: levels,
        transitions: transitions,
        runLengths: runLengths,
        histogram: RunLengthHistogram(counts: counts, total: runLengths.count),
        transitionDensity: channelBits.isEmpty ? 0 : Double(ones) / Double(channelBits.count),
        dominantRun: dominant,
        meanRunT: mean,
        dominantPeriodUm: 2 * Double(dominant) * BD.channelBitLengthNm / 1000,
        dsv: nrziDigitalSum(channelBits, startLevel: startLevel).dsv,
        minRun: runLengths.min() ?? 0,
        maxRun: runLengths.max() ?? 0,
        rllOk: runLengths.allSatisfy { $0 >= 2 && $0 <= 8 }
    )
}

/// Strict RLL(1,7) check including the leading and trailing partial runs.
public func checkRll17(_ channelBits: [UInt8]) -> (ok: Bool, minRun: Int, maxZeros: Int) {
    var minRun = Int.max
    var maxZeros = 0
    var zeros = 0
    var seenOne = false
    for bit in channelBits {
        if bit != 0 {
            if seenOne { minRun = min(minRun, zeros + 1) }
            seenOne = true
            zeros = 0
        } else {
            zeros += 1
            maxZeros = max(maxZeros, zeros)
        }
    }
    return (minRun >= 2 && maxZeros <= 7, minRun == Int.max ? 0 : minRun, maxZeros)
}

public struct PatternAnalysis: Sendable {
    public var bytes: [UInt8]
    public var waveform: ChannelWaveform
    public var dcBits: [UInt8]
    public var rmtrSubstitutions: Int
}

/// Model recording frames of a repeated Q carrier: 1240 payload bits per
/// frame, DC-control insertion, 17PP modulation and NRZI synthesis.
public func analyzeBytePattern(_ bytes: [UInt8], frames: Int = 2, dcControl: Bool = true) -> PatternAnalysis {
    let payloadBytes = (frames * BD.framePayloadBits + 7) / 8
    let bits = Array(bytesToBits(repeatBytes(bytes, count: payloadBytes)).prefix(frames * BD.framePayloadBits))
    let (dataBits, dcBits) = dcControl ? insertDcControl(bits) : (bits, [])
    let modulation = modulate17PPDetailed(dataBits)
    return PatternAnalysis(bytes: bytes, waveform: synthesizeWaveform(modulation.channelBits), dcBits: dcBits,
                           rmtrSubstitutions: modulation.rmtrSubstitutions)
}

/// 17PP decoder (inverse table with backtracking) used to verify round trips.
public func demodulate17PP(_ channelBits: [UInt8], dataLength: Int) -> [UInt8] {
    var inverse: [String: String] = [:]
    for (data, code) in pp17Table where code != "*0*" { inverse[code] = data }
    let n = channelBits.count - channelBits.count % 3
    var failed = Set<Int>()
    var words: [String] = []

    func solve(_ i: Int, _ lastBit: Int, _ prev010: Bool) -> Bool {
        if i >= n { return true }
        let key = (i << 2) | (lastBit << 1) | (prev010 ? 1 : 0)
        if failed.contains(key) { return false }
        var candidates: [(String, String)] = []
        if prev010 { candidates.append((pp17RMTRCode, pp17RMTRData)) }
        for len in [12, 9, 6, 3] {
            let code = word(channelBits, i, len)
            guard code.count == len else { continue }
            if len == 3 && code == (lastBit == 1 ? "000" : "101") { candidates.append((code, "11")) }
            if let data = inverse[code] { candidates.append((code, data)) }
            if i + len >= n && code == pp17Termination["0000"] { candidates.append((code, "0000")) }
            if i + len >= n && code == pp17Termination["00"] { candidates.append((code, "00")) }
        }
        for (code, data) in candidates {
            guard word(channelBits, i, code.count) == code else { continue }
            words.append(data)
            if solve(i + code.count, code.hasSuffix("1") ? 1 : 0, code == "010") { return true }
            words.removeLast()
        }
        failed.insert(key)
        return false
    }
    _ = solve(0, 0, false)
    let bits = words.joined().utf8.map { $0 == UInt8(ascii: "1") ? UInt8(1) : 0 }
    return Array(bits.prefix(dataLength))
}
