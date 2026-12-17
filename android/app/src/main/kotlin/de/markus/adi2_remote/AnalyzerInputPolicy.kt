package de.markus.adi2_remote

/** Pure policy shared by negotiation and every delivered PCM block. */
internal object AnalyzerInputPolicy {
    private val adiName = Regex("(^|[^a-z0-9])adi[- ]?2($|[^a-z0-9])", RegexOption.IGNORE_CASE)
    fun isAdi2(usb: Boolean, name: String) = usb &&
        adiName.containsMatchIn(name)
    fun accepts(expectedId: Int, routedId: Int?, usb: Boolean, name: String) =
        routedId == expectedId && isAdi2(usb, name)
    fun pcm16(value: Short) = value / 32768f
    fun validPcm(samples: FloatArray, length: Int) = length > 0 && length <= samples.size &&
        length % 2 == 0 && (0 until length).all { samples[it].isFinite() && kotlin.math.abs(samples[it]) <= 1.0001f }
}
