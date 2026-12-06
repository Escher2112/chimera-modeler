// Chimera Modeler (macOS): open water, made the way film and game oceans are (asked for 2026-12-06: "that water... seems
// very matrixy... go look at best practice for water generation in both game engines and current rendering engines").
//
// The old water was ten fixed sine trains bending a flat plane's normal: a regular grid to the eye. This is a real sea
// state, built once on the CPU whenever its settings change:
// - The spectrum: JONSWAP (a sea still growing under a wind blowing over a fetch), with Hasselmann's directional spreading,
//   as given in Horvath, "Empirical directional wave spectra for computer graphics" (2015), and the Aeolus Ocean paper
//   (arXiv 2307.06688), which follows it:
//     chi = g F / U^2 (fetch F in metres, wind U at 10 m), alpha = 0.076 chi^-0.22, omega_p = 2 pi 3.5 (g / U) chi^-0.33,
//     S(w) = alpha g^2 / w^5 exp(-5/4 (w_p / w)^4) 3.3^r, r = exp(-(w - w_p)^2 / (2 sigma^2 w_p^2)), sigma 0.07 | 0.09,
//     D(w, theta) = Gamma(s + 1) / (2 sqrt(pi) Gamma(s + 1/2)) |cos(theta / 2)|^(2s),
//     s = 6.97 (w / w_p)^4.06 below the peak, 9.77 (w / w_p)^mu above, mu = -2.33 - 1.45 (U w_p / g - 1.17).
//   Deep water: w = sqrt(g k). Random complex amplitudes per wave (Tessendorf, "Simulating Ocean Water"), seeded.
// - Three CASCADES (FFT patches 256 x 256) of different sizes: the biggest 12 peak wavelengths across (enough waves round the peak that crests come out short and varied, not long lines), each next one 7.3x
//   smaller (not a whole number, so their repeats never line up and no tiling shows). Each owns a band of wave numbers.
// - Per cascade, by inverse FFT (Accelerate): height, the sideways "choppy" displacement that sharpens crests and widens
//   troughs (Gerstner's sense: points move toward crests), the slopes, and the displacement's derivatives, from which the
//   GPU forms the Jacobian: where it drops toward 0 the surface folds, and that is where whitecaps go.
// - A mip pyramid per map. Where a pixel covers more than a texel, the waves it can't show are averaged away and their
//   slope variance goes into the surface's roughness instead (stored per level here, and the tail of the spectrum past
//   the smallest cascade the same way): distant water turns from crisp ripples into the soft glitter band under the sun,
//   with no shimmer and no grid.
// All of it lives in one GPU buffer (layout below, read by ocean* in Shaders.metal). Units: metres, seconds.
import Foundation
import Accelerate
import simd

struct OceanSpec: Equatable {
    var wind = 8.0          // m/s at 10 m
    var windDir = 30.0      // degrees from +x toward +z: where the wind (and the waves) go
    var fetchKm = 120.0     // how far the wind has blown over open water
    var seed = 0
}

final class OceanField {
    static let N = 256, logN = 8, levels = 9, cascades = 3, header = 32
    static let ratio = 7.3
    static let g = 9.81
    static let stride = (4 * N * N - 4) / 3 + 1          // one map's whole mip chain (87381 texels for N = 256)
    static func mipOffset(_ l: Int) -> Int { let n = N >> l; return (4 * N * N - 4 * n * n) / 3 }

