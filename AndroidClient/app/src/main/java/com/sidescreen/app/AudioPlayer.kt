package com.sidescreen.app

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.os.Build

/**
 * Keeps enough sound queued to ride out Wi-Fi jitter. Starting again with an empty queue would
 * leave every later hiccup audible, as crackling. All values are in frames.
 */
class AudioPacing {
    private var skipping = false

    /** Silence to queue before the next sound: rebuilds the reserve when the queue has run dry. */
    fun silenceBefore(queued: Int): Int = if (queued <= 0) RESERVE else 0

    /** Whether to drop the next sound: once the queue has overflowed, until it is back at the reserve. */
    fun shouldSkip(queued: Int): Boolean {
        if (queued <= RESERVE) skipping = false
        return skipping
    }

    fun overflowed() {
        skipping = true
    }

    companion object {
        /** 150 ms. Pings over a busy 2.4 GHz network came back up to 100 ms late. */
        const val RESERVE = 7_200

        /** 300 ms, the most the sound can lag. */
        const val CAPACITY = 14_400
    }
}

/** Plays the Mac's sound: 48 kHz stereo, interleaved signed 16-bit PCM. Used from one thread. */
class AudioPlayer {
    private var track: AudioTrack? = null
    private var failed = false
    private val pacing = AudioPacing()
    private var framesWritten = 0

    fun play(pcm: ByteArray) {
        if (failed) return
        try {
            val t = track ?: createTrack().also { track = it }
            // Both counters wrap around, their difference doesn't.
            val queued = framesWritten - t.playbackHeadPosition
            if (pacing.shouldSkip(queued)) return
            val silence = pacing.silenceBefore(queued)
            if (silence > 0) {
                DiagLog.log("Audio", "Buffering, underruns: ${t.underrunCount}")
                write(t, ByteArray(silence * FRAME_BYTES))
            }
            if (write(t, pcm) < pcm.size) pacing.overflowed()
        } catch (e: RuntimeException) {
            failed = true
            DiagLog.log("Audio", "Playback failed: $e")
        }
    }

    /** Never blocks the video behind sound: what doesn't fit is dropped. */
    private fun write(
        track: AudioTrack,
        pcm: ByteArray,
    ): Int {
        val written = track.write(pcm, 0, pcm.size, AudioTrack.WRITE_NON_BLOCKING)
        if (written > 0) framesWritten += written / FRAME_BYTES
        return written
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
                .setBufferSizeInBytes(maxOf(minSize, AudioPacing.CAPACITY * FRAME_BYTES))
                .build()
        // Otherwise it waits until the whole buffer is full.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) track.setStartThresholdInFrames(AudioPacing.RESERVE)
        track.play()
        DiagLog.log("Audio", "Playback started, buffer ${track.bufferSizeInFrames} frames")
        return track
    }

    private companion object {
        const val SAMPLE_RATE = 48_000
        const val FRAME_BYTES = 4
    }
}
