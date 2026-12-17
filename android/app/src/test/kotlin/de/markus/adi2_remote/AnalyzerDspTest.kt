package de.markus.adi2_remote

import kotlin.math.*

/** Standalone JVM checks exercise the exact worker DSP without Android mocks. */
fun main() {
    for (rate in listOf(44100, 48000, 96000, 192000)) {
        for (resolution in listOf(3, 6, 12)) {
            check(abs(AnalyzerFilterBank.centre(1, resolution) - 15.8489319246) < 1e-8)
            check(abs(AnalyzerFilterBank.centre(1 + resolution / 3, resolution) - 19.9526231497) < 1e-8)
            check(AnalyzerFilterBank.centre(0, resolution) == 0.0)
            val dc = AnalyzerFilterBank(rate, resolution)
            val dcValue = if (rate == 44100) -0.5 else 1.0
            repeat(rate * 6) { dc.process(0.0, dcValue) }
            val levels = dc.levels()
            check(abs(levels[0] - analyzerDb(abs(dcValue))) < .01) { "$rate/$resolution DC: ${levels[0]}" }
            check(levels.drop(1).all { it < -100.0 }) { "$rate/$resolution DC leakage: ${levels.drop(1).max()}" }
            val sine = AnalyzerFilterBank(rate, resolution)
            val mixed = AnalyzerFilterBank(rate, resolution)
            val hz = AnalyzerFilterBank.centre(1, resolution)
            var minimum = 12.0
            var maximum = -120.0
            repeat(rate * 4) { i ->
                val v = sin(2 * PI * hz * i / rate)
                sine.process(v, -v)
                mixed.process(.5 * v + .25, -.5 * v - .25)
                if (i > rate * 3 && i % (rate / 60) == 0) {
                    minimum = min(minimum, sine.levels()[1])
                    maximum = max(maximum, sine.levels()[1])
                }
            }
            check(abs(mixed.levels()[1] - sine.levels()[1] - analyzerDb(.5)) < .001)
            check(sine.levels()[1] - sine.levels()[0] > 5.9)
            check(sine.levels().indices.maxBy { sine.levels()[it] } == 1)
            check(minimum > -.1 && maximum < .1) { "$rate/$resolution sine: $minimum..$maximum" }
        }
    }

    val fft = AnalyzerFft(48000, 2048)
    repeat(2048) { i ->
        val v = sin(2 * PI * 1500 * i / 48000)
        fft.push(v, 0.0)
    }
    check(abs(analyzerDb(fft.spectrum[64])) < 0.001)
    check(abs(fft.spectrum[63] - 0.5) < 0.001)
    val meters = AnalyzerMeters(48000)
    meters.process(1.0, 0.5)
    check(abs(meters.peak()[1] + 6.0206) < 0.001)
    repeat(72000) { meters.process(0.0, 0.0) }
    check(abs(meters.peak()[0] + 20) < 1e-7)
    val rms = AnalyzerMeters(48000)
    repeat(14400) { rms.process(1.0, 0.0) }
    check(abs(rms.rms()[0] - 10 * log10(1 - exp(-1.0))) < 1e-8)
    for (rate in listOf(44100, 48000, 96000, 192000)) {
        for (resolution in listOf(3, 6, 12)) {
            val dsp = AnalyzerDsp(rate, resolution)
            var frames = 0
            var latest: Map<String, Any>? = null
            // Arbitrary stereo capture blocks, including blocks below one hop.
            var offset = 0
            val started = System.nanoTime()
            while (offset < rate) {
                val n = min(347, rate - offset)
                val block = FloatArray(n * 2) {
                    (sin(2 * PI * 1000 * (offset + it / 2) / rate) * if (it % 2 == 0) 1.0 else -0.5).toFloat()
                }
                dsp.add(block, block.size) { frame -> frames++; latest = frame }
                offset += n
            }
            println("HOST_BENCH,$rate,$resolution," + (System.nanoTime() - started) / 1e6)
            check(frames in 59..60) { "$rate $resolution: $frames frames" }
            val f = requireNotNull(latest)
            val bands = f["bandLevels"] as DoubleArray
            check(bands.size == 31 * resolution / 3 + 2)
            check(bands.indices.maxBy { bands[it] } == 1 + 18 * resolution / 3)
            check(abs(bands[1 + 18 * resolution / 3]) < 0.1)
            check(abs((f["peak"] as DoubleArray)[0]) < 0.02)
            check(abs((f["peak"] as DoubleArray)[1] + 6.0206) < 0.02)
            check((f["clipped"] as List<*>)[1] == false)
            check(abs((f["rms"] as DoubleArray)[0] + 3.0103) < 0.05)
            check(abs((f["meterRms"] as DoubleArray)[0] + 3.0103 - 10 * log10(1 - exp(-1 / 0.3))) < 0.03)
            check((f["bassBinHz"] as Double) < 6)
            dsp.resolution = if (resolution == 12) 3 else 12
            dsp.add(FloatArray(rate / 30 + 2).let { it.copyOf(it.size / 2 * 2) }, rate / 30 / 2 * 2) { next ->
                check((next["bandLevels"] as DoubleArray).size == 31 * dsp.resolution / 3 + 2)
            }
        }
    }
    for (resolution in listOf(3, 6, 12)) {
        for (thirdBand in listOf(6, 12, 18, 27)) {
            val index = 1 + thirdBand * resolution / 3
            val hz = AnalyzerFilterBank.centre(index, resolution)
            val dsp = AnalyzerDsp(48000, resolution)
            var reached: Double? = null
            var latest: Map<String, Any>? = null
            repeat(30) { block ->
                val pcm = FloatArray(1600) { sin(2 * PI * hz * (block * 800 + it / 2) / 48000).toFloat() }
                dsp.add(pcm, pcm.size) { f ->
                    latest = f
                    if ((f["bandLevels"] as DoubleArray)[index] >= -3 && reached == null) reached = (block + 1) * 1000.0 / 60
                }
            }
            check(reached != null && reached <= if (thirdBand == 6) 350 else if (thirdBand == 12) 100 else 50)
            println("STEP,$resolution,$hz,$reached")
            // Compared to Dart in tools/analyzer_audit.dart (Float32 input).
            println("PARITY,$resolution,$thirdBand," + (latest!!["bandLevels"] as DoubleArray).joinToString(","))
        }
    }
    println("Analyzer native: calibration, Max-L/R, 75% FFT, 60Hz, 44.1/48/96/192k, all resolutions, meters and steps PASSED")
}
