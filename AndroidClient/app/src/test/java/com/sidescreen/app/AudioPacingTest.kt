package com.sidescreen.app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class AudioPacingTest {
    /** Plays 10 ms packets that arrive [delays] ms late. Returns how often the queue ran dry, and its longest length. */
    private fun play(
        delays: List<Int>,
        packetFrames: Int = 480,
    ): Pair<Int, Int> {
        val pacing = AudioPacing()
        var queued = 0
        var now = 0
        var dry = 0
        var longest = 0
        delays.forEachIndexed { i, delay ->
            val arrival = maxOf(now, i * 10 + delay) // TCP keeps the order
            queued = maxOf(0, queued - (arrival - now) * 48)
            now = arrival
            if (pacing.shouldSkip(queued)) return@forEachIndexed
            if (queued == 0) dry++
            queued += pacing.silenceBefore(queued) + packetFrames
            if (queued > AudioPacing.CAPACITY) {
                queued = AudioPacing.CAPACITY
                pacing.overflowed()
            }
            longest = maxOf(longest, queued)
        }
        return dry to longest
    }

    @Test
    fun jitterUpTo100MsLeavesNoGaps() {
        val delays = List(3000) { if (it % 40 == 39) 100 else it % 7 }
        assertEquals("only the start", 1, play(delays).first)
    }

    @Test
    fun oneLongStallCausesOneGap() {
        val delays = List(3000) { if (it == 1000) 400 else if (it % 40 == 39) 100 else 5 }
        assertEquals(2, play(delays).first)
    }

    @Test
    fun aFasterSenderNeverLagsPastTheCapacity() {
        val (dry, longest) = play(List(20_000) { 5 }, packetFrames = 482)
        assertEquals(1, dry)
        assertTrue(longest <= AudioPacing.CAPACITY)
    }
}
