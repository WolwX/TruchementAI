package fr.geekvanlife.truchement_ai

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import android.os.Build
import kotlin.math.PI
import kotlin.math.sin

/** Actual local playback makes this app eligible for Bluetooth media buttons. */
internal class MediaButtonAudio(context: Context, onFocusLost: () -> Unit) {
    companion object {
        val attributes: AudioAttributes = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_MEDIA)
            .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
            .build()
    }

    private val manager = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private val listener = AudioManager.OnAudioFocusChangeListener { change ->
        if (change < 0) onFocusLost()
    }
    private var focusRequest: AudioFocusRequest? = null
    private var focusHeld = false
    private var track: AudioTrack? = null

    /**
     * [silent] plays only silence and leaves audio focus alone, so an ongoing assistant call is
     * not interrupted while this session still competes for the glasses' media buttons.
     */
    fun start(silent: Boolean = false) {
        if (track != null) return
        if (!silent) requestFocus()

        try {
            val sampleRate = 16000
            val chimeFrames = if (silent) 0 else sampleRate * 180 / 1000
            val samples = ShortArray(sampleRate)
            for (frame in 0 until chimeFrames) {
                // Gentle attack/release to avoid clicks. Playback then loops only silence.
                val envelope = sin(PI * frame / chimeFrames)
                samples[frame] = (1600 * envelope * sin(2 * PI * 880 * frame / sampleRate)).toInt().toShort()
            }
            val player = AudioTrack.Builder()
                .setAudioAttributes(attributes)
                .setAudioFormat(AudioFormat.Builder()
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                    .setSampleRate(sampleRate)
                    .build())
                .setBufferSizeInBytes(samples.size * 2)
                .setTransferMode(AudioTrack.MODE_STATIC)
                .build()
            track = player
            check(player.state == AudioTrack.STATE_NO_STATIC_DATA || player.state == AudioTrack.STATE_INITIALIZED)
            check(player.write(samples, 0, samples.size) == samples.size)
            check(player.setLoopPoints(chimeFrames, samples.size, -1) == AudioTrack.SUCCESS)
            player.play()
        } catch (error: RuntimeException) {
            stop()
            throw error
        }
    }

    /**
     * Android hands the media buttons to the app whose playback started most recently, and an
     * assistant restarts its playback each time it speaks. Restarting ours takes them back.
     */
    fun reclaim() {
        val player = track ?: return
        try {
            player.pause()
            player.play()
        } catch (_: IllegalStateException) {
            // Released concurrently by stop(); nothing to reclaim.
        }
    }

    private fun requestFocus() {
        val focusResult = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
                .setAudioAttributes(attributes)
                .setOnAudioFocusChangeListener(listener)
                .build()
            focusRequest = request
            manager.requestAudioFocus(request)
        } else {
            @Suppress("DEPRECATION")
            manager.requestAudioFocus(listener, AudioManager.STREAM_MUSIC, AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
        }
        check(focusResult == AudioManager.AUDIOFOCUS_REQUEST_GRANTED) {
            "La priorité audio n’a pas été accordée. Termine les autres lectures ou appels, puis réarme."
        }
        focusHeld = true
    }

    fun stop() {
        val player = track
        track = null
        if (player != null) {
            try {
                player.stop()
            } catch (_: IllegalStateException) {
                // The track may still be uninitialized after a startup failure.
            } finally {
                player.release()
            }
        }
        if (focusHeld) {
            focusHeld = false
            val request = focusRequest
            focusRequest = null
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && request != null) {
                manager.abandonAudioFocusRequest(request)
            } else {
                @Suppress("DEPRECATION")
                manager.abandonAudioFocus(listener)
            }
        }
    }
}