    let spec: OceanSpec
    private(set) var L: [Double] = []                     // patch sizes (m)
    private(set) var kBand: [Double] = []                 // cascade c owns |k| in [kBand[c], kBand[c+1])
    private(set) var peakOmega = 0.0, peakWavelength = 0.0
    private(set) var hs = 0.0                             // significant wave height: 4 x the height's standard deviation
    private(set) var hmax = 0.0, dmax = 0.0, slopeMax = 0.0
    private(set) var tailSlopeVar = 0.0                   // slope variance of the waves shorter than the smallest cascade
    // for the self-test: the variance the spectrum puts in the cascades' bands (by quadrature of S(w)), the variance the
    // grids hold on average (sum of the expected |h|^2), the variance the generated field actually has (Parseval), and the
    // spatial variance of the inverse-FFT output (which must equal the Parseval sum)
    private(set) var bandVarianceQuad = 0.0, bandVarianceGrid = 0.0, fieldVarianceSpectral = 0.0, fieldVarianceSpatial = 0.0
    private(set) var totalVarianceQuad = 0.0              // all frequencies (for Hs)
    private(set) var slopeVarianceGrid = 0.0              // the slopes' variance held on the grids (sum of k^2 |h|^2)
    private(set) var meanDirection = 0.0                  // energy-weighted mean wave direction (degrees), should be the wind's
    private(set) var lost: [[SIMD2<Double>]] = []         // [cascade][level]: slope variance (x, z) a level can't show
    private(set) var maps: [[SIMD4<Float>]] = []          // [cascade * 2 + map] level 0, index z * N + x
    private(set) var gpu: [SIMD4<Float>] = []
    fileprivate var foldSamples: (key: SIMD2<Double>, sorted: [Double])?

    // ------------------------------------------------------------ the spectrum
    var chi: Double { Self.g * spec.fetchKm * 1000 / (spec.wind * spec.wind) }
    func S(_ w: Double) -> Double {                       // JONSWAP, m^2 s
        guard w > 1e-6 else { return 0 }
        let wp = peakOmega, alpha = 0.076 * pow(chi, -0.22)
        let sigma = w <= wp ? 0.07 : 0.09
        let r = exp(-(w - wp) * (w - wp) / (2 * sigma * sigma * wp * wp))
        return alpha * Self.g * Self.g / pow(w, 5) * exp(-1.25 * pow(wp / w, 4)) * pow(3.3, r)
    }
    func spreading(_ w: Double, _ theta: Double) -> Double {   // Hasselmann, normalised over theta in (-pi, pi]
        let wp = peakOmega, x = w / wp
        let mu = -2.33 - 1.45 * (spec.wind * wp / Self.g - 1.17)
        let s = max(x <= 1 ? 6.97 * pow(x, 4.06) : 9.77 * pow(x, mu), 0.05)
        let q = exp(lgamma(s + 1) - lgamma(s + 0.5)) / (2 * Double.pi.squareRoot())
        return q * pow(abs(cos(theta / 2)), 2 * s)
    }
    // the directional spectrum as a density over the (kx, kz) plane: S(w) D (dw/dk) / k
    func density(_ kx: Double, _ kz: Double) -> Double {
        let k = (kx * kx + kz * kz).squareRoot()
        guard k > 1e-9 else { return 0 }
        let w = (Self.g * k).squareRoot()
        let theta = atan2(kz, kx) - spec.windDir * .pi / 180
        return S(w) * spreading(w, theta) * (Self.g / (2 * w)) / k
    }

