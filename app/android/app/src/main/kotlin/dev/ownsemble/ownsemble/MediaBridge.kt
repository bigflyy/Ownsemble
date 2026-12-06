package dev.ownsemble.ownsemble

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ApplicationInfo
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.util.Log
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.Player
import androidx.media3.common.SimpleBasePlayer
import androidx.media3.common.util.UnstableApi
import androidx.media3.session.MediaSession
import androidx.media3.session.MediaSessionService
import com.google.common.util.concurrent.Futures
import com.google.common.util.concurrent.ListenableFuture
import com.google.common.util.concurrent.SettableFuture
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File

/// The app's one Flutter engine, kept in Flutter's engine cache so it
/// outlives the activity: a song plays on when the app is swiped away from
/// Recents while the playback service runs (plan 14 C3). Before, the
/// engine ended with the activity and the process died in libmpv.
object AppEngine {
    private const val ID = "ownsemble"

    fun get(context: Context): FlutterEngine {
        FlutterEngineCache.getInstance().get(ID)?.let { return it }
        // Not started here: the activity starts Dart with its entrypoint
        // arguments (MainActivity.getDartEntrypointArgs).
        val engine = FlutterEngine(context.applicationContext)
        FlutterEngineCache.getInstance().put(ID, engine)
        val messenger = engine.dartExecutor.binaryMessenger
        AndroidChannel.attach(context.applicationContext, messenger)
        MediaBridge.attach(context.applicationContext, messenger)
        engine.addEngineLifecycleListener(object : FlutterEngine.EngineLifecycleListener {
            override fun onPreEngineRestart() {}

            override fun onEngineWillDestroy() {
                MediaBridge.detach()
                FlutterEngineCache.getInstance().remove(ID)
            }
        })
        return engine
    }
}

/// What the Dart side shows (lib/platform/media_session.dart NowPlaying).
data class NowPlaying(
    val id: Int,
    val title: String,
    val artist: String,
    val album: String?,
    val durationMs: Long,
    val positionMs: Long,
    val playing: Boolean,
    val loading: Boolean,
    val coverFile: String?,
) {
    companion object {
        fun from(args: Map<*, *>): NowPlaying? {
            val id = (args["id"] as? Number)?.toInt() ?: return null
            return NowPlaying(
                id = id,
                title = args["title"] as? String ?: "",
                artist = args["artist"] as? String ?: "",
                album = args["album"] as? String,
                durationMs = (args["durationMs"] as? Number)?.toLong() ?: 0,
                positionMs = (args["positionMs"] as? Number)?.toLong() ?: 0,
                playing = args["playing"] == true,
                loading = args["loading"] == true,
                coverFile = args["coverFile"] as? String,
            )
        }
    }
}

/// The channel "ownsemble/media" (lib/platform/media_session.dart
/// ChannelMediaPort): the song for the session, the audio focus, and back
/// to Dart every button, focus change and unplugging. Lives as long as the
/// engine, not the activity; runs on the main thread.
@UnstableApi
object MediaBridge {
    private const val TAG = "OwnsembleMedia"
    private var context: Context? = null
    private var channel: MethodChannel? = null

    /// The player the session's buttons talk to; null without an engine.
    var player: BridgePlayer? = null
        private set

    private var serviceStarted = false
    private var noisyRegistered = false
    private var focusRequest: AudioFocusRequest? = null
    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null

    /// A debug build's stand-in for another app's player (agent checks of
    /// a loss for good on the emulator, which has no other music app).
    private var otherFocus: AudioFocusRequest? = null

    fun attach(context: Context, messenger: BinaryMessenger) {
        this.context = context
        player = BridgePlayer(Looper.getMainLooper()) { method, args -> send(method, args) }
        channel = MethodChannel(messenger, "ownsemble/media").also {
            it.setMethodCallHandler(::handle)
        }
    }

    fun detach() {
        keepAwake(false)
        channel?.setMethodCallHandler(null)
        channel = null
        context?.stopService(Intent(context, PlaybackService::class.java))
        serviceStarted = false
        player = null
        context = null
    }

