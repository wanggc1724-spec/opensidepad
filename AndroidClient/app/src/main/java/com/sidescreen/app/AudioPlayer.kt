package com.sidescreen.app

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack

/** Plays the Mac's sound: 48 kHz stereo, interleaved signed 16-bit PCM. Used from one thread. */
class AudioPlayer {
    private var track: AudioTrack? = null
    private var failed = false

    fun play(pcm: ByteArray) {
        if (failed) return
        try {
            val t = track ?: createTrack().also { track = it }
            // Never block the video behind sound. What doesn't fit in the buffer is dropped, which
            // also keeps the sound from falling further and further behind the picture.
            t.write(pcm, 0, pcm.size, AudioTrack.WRITE_NON_BLOCKING)
        } catch (e: RuntimeException) {
            failed = true
            DiagLog.log("Audio", "Playback failed: $e")
        }
    }

    fun release() {
        track?.release()
        track = null
    }

    private fun createTrack(): AudioTrack {
        val minSize =
            AudioTrack.getMinBufferSize(SAMPLE_RATE, AudioFormat.CHANNEL_OUT_STEREO, AudioFormat.ENCODING_PCM_16BIT)
        val attributes =
            AudioAttributes
                .Builder()
                .setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE)
                .build()
        val format =
            AudioFormat
                .Builder()
                .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                .setSampleRate(SAMPLE_RATE)
                .setChannelMask(AudioFormat.CHANNEL_OUT_STEREO)
                .build()
        val track =
            AudioTrack
                .Builder()
                .setAudioAttributes(attributes)
                .setAudioFormat(format)
                .setBufferSizeInBytes(maxOf(minSize, BUFFER_BYTES))
                .setPerformanceMode(AudioTrack.PERFORMANCE_MODE_LOW_LATENCY)
                .build()
        track.play()
        DiagLog.log("Audio", "Playback started, buffer ${track.bufferSizeInFrames} frames")
        return track
    }

    private companion object {
        const val SAMPLE_RATE = 48_000

        /** 100 ms: rides out Wi-Fi jitter, and is the most the sound can lag. */
        const val BUFFER_BYTES = SAMPLE_RATE / 10 * 4
    }
}