    init(_ spec: OceanSpec) {
        self.spec = OceanSpec(wind: min(max(spec.wind, 0.5), 40), windDir: spec.windDir, fetchKm: min(max(spec.fetchKm, 0.2), 5000), seed: spec.seed)
        let U = self.spec.wind, g = Self.g, N = Self.N
        peakOmega = 2 * Double.pi * 3.5 * (g / U) * pow(chi, -0.33)
        peakWavelength = 2 * Double.pi * g / (peakOmega * peakOmega)
        let L0 = min(max(12 * peakWavelength, 4), 8000)
        L = (0..<Self.cascades).map { L0 / pow(Self.ratio, Double($0)) }
        kBand = [0] + (1..<Self.cascades).map { 8 * Double.pi / L[$0] } + [0.95 * Double.pi * Double(N) / L[Self.cascades - 1]]
        // the spectrum by quadrature over w (log steps): in the bands, and in total
        func quad(_ k0: Double, _ k1: Double, _ f: (Double) -> Double) -> Double {
            let w0 = max((g * max(k0, 1e-6)).squareRoot(), 1e-4), w1 = (g * k1).squareRoot()
            guard w1 > w0 else { return 0 }
            let n = 20000, a = log(w0), b = log(w1)
            var sum = 0.0
            for i in 0..<n { let w = exp(a + (b - a) * (Double(i) + 0.5) / Double(n)); sum += f(w) * w }
            return sum * (b - a) / Double(n)
        }
        bandVarianceQuad = quad(kBand[0], kBand.last!) { S($0) }
        totalVarianceQuad = quad(1e-6, 2 * Double.pi / 0.002) { S($0) }
        hs = 4 * totalVarianceQuad.squareRoot()
        // slopes of the waves past the smallest cascade, down to 1 cm: k^2 S(k) dk = (w^4 / g^2) S(w) dw (all directions)
        tailSlopeVar = quad(kBand.last!, 2 * Double.pi / 0.01) { pow($0, 4) / (g * g) * S($0) }

        var rng = SplitMix(UInt64(bitPattern: Int64(self.spec.seed)) &* 0x9E3779B97F4A7C15 &+ 12345)
        let setup = Self.makeSetup()
        defer { vDSP_destroy_fftsetupD(setup) }
        var dirX = 0.0, dirZ = 0.0
        maps = []
        lost = []
        for c in 0..<Self.cascades {
            let dk = 2 * Double.pi / L[c]
            func kOf(_ i: Int) -> Double { Double(i < N / 2 ? i : i - N) * dk }
            // random amplitudes h0 (E|h0|^2 = density dk^2 / 2), then h(k) = h0(k) + conj(h0(-k)): real fields, and the
            // height's variance = sum of density dk^2 (Parseval)
            var h0r = [Double](repeating: 0, count: N * N), h0i = h0r
            for zi in 0..<N { for xi in 0..<N {
                let kx = kOf(xi), kz = kOf(zi), k = (kx * kx + kz * kz).squareRoot()
                let (a, b) = rng.gaussPair()
                guard k >= kBand[c], k < kBand[c + 1], k > 0 else { continue }
                let d = density(kx, kz)
                let amp = (d * dk * dk).squareRoot() / 2
                h0r[zi * N + xi] = amp * a; h0i[zi * N + xi] = amp * b
                bandVarianceGrid += d * dk * dk
                dirX += d * dk * dk * kx / k; dirZ += d * dk * dk * kz / k
            } }
            var hr = h0r, hi = h0i
            for zi in 0..<N { for xi in 0..<N {
                let j = ((N - zi) % N) * N + (N - xi) % N
                hr[zi * N + xi] = h0r[zi * N + xi] + h0r[j]
                hi[zi * N + xi] = h0i[zi * N + xi] - h0i[j]
            } }
            // the eight fields' spectra, two to an FFT (A + iB: both real, so the result's real part is A, imaginary B)
            //   eta: h | Dx: i kx/k h | Dz: i kz/k h | dDx/dz: -(kx kz / k) h
            //   d eta/dx: i kx h | d eta/dz: i kz h | dDx/dx: -(kx^2 / k) h | dDz/dz: -(kz^2 / k) h
            var lostC = [SIMD2<Double>](repeating: .zero, count: Self.levels)
            var pr = [[Double]](repeating: [Double](repeating: 0, count: N * N), count: 4), pi = pr
            for zi in 0..<N { for xi in 0..<N {
                let idx = zi * N + xi, kx = kOf(xi), kz = kOf(zi), k = (kx * kx + kz * kz).squareRoot()
                let a = hr[idx], b = hi[idx]
                guard k > 0, a != 0 || b != 0 else { continue }
                fieldVarianceSpectral += a * a + b * b
                slopeVarianceGrid += k * k * (a * a + b * b)
                // i * (a + ib) * s = (-b s) + i (a s)
                func iTimes(_ s: Double) -> (Double, Double) { (-b * s, a * s) }
                let dx = iTimes(kx / k), dz = iTimes(kz / k), sx = iTimes(kx), sz = iTimes(kz)
                let dxz = (-(kx * kz / k) * a, -(kx * kz / k) * b), dxx = (-(kx * kx / k) * a, -(kx * kx / k) * b), dzz = (-(kz * kz / k) * a, -(kz * kz / k) * b)
                // pair = F1 + i F2 = (F1r - F2i) + i (F1i + F2r)
                pr[0][idx] = a - dx.1;        pi[0][idx] = b + dx.0
                pr[1][idx] = dz.0 - dxz.1;    pi[1][idx] = dz.1 + dxz.0
                pr[2][idx] = sx.0 - sz.1;     pi[2][idx] = sx.1 + sz.0
                pr[3][idx] = dxx.0 - dzz.1;   pi[3][idx] = dxx.1 + dzz.0
                // what each mip level can't show: waves past its own Nyquist
                let mx = abs(xi < N / 2 ? xi : xi - N), mz = abs(zi < N / 2 ? zi : zi - N), m = max(mx, mz)
                for l in 0..<Self.levels where m >= (N >> l) / 2 { lostC[l] += SIMD2(kx * kx, kz * kz) * (a * a + b * b) }
            } }
            lost.append(lostC)
            for p in 0..<4 { Self.inverseFFT(&pr[p], &pi[p], setup: setup) }
            var A = [SIMD4<Float>](repeating: .zero, count: N * N), B = A
            var mh = 0.0, md = 0.0, ms = 0.0, sumSq = 0.0
            for i in 0..<(N * N) {
                A[i] = SIMD4(Float(pi[0][i]), Float(pr[0][i]), Float(pr[1][i]), Float(pi[1][i]))   // Dx, eta, Dz, dDx/dz
                B[i] = SIMD4(Float(pr[2][i]), Float(pi[2][i]), Float(pr[3][i]), Float(pi[3][i]))   // slopes x z, dDx/dx, dDz/dz
                mh = max(mh, abs(pr[0][i])); md = max(md, (pi[0][i] * pi[0][i] + pr[1][i] * pr[1][i]).squareRoot())
                ms = max(ms, (pr[2][i] * pr[2][i] + pi[2][i] * pi[2][i]).squareRoot())
                sumSq += pr[0][i] * pr[0][i]
            }
            fieldVarianceSpatial += sumSq / Double(N * N)
            hmax += mh; dmax += md; slopeMax += ms
            maps.append(A); maps.append(B)
        }
        meanDirection = atan2(dirZ, dirX) * 180 / .pi
        buildGPU()
    }

