package top.rayleighlin.meeting_summary

import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import java.io.BufferedOutputStream
import java.io.FileOutputStream
import java.io.IOException
import java.io.OutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder

/** Decodes the first audio track of a file into raw PCM16 mono 16 kHz for importing. */
object AudioDecoder {
    fun decode(src: String, dst: String) {
        val extractor = MediaExtractor()
        extractor.setDataSource(src)
        val track = (0 until extractor.trackCount).firstOrNull {
            extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true
        } ?: throw IOException("No audio track in this file")
        extractor.selectTrack(track)
        val format = extractor.getTrackFormat(track)
        val codec = MediaCodec.createDecoderByType(format.getString(MediaFormat.KEY_MIME)!!)
        codec.configure(format, null, null, 0)
        codec.start()
        var out = Mono16k(format.getInteger(MediaFormat.KEY_SAMPLE_RATE), format.getInteger(MediaFormat.KEY_CHANNEL_COUNT), false)
        try {
            BufferedOutputStream(FileOutputStream(dst), 1 shl 16).use { file ->
                val info = MediaCodec.BufferInfo()
                var inputDone = false
                while (true) {
                    if (!inputDone) {
                        val i = codec.dequeueInputBuffer(10_000)
                        if (i >= 0) {
                            val n = extractor.readSampleData(codec.getInputBuffer(i)!!, 0)
                            if (n < 0) {
                                codec.queueInputBuffer(i, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                                inputDone = true
                            } else {
                                codec.queueInputBuffer(i, 0, n, extractor.sampleTime, 0)
                                extractor.advance()
                            }
                        }
                    }
                    val o = codec.dequeueOutputBuffer(info, 10_000)
                    if (o == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                        val f = codec.outputFormat
                        val float = f.containsKey(MediaFormat.KEY_PCM_ENCODING) &&
                            f.getInteger(MediaFormat.KEY_PCM_ENCODING) == AudioFormat.ENCODING_PCM_FLOAT
                        out = Mono16k(f.getInteger(MediaFormat.KEY_SAMPLE_RATE), f.getInteger(MediaFormat.KEY_CHANNEL_COUNT), float)
                    } else if (o >= 0) {
                        val buf = codec.getOutputBuffer(o)!!
                        buf.position(info.offset)
                        buf.limit(info.offset + info.size)
                        out.push(buf.order(ByteOrder.LITTLE_ENDIAN), file)
                        codec.releaseOutputBuffer(o, false)
                        if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) break
                    }
                }
            }
        } finally {
            codec.stop()
            codec.release()
            extractor.release()
        }
    }
}

/** Downmixes interleaved PCM to mono and resamples it linearly to 16 kHz, buffer by buffer. */
private class Mono16k(rate: Int, private val channels: Int, private val float: Boolean) {
    private val step = rate / 16000.0
    private var pos = 0.0 // next output position, in input frames from the start of the current buffer
    private var prev = 0f // last frame of the previous buffer, frame -1 of the current one

    fun push(buf: ByteBuffer, out: OutputStream) {
        val bytesPerSample = if (float) 4 else 2
        val frames = buf.remaining() / (bytesPerSample * channels)
        if (frames == 0) return
        val mono = FloatArray(frames)
        for (f in 0 until frames) {
            var sum = 0f
            for (c in 0 until channels) sum += if (float) buf.float else buf.short / 32768f
            mono[f] = sum / channels
        }
        val bytes = java.io.ByteArrayOutputStream()
        while (pos < frames - 1) {
            val i = Math.floor(pos).toInt()
            val t = (pos - i).toFloat()
            val a = if (i < 0) prev else mono[i]
            val v = (a + (mono[i + 1] - a) * t).coerceIn(-1f, 1f)
            val s = (v * 32767).toInt()
            bytes.write(s and 0xff)
            bytes.write((s shr 8) and 0xff)
            pos += step
        }
        pos -= frames
        prev = mono[frames - 1]
        bytes.writeTo(out)
    }
}