    private fun send(method: String, args: Map<String, Any?>) {
        channel?.invokeMethod(method, args)
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "show" -> {
                val now = (call.arguments as? Map<*, *>)?.let(NowPlaying::from)
                if (now == null) {
                    result.error("bad_arguments", null, null)
                    return
                }
                player?.show(now)
                keepAwake(now.playing)
                if (now.playing) startService()
                result.success(null)
            }
            "requestFocus" -> result.success(requestFocus())
            "debugTakeFocus" -> result.success(debugTakeFocus(true))
            "debugReturnFocus" -> result.success(debugTakeFocus(false))
            else -> result.notImplemented()
        }
    }

    /// The service that holds the session. Started while the app is in
    /// front (sound starts from a tap there); Media3 moves it to the
    /// foreground while a song plays and back when it pauses.
    private fun startService() {
        if (serviceStarted) return
        val context = context ?: return
        try {
            context.startService(Intent(context, PlaybackService::class.java))
            serviceStarted = true
        } catch (error: IllegalStateException) {
            // Started from the background (not expected: sound starts from
            // a tap in the app or from the session itself).
            Log.w(TAG, "service not started: ${error.javaClass.simpleName}")
        }
    }

    fun serviceStopped() {
        serviceStarted = false
    }

    /// While a song plays or starts: the CPU stays on for the stream and the
    /// proxy, Wi-Fi stays fast, and unplugging headphones is heard.
    private fun keepAwake(on: Boolean) {
        val context = context ?: return
        if (on) {
            val power = context.getSystemService(PowerManager::class.java)
            val lock = wakeLock ?: power.newWakeLock(
                PowerManager.PARTIAL_WAKE_LOCK, "Ownsemble:playback",
            ).also { it.setReferenceCounted(false); wakeLock = it }
            if (!lock.isHeld) lock.acquire()
            val wifi = context.getSystemService(WifiManager::class.java)
            @Suppress("DEPRECATION")
            val wlock = wifiLock ?: wifi?.createWifiLock(
                WifiManager.WIFI_MODE_FULL_HIGH_PERF, "Ownsemble:stream",
            )?.also { it.setReferenceCounted(false); wifiLock = it }
            if (wlock != null && !wlock.isHeld) wlock.acquire()
            if (!noisyRegistered) {
                val filter = IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY)
                if (Build.VERSION.SDK_INT >= 33) {
                    context.registerReceiver(noisy, filter, Context.RECEIVER_NOT_EXPORTED)
                } else {
                    context.registerReceiver(noisy, filter)
                }
                noisyRegistered = true
            }
        } else {
            wakeLock?.let { if (it.isHeld) it.release() }
            wifiLock?.let { if (it.isHeld) it.release() }
            if (noisyRegistered) {
                context.unregisterReceiver(noisy)
                noisyRegistered = false
            }
        }
    }

    private val noisy = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (intent.action == AudioManager.ACTION_AUDIO_BECOMING_NOISY) {
                send("noisy", emptyMap())
            }
        }
    }

    private val focusListener = AudioManager.OnAudioFocusChangeListener { change ->
        // The focus back while the service is gone (the app was swiped away
        // during a call): a resume would start sound from the background
        // with no service, which Android does not allow to start. Nothing
        // resumes; Play in the app does.
        if (change == AudioManager.AUDIOFOCUS_GAIN && !serviceStarted) {
            return@OnAudioFocusChangeListener
        }
        val name = when (change) {
            AudioManager.AUDIOFOCUS_GAIN -> "gain"
            AudioManager.AUDIOFOCUS_LOSS -> "loss"
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT -> "lossTransient"
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK -> "duck"
            else -> null
        }
        if (name != null) send("focus", mapOf("change" to name))
    }

    private fun musicAttributes(): AudioAttributes = AudioAttributes.Builder()
        .setUsage(AudioAttributes.USAGE_MEDIA)
        .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
        .build()

    /// Asks for the focus for music. Android lowers our volume itself for a
    /// short sound over ours (it does so on 8.0 and later when the app does
    /// not say it pauses instead).
    private fun requestFocus(): Boolean {
        val audio = context?.getSystemService(AudioManager::class.java) ?: return false
        val granted = if (Build.VERSION.SDK_INT >= 26) {
            val request = focusRequest ?: AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
                .setAudioAttributes(musicAttributes())
                .setWillPauseWhenDucked(false)
                .setOnAudioFocusChangeListener(focusListener, Handler(Looper.getMainLooper()))
                .build()
                .also { focusRequest = it }
            audio.requestAudioFocus(request)
        } else {
            @Suppress("DEPRECATION")
            audio.requestAudioFocus(focusListener, AudioManager.STREAM_MUSIC, AudioManager.AUDIOFOCUS_GAIN)
        }
        return granted == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
    }

    /// Debug builds only: takes the focus for music as another player
    /// would ([take]), or gives it back.
    private fun debugTakeFocus(take: Boolean): Boolean {
        val context = context ?: return false
        if ((context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) == 0) return false
        if (Build.VERSION.SDK_INT < 26) return false
        val audio = context.getSystemService(AudioManager::class.java)
        if (!take) {
            otherFocus?.let { audio.abandonAudioFocusRequest(it) }
            otherFocus = null
            return true
        }
        val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
            .setAudioAttributes(musicAttributes())
            .setOnAudioFocusChangeListener({}, Handler(Looper.getMainLooper()))
            .build()
        otherFocus = request
        return audio.requestAudioFocus(request) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
    }
}