    // ------------------------------------------------------------ the inverse FFT
    // f(x, z) = sum over (mx, mz) of F e^{+i 2 pi (mx x + mz z) / N}, unscaled; arrays row-major, index z * N + x
    static func makeSetup() -> FFTSetupD { vDSP_create_fftsetupD(vDSP_Length(logN), FFTRadix(kFFTRadix2))! }
    static func freeSetup(_ s: FFTSetupD) { vDSP_destroy_fftsetupD(s) }
    static func inverseFFT(_ re: inout [Double], _ im: inout [Double], setup: FFTSetupD) {
        re.withUnsafeMutableBufferPointer { rp in im.withUnsafeMutableBufferPointer { ip in
            var split = DSPDoubleSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
            vDSP_fft2d_zipD(setup, &split, 1, 0, vDSP_Length(logN), vDSP_Length(logN), FFTDirection(kFFTDirection_Inverse))
        } }
    }

    // ------------------------------------------------------------ the GPU buffer
    // [0] N, levels, cascades, 1   [1] L0, L1, L2, Hs   [2] hmax, dmax, slopeMax, tail slope variance
    // [3 + c * levels + l] lost slope variance (x, z) at level l of cascade c
    // [header + (c * 2 + map) * stride + mipOffset(l) + z * (N >> l) + x]: map 0 = (Dx, eta, Dz, dDx/dz),
    //   map 1 = (d eta/dx, d eta/dz, dDx/dx, dDz/dz); level l is the 2x2 average of level l - 1
    private func buildGPU() {
        let N = Self.N
        var out = [SIMD4<Float>](repeating: .zero, count: Self.header + Self.cascades * 2 * Self.stride)
        out[0] = SIMD4(Float(N), Float(Self.levels), Float(Self.cascades), 1)
        out[1] = SIMD4(Float(L[0]), Float(L[1]), Float(L[2]), Float(hs))
        out[2] = SIMD4(Float(hmax), Float(dmax), Float(slopeMax), Float(tailSlopeVar))
        for c in 0..<Self.cascades { for l in 0..<Self.levels { out[3 + c * Self.levels + l] = SIMD4(Float(lost[c][l].x), Float(lost[c][l].y), 0, 0) } }
        precondition(3 + Self.cascades * Self.levels <= Self.header, "ocean header overflows")
        for m in 0..<(Self.cascades * 2) {
            let base = Self.header + m * Self.stride
            var level = maps[m], n = N
            for l in 0..<Self.levels {
                let off = base + Self.mipOffset(l)
                for i in 0..<(n * n) { out[off + i] = level[i] }
                if n == 1 { break }
                let h = n / 2
                var next = [SIMD4<Float>](repeating: .zero, count: h * h)
                for z in 0..<h { for x in 0..<h {
                    next[z * h + x] = (level[2 * z * n + 2 * x] + level[2 * z * n + 2 * x + 1] + level[(2 * z + 1) * n + 2 * x] + level[(2 * z + 1) * n + 2 * x + 1]) * 0.25
                } }
                level = next; n = h
            }
            precondition(Self.mipOffset(Self.levels - 1) + 1 == Self.stride, "ocean mip chain size")
        }
        gpu = out
    }

    // ------------------------------------------------------------ the CPU twin of the GPU's sampling (level 0), for checks
    // bilinear with wrap: texel (x, z) sits at ((x + 0.5) / N) of the patch, as on the GPU
    func tap(_ m: Int, _ c: Int, _ pos: SIMD2<Double>) -> SIMD4<Double> {
        let N = Self.N, q = pos / L[c] * Double(N) - 0.5
        let i0 = SIMD2<Int>(Int(floor(q.x)), Int(floor(q.y))), f = q - SIMD2(floor(q.x), floor(q.y))
        func at(_ x: Int, _ z: Int) -> SIMD4<Double> { let v = maps[c * 2 + m][(z & (N - 1)) * N + (x & (N - 1))]; return SIMD4(Double(v.x), Double(v.y), Double(v.z), Double(v.w)) }
        let a = at(i0.x, i0.y) * (1 - f.x) + at(i0.x + 1, i0.y) * f.x
        let b = at(i0.x, i0.y + 1) * (1 - f.x) + at(i0.x + 1, i0.y + 1) * f.x
        return a * (1 - f.y) + b * f.y
    }
    // the surface over world point X (x, z): the height and normal there, with amplitude `amp` and choppiness `chop`
    // (newton: the Newton steps after the first plain one, as oceanUndo on the GPU: 1 in the march, 2 in the shading)
    func surface(at X: SIMD2<Double>, amp: Double, chop: Double, newton: Int = 2) -> (height: Double, normal: SIMD3<Double>, jacobian: Double) {
        let k2 = amp * chop
        var d = SIMD2<Double>.zero
        for c in 0..<Self.cascades { let a = tap(0, c, X); d += SIMD2(a.x, a.z) }
        var x = X - d * k2
        for _ in 0..<newton {
            var A = SIMD4<Double>.zero, B = SIMD4<Double>.zero
            for c in 0..<Self.cascades { A += tap(0, c, x); B += tap(1, c, x) }
            let F = x + SIMD2(A.x, A.z) * k2 - X
            let m11 = max(1 + k2 * B.z, 0.2), m22 = max(1 + k2 * B.w, 0.2), lim = 0.8 * (m11 * m22).squareRoot()
            let m12 = min(max(k2 * A.w, -lim), lim), det = m11 * m22 - m12 * m12
            x -= SIMD2(m22 * F.x - m12 * F.y, m11 * F.y - m12 * F.x) / det
        }
        var A = SIMD4<Double>.zero, B = SIMD4<Double>.zero
        for c in 0..<Self.cascades { A += tap(0, c, x); B += tap(1, c, x) }
        A *= amp; B *= amp
        // where a crest folds over (J < 0) the stretches are held at 0.2 or more and the shear under them, so the normal
        // always faces up (as on the GPU); J itself is the true fold
        let sxx = max(1 + chop * B.z, 0.2), szz = max(1 + chop * B.w, 0.2), lim = 0.8 * (sxx * szz).squareRoot()
        let sxz = min(max(chop * A.w, -lim), lim)
        let tx = SIMD3(sxx, B.x, sxz), tz = SIMD3(sxz, B.y, szz)
        let n = simd_normalize(simd_cross(tz, tx))
        let J = (1 + chop * B.z) * (1 + chop * B.w) - chop * chop * A.w * A.w
        return (A.y, n, J)
    }
}