/// The session's player: shows what Dart sent and hands every button back
/// to Dart, which decides (the app's own list says what Next and Previous
/// play, so the session sees one song with both buttons always on).
@UnstableApi
class BridgePlayer(
    looper: Looper,
    private val send: (String, Map<String, Any?>) -> Unit,
) : SimpleBasePlayer(looper) {
    private var now: NowPlaying? = null

    /// A button's change, shown at once and kept until Dart answers with
    /// the new state (or a second passes), so the controls do not flick back.
    private var pending: SettableFuture<Void?>? = null
    private val handler = Handler(looper)

    /// The shown cover's bytes, read once per cover. Bytes, not the file's
    /// link: the lock screen runs in another process, which cannot open the
    /// app's own files.
    private var coverPath: String? = null
    private var coverBytes: ByteArray? = null

    fun show(now: NowPlaying) {
        this.now = now
        if (now.coverFile != coverPath) {
            coverBytes = try {
                now.coverFile?.let { File(it).readBytes() }?.takeIf { it.isNotEmpty() }
            } catch (error: java.io.IOException) {
                null
            }
            // A file that could not be read is tried again next time.
            coverPath = if (coverBytes != null) now.coverFile else null
        }
        finishPending()
        invalidateState()
    }

    private fun finishPending() {
        pending?.set(null)
        pending = null
    }

    private fun waitForDart(): ListenableFuture<*> {
        finishPending()
        val future = SettableFuture.create<Void?>()
        pending = future
        handler.postDelayed({ if (pending === future) finishPending() }, 1000)
        return future
    }

    private val commands = Player.Commands.Builder().addAll(
        Player.COMMAND_PLAY_PAUSE,
        Player.COMMAND_STOP,
        Player.COMMAND_SEEK_TO_PREVIOUS,
        Player.COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM,
        Player.COMMAND_SEEK_TO_NEXT,
        Player.COMMAND_SEEK_TO_NEXT_MEDIA_ITEM,
        Player.COMMAND_SEEK_IN_CURRENT_MEDIA_ITEM,
        Player.COMMAND_GET_CURRENT_MEDIA_ITEM,
        Player.COMMAND_GET_TIMELINE,
        Player.COMMAND_GET_METADATA,
    ).build()

    override fun getState(): State {
        val now = now ?: return State.Builder()
            .setAvailableCommands(commands)
            .setPlaybackState(Player.STATE_IDLE)
            .build()
        val metadata = MediaMetadata.Builder()
            .setTitle(now.title)
            .setArtist(now.artist)
            .setAlbumTitle(now.album)
            .setArtworkData(coverBytes, MediaMetadata.PICTURE_TYPE_FRONT_COVER)
            .build()
        val id = now.id.toString()
        val item = MediaItemData.Builder(id)
            .setMediaItem(MediaItem.Builder().setMediaId(id).setMediaMetadata(metadata).build())
            .setDurationUs(if (now.durationMs > 0) now.durationMs * 1000 else C.TIME_UNSET)
            .setIsSeekable(true)
            .build()
        val sounding = now.playing && !now.loading
        return State.Builder()
            .setAvailableCommands(commands)
            .setPlaylist(listOf(item))
            .setCurrentMediaItemIndex(0)
            // With one song, "repeat all" keeps Next and Previous on; the
            // app's own list and repeat setting decide what they play.
            .setRepeatMode(Player.REPEAT_MODE_ALL)
            .setPlayWhenReady(now.playing, Player.PLAY_WHEN_READY_CHANGE_REASON_USER_REQUEST)
            .setPlaybackState(if (now.loading) Player.STATE_BUFFERING else Player.STATE_READY)
            .setContentPositionMs(
                if (sounding) PositionSupplier.getExtrapolating(now.positionMs, 1f)
                else PositionSupplier.getConstant(now.positionMs),
            )
            .build()
    }

    override fun handleSetPlayWhenReady(playWhenReady: Boolean): ListenableFuture<*> {
        send("button", mapOf("command" to if (playWhenReady) "play" else "pause"))
        return waitForDart()
    }

    override fun handleStop(): ListenableFuture<*> {
        send("button", mapOf("command" to "stop"))
        return waitForDart()
    }

    override fun handleSeek(
        mediaItemIndex: Int,
        positionMs: Long,
        seekCommand: @Player.Command Int,
    ): ListenableFuture<*> {
        when (seekCommand) {
            Player.COMMAND_SEEK_TO_NEXT, Player.COMMAND_SEEK_TO_NEXT_MEDIA_ITEM ->
                send("button", mapOf("command" to "next"))
            Player.COMMAND_SEEK_TO_PREVIOUS, Player.COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM ->
                send("button", mapOf("command" to "previous"))
            else -> {
                if (positionMs == C.TIME_UNSET) return Futures.immediateVoidFuture()
                send("button", mapOf("command" to "seek", "ms" to positionMs.coerceAtLeast(0)))
            }
        }
        return waitForDart()
    }

    override fun handleRelease(): ListenableFuture<*> = Futures.immediateVoidFuture()
}

/// The foreground service that keeps the app running while a song plays
/// with the screen off, and holds the media session the lock screen, the
/// notification, headphones and watches control.
@UnstableApi
class PlaybackService : MediaSessionService() {
    private var session: MediaSession? = null

    override fun onCreate() {
        super.onCreate()
        // Kept in the foreground this long after a pause, so a song paused
        // by a call can go on after it; the Dart side resumes only within
        // the same time (PhoneMediaSession.resumeWithin).
        setForegroundServiceTimeoutMs(10 * 60 * 1000L)
        val player = MediaBridge.player
        if (player == null) {
            // Restarted by Android without the app: nothing to play.
            stopSelf()
            return
        }
        val open = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        session = MediaSession.Builder(this, player)
            .setSessionActivity(open)
            .build()
            .also { addSession(it) }
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaSession? = session

    /// Swiped away from Recents: a playing song goes on (the engine is kept,
    /// AppEngine); a paused one lets the service go.
    override fun onTaskRemoved(rootIntent: Intent?) {
        val player = session?.player
        if (player == null || !player.playWhenReady) stopSelf()
    }

    override fun onDestroy() {
        session?.release()
        session = null
        MediaBridge.serviceStopped()
        super.onDestroy()
    }
}