extension OceanField {
    // Whitecap coverage: the fraction of the sea's surface that is white at wind U (m/s at 10 m). Monahan and
    // O'Muircheartaigh (1980), robust biweight fit: W = 3.84e-6 U^3.41 (about 0.5% at 8 m/s, 1.8% at 12, 10% at 20).
    static func whitecapCoverage(_ U: Double) -> Double { min(3.84e-6 * pow(max(U, 0), 3.41), 0.5) }
    // The fold (Jacobian) below which `coverage` of the sea's surface lies, at this amplitude and choppiness: sampled at
    // 16,384 world points over the biggest patch (by world area, so a squeezed crest counts for the little sea it covers).
    // The foam is drawn where J falls under it, so a scene's whitecaps cover what the measurements say for its wind.
    func foldThreshold(coverage: Double, amp: Double, chop: Double) -> Double {
        let key = SIMD2(amp, chop)
        if foldSamples?.key != key {
            var rng = SplitMix(0xF0A11)
            var js = [Double]()
            js.reserveCapacity(16384)
            for _ in 0..<16384 { js.append(surface(at: SIMD2(rng.uniform(), rng.uniform()) * L[0], amp: amp, chop: chop, newton: 1).jacobian) }
            foldSamples = (key, js.sorted())
        }
        let s = foldSamples!.sorted
        return s[min(max(Int(coverage * Double(s.count)), 0), s.count - 1)]
    }
}

// a small seeded generator (SplitMix64) and Gaussian pairs (Box-Muller), so a seed always gives the same sea
struct SplitMix: RandomNumberGenerator {
    var s: UInt64
    init(_ seed: UInt64) { s = seed }
    mutating func next() -> UInt64 { s &+= 0x9E3779B97F4A7C15; var z = s; z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9; z = (z ^ (z >> 27)) &* 0x94D049BB133111EB; return z ^ (z >> 31) }
    mutating func uniform() -> Double { Double(next() >> 11) / Double(1 << 53) }
    mutating func gaussPair() -> (Double, Double) {
        let u1 = max(uniform(), 1e-300), u2 = uniform(), r = (-2 * log(u1)).squareRoot()
        return (r * cos(2 * .pi * u2), r * sin(2 * .pi * u2))
    }
}
