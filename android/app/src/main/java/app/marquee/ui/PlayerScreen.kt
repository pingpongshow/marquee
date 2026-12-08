package app.marquee.ui

import app.marquee.core.WatchTogether
import androidx.compose.runtime.collectAsState
import androidx.compose.material.icons.filled.Groups
import android.app.Activity
import android.content.pm.ActivityInfo
import android.net.Uri
import android.view.WindowManager
import androidx.annotation.OptIn
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.focusable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Remove
import androidx.compose.material.icons.filled.Forward30
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.CastConnected
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Replay10
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.ui.platform.testTag
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.input.key.type
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.ProgressBarRangeInfo
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.progressBarRangeInfo
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.PlayerView
import androidx.navigation.NavHostController
import app.marquee.api.models.ItemDetail
import app.marquee.api.models.ItemSummary
import app.marquee.api.models.ItemType
import app.marquee.api.models.Marker
import app.marquee.api.models.MediaStream
import app.marquee.api.models.PlaybackDecision
import app.marquee.api.models.PlaybackProgress
import app.marquee.api.models.PlaybackRequest
import app.marquee.api.models.PlaybackSession
import app.marquee.core.AndroidProfile
import app.marquee.i18n.appLocale
import app.marquee.i18n.languageName
import app.marquee.i18n.t
import app.marquee.i18n.tk
import app.marquee.i18n.tn
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * What the viewer picked in the player's settings; null means the server's choice. The
 * timing offsets (PLAY-17) are sent together once either is changed, and the server
 * remembers them for this file.
 */
private data class Choice(val fileId: Long? = null, val audio: Long? = null, val subtitle: Long? = null, val maxKbps: Int? = null,
    val subOffset: Int? = null, val audioOffset: Int? = null, val nightMode: Boolean? = null) : java.io.Serializable // saved with the screen

/** What night mode (dialogue boost) does, under its switches. */
val NIGHT_MODE_HELP: String get() = t("Quieter loud scenes, clearer dialogue")

/**
 * Whether the player's Night mode switch shows on: the viewer's choice in this player, else
 * what the session has (the person's preference, when no choice was sent), else the preference.
 */
internal fun nightModeOn(chosen: Boolean?, session: Boolean?, preference: Boolean?): Boolean = chosen ?: session ?: preference ?: false

/** Quality caps offered in the player (kbps; null = no cap). */
private val qualities = listOf<Pair<String, Int?>>(
    tk("Original") to null, "20 Mbps 1080p" to 20_000, "12 Mbps 1080p" to 12_000, "8 Mbps 1080p" to 8_000,
    "4 Mbps 720p" to 4_000, "2 Mbps 720p" to 2_000, "1 Mbps 480p" to 1_000,
)

/** Playback speeds offered in the player (PLAY-19). */
internal val speeds = listOf(0.5f, 0.75f, 1f, 1.25f, 1.5f, 1.75f, 2f)

internal fun speedLabel(s: Float) = java.text.NumberFormat.getInstance(appLocale()).format(s.toDouble()) + "×"

/** ExoPlayer's errors for a decoder that can't be set up for a video, or fails on it. */
private val DECODER_ERRORS = androidx.media3.common.PlaybackException.ERROR_CODE_DECODER_INIT_FAILED..androidx.media3.common.PlaybackException.ERROR_CODE_DECODING_FORMAT_UNSUPPORTED

/** Subtitle and audio timing limits and step (PLAY-17), ms. */
private const val maxOffset = 30_000
private const val offsetStep = 100

/**
 * Plays a video: asks the server for a session (direct play, direct stream or transcode for
 * this device), plays it with ExoPlayer under Marquee's own controls (seek previews, audio,
 * subtitles, quality and versions), reports progress, offers Skip Intro/Credits and moves on
 * to the next episode. Downloads play from the device.
 */
@OptIn(UnstableApi::class)
@Composable
fun PlayerScreen(nav: NavHostController, itemId: Long, startMs: Long?, groupId: String? = null, onDemandRoute: String? = null) {
    val marquee = LocalMarquee.current
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val player = remember { videoPlayer(context, seekIncrements = true) }
    var session by remember { mutableStateOf<PlaybackSession?>(null) }
    var detail by remember { mutableStateOf<ItemDetail?>(null) }
    var thumbs by remember { mutableStateOf<TrickplayThumbs?>(null) }
    // The viewer's choices and the place reached outlive the screen being rebuilt (the system
    // ending the app in the background, a change of configuration): it carries on where it was,
    // not from where the player was first opened (the start, after Up Next).
    var choice by rememberSaveable { mutableStateOf(Choice()) }
    var reached by rememberSaveable { mutableStateOf<Long?>(null) }
    val startAt = remember { reached } ?: startMs
    // Set once a video played as it is wouldn't decode: it's asked for again as 8-bit SDR.
    var cautious by rememberSaveable { mutableStateOf(false) }
    // The session whose tracks the player was last set to (see applyServerTracks).
    var tracksApplied by remember { mutableStateOf<String?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var position by remember { mutableLongStateOf(0L) }
    var duration by remember { mutableLongStateOf(0L) }
    var playing by remember { mutableStateOf(false) }
    var buffering by remember { mutableStateOf(true) }
    var controls by remember { mutableStateOf(true) }
    var settings by remember { mutableStateOf(false) }
    var lastTouch by remember { mutableIntStateOf(0) } // bumps keep the controls up
    var scrub by remember { mutableStateOf<Long?>(null) }
    // A dialog opened from the controls (Cast): the controls stay up while it's open.
    var menuOpen by remember { mutableStateOf(false) }
    // Set while the video plays on a Cast device (D82); the local player stays idle then.
    var casting by remember { mutableStateOf(false) }
    // The item's details, once loaded (or null if they couldn't be): the Cast hand-off waits for them.
    val detailReady = remember { CompletableDeferred<ItemDetail?>() }
    // This player's own place in navigation: it only moves on (or back) while it's still showing.
    val ownEntry = remember { nav.currentBackStackEntry }
    fun stillShowing() = ownEntry != null && nav.currentBackStackEntry === ownEntry
    // Watch together (SYNC-1).
    val together = remember { WatchTogether(marquee, player, itemId, scope) }
    val group by together.group.collectAsState()
    val groupError by together.error.collectAsState()
    var groupPanel by remember { mutableStateOf(false) }
    var finding by remember { mutableStateOf(false) }
    // Playback speed (PLAY-19): 1× for every new video.
    var speed by remember { mutableFloatStateOf(1f) }
    // Cinema trailers (PLAY-18): what plays before the movie, and which one is playing (-1 = the movie).
    var rolls by remember { mutableStateOf(emptyList<ItemSummary>()) }
    var roll by remember { mutableIntStateOf(-1) }
    // Bumped by a timing change; the session restarts once the stepping stops.
    var timingChange by remember { mutableIntStateOf(0) }
    // Up Next, once the video has finished: the next one's countdown, with a rating request (USER-19) under its details.
    var endNext by remember { mutableStateOf<Long?>(null) }
    var nextDetail by remember { mutableStateOf<ItemDetail?>(null) }
    var endBackdrop by remember { mutableStateOf<Long?>(null) }
    var endPrompt by remember { mutableStateOf<app.marquee.core.RatingRequest?>(null) }
    var countdown by remember { mutableIntStateOf(UP_NEXT_SECONDS) }
    var countdownHeld by remember { mutableStateOf(false) }
    // Set once the end was dealt with, so closing the player doesn't ask again.
    val endHandled = remember { booleanArrayOf(false) }
    // Set when this player gives way to the next video, which keeps the Offline Library's order going.
    val movingOn = remember { booleanArrayOf(false) }
    LaunchedEffect(groupId) { if (groupId != null) { delay(1500); together.join(groupId) } }
    // Playing in order from the Offline Library while this video is one of those; anything else ends that.
    val queue = remember(itemId) { marquee.videoQueue.takeIf { itemId in it } ?: emptyList<Long>().also { marquee.videoQueue = it } }
    /** What comes next: the next video of the Offline Library's order, or the next episode. */
    suspend fun upNext(): Long? = if (queue.isNotEmpty()) queue.getOrNull(queue.indexOf(itemId) + 1)
        else withContext(Dispatchers.IO) { runCatching { marquee.items.nextItem(itemId) }.getOrNull() }?.id
    // Downloaded: play the file on the device, even when the server is reachable (D64).
    val downloads = LocalDownloads.current
    val local = remember(itemId) { downloads.localFile(itemId) }
    fun recordLocal(ended: Boolean = false) {
        val dur = player.duration
        val pos = player.currentPosition
        if (local == null || pos <= 0) return
        downloads.recordProgress(itemId, pos, watched = ended || (dur > 0 && pos >= dur * 0.9))
    }

    /**
     * The time limit was reached (kids' profiles): the player closes and the reason shows full
     * screen. The session has already ended on the server.
     */
    fun timeUp(reason: String) {
        endHandled[0] = true
        player.pause()
        marquee.timeLimits.block(reason)
        if (stillShowing()) nav.popBackStack()
    }

    fun report(state: PlaybackProgress.State) {
        val s = session ?: return
        val pos = player.currentPosition
        marquee.scope.launch {
            runCatching { marquee.playback.reportPlayback(s.id, PlaybackProgress(pos, state)) }.onFailure { e ->
                // The time ran out while playing: the server ended the session.
                app.marquee.core.TimeLimitRules.reason(e)?.let { r -> withContext(Dispatchers.Main) { if (session?.id == s.id) { session = null; timeUp(r) } } }
            }
        }
    }

    fun closeSession(s: PlaybackSession?, pos: Long) {
        if (s != null) marquee.scope.launch {
            runCatching { marquee.playback.reportPlayback(s.id, PlaybackProgress(pos, PlaybackProgress.State.PAUSED)) }
            runCatching { marquee.playback.stopPlayback(s.id) }
        }
    }

    /**
     * Starts (or restarts, after a settings change) a server session at a position. A trailer
     * before the movie plays as its own session, with the server's choices.
     */
    suspend fun start(at: Long?, c: Choice, playId: Long = itemId) = withContext(Dispatchers.Main) {
        val old = session
        val profile = if (cautious) AndroidProfile.cautious else AndroidProfile.profile
        val req = if (playId != itemId) PlaybackRequest(playId, profile, startMs = at)
        else PlaybackRequest(itemId, profile, fileId = c.fileId, audioStreamId = c.audio, subtitleStreamId = c.subtitle,
            startMs = at, maxBitrateKbps = c.maxKbps, subtitleOffsetMs = c.subOffset, audioOffsetMs = c.audioOffset,
            // Only an explicit choice is sent; otherwise the server uses the person's preference.
            nightMode = c.nightMode)
        // Started on the session's own scope: if the screen goes away while the server is
        // starting it, the session is stopped as soon as it arrives rather than left running.
        val pending = marquee.scope.async { runCatching { marquee.playback.startPlayback(req) } }
        val result = try {
            pending.await()
        } catch (e: CancellationException) {
            marquee.scope.launch { pending.await().getOrNull()?.let { closeSession(it, at ?: 0) } }
            throw e
        }
        // Casting began meanwhile: the video plays there, not here.
        if (casting) { result.getOrNull()?.let { closeSession(it, at ?: 0) }; return@withContext }
        result
            .onSuccess { s ->
                if (old != null) closeSession(old, player.currentPosition)
                session = s
                error = null
                tracksApplied = null
                val item = MediaItem.Builder().setUri(marquee.absolute(s.url))
                // Text subtitles come as a WebVTT sidecar.
                s.subtitleUrl?.takeIf { s.subtitleFormat == PlaybackSession.SubtitleFormat.VTT }?.let { u ->
                    item.setSubtitleConfigurations(listOf(
                        MediaItem.SubtitleConfiguration.Builder(Uri.parse(marquee.absolute(u))).setMimeType(MimeTypes.TEXT_VTT)
                            .setId(SERVER_SUBTITLE_ID).setSelectionFlags(C.SELECTION_FLAG_DEFAULT or C.SELECTION_FLAG_FORCED).build(),
                    ))
                }
                player.setMediaItem(item.build())
                player.prepare()
                if (s.startMs > 0) player.seekTo(s.startMs)
                player.playWhenReady = true
            }
            .onFailure { e ->
                val limit = app.marquee.core.TimeLimitRules.reason(e)
                if (limit != null) timeUp(limit)
                else if (onDemandRoute != null) playOnDemand(nav, context, onDemandRoute)
                else error = serverMessage(e, t("Couldn't start playback"))
            }
    }

    // ExoPlayer is main-thread only; don't rely on the effect's dispatcher for that.
    LaunchedEffect(itemId) {
        launch {
            detail = withContext(Dispatchers.IO) { runCatching { marquee.items.getItem(itemId) }.getOrNull() }
            detailReady.complete(detail)
            // Played again: this device's earlier watched marks give way to what the server will now say (USER-6).
            marquee.watch.forget(itemId, detail?.parentId, detail?.grandparentId)
        }
        launch { thumbs = TrickplayThumbs.load(marquee, itemId) }
        // Already casting: the Cast hand-off below plays it there instead.
        if (local == null && marquee.cast.device.value != null) return@LaunchedEffect
        // A download plays on the device, but a time limit still applies: the server's word when
        // it can be reached, the last status it gave when it can't.
        val refusal = if (local != null) marquee.timeLimits.refusalForLocal() else null
        if (refusal != null) withContext(Dispatchers.Main) { timeUp(refusal) }
        else if (local != null) withContext(Dispatchers.Main) {
            player.setMediaItem(MediaItem.fromUri(Uri.fromFile(local)))
            player.prepare()
            val begin = startAt ?: downloads.resumePosition(itemId)
            if (begin > 0) player.seekTo(begin)
            player.playWhenReady = true
        } else {
            // Cinema trailers (PLAY-18): a movie started from the beginning (not resumed) gets
            // the server's trailers and pre-roll first; the list is empty when they're off.
            val d = detailReady.await()
            val fromStart = startAt == 0L || (startAt == null && (d?.viewOffsetMs ?: 0) <= 0)
            val pre = if (d?.type == ItemType.MOVIE && fromStart && groupId == null)
                withContext(Dispatchers.IO) { runCatching { marquee.playback.listPrerolls(itemId) }.getOrDefault(emptyList()) } else emptyList()
            if (pre.isNotEmpty() && !casting) {
                rolls = pre
                roll = 0
                start(0, choice, pre[0].id)
            } else start(startAt, choice)
        }
    }
    // A download playing while the server can be reached: a limited profile's time is checked each minute.
    LaunchedEffect(local) {
        if (local == null) return@LaunchedEffect
        while (true) {
            delay(60_000)
            if (marquee.timeLimits.cached()?.limited != true) continue
            val st = marquee.timeLimits.refresh() ?: continue
            if (!st.allowedNow) { timeUp(st.reason?.takeIf { it.isNotBlank() } ?: app.marquee.core.TimeLimitRules.DEFAULT_REASON); break }
        }
    }
    // Watching together keeps everyone at 1×.
    LaunchedEffect(group != null) { if (group != null && speed != 1f) { speed = 1f; player.setPlaybackSpeed(1f) } }
    fun playNext(next: Long) {
        if (!stillShowing()) return
        movingOn[0] = true
        // This player's own entry gives way to the next one's (found by its destination, whatever
        // arguments the route has), so Back leaves the players instead of going back through each
        // video watched, starting it again.
        nav.navigate("player/$next?start=0") { popUpTo(ownEntry!!.destination.id) { inclusive = true } }
    }
    // Up Next counts down unless the person is using the rating card; then the next video plays.
    LaunchedEffect(endNext, countdownHeld) {
        val next = endNext ?: return@LaunchedEffect
        if (countdownHeld) return@LaunchedEffect
        while (countdown > 0) { delay(1000); countdown-- }
        playNext(next)
    }
    LaunchedEffect(timingChange) {
        if (timingChange == 0) return@LaunchedEffect
        delay(800)
        start(player.currentPosition, choice)
    }

    /** After the trailers (or on Skip all): the movie itself, at 1×. */
    fun startFeature() {
        roll = -1
        rolls = emptyList()
        speed = 1f
        player.setPlaybackSpeed(1f)
        scope.launch { start(startAt, choice) }
    }

    fun nextRoll() {
        if (roll + 1 < rolls.size) {
            roll++
            val r = rolls[roll]
            scope.launch { start(0, Choice(), r.id) }
        } else startFeature()
    }
    LaunchedEffect(Unit) {
        withContext(Dispatchers.Main) {
            var ticks = 0
            while (true) {
                position = player.currentPosition
                duration = player.duration.coerceAtLeast(0)
                // The place to carry on from if the screen is rebuilt: the video's own, once it's loading or playing here.
                if (roll < 0 && !casting && (session != null || local != null) &&
                    (player.playbackState == Player.STATE_READY || player.playbackState == Player.STATE_BUFFERING)) reached = position
                if (player.isPlaying && ++ticks % 10 == 0) report(PlaybackProgress.State.PLAYING)
                delay(500)
            }
        }
    }
    // Controls (top buttons included) fade after about 3 s of playing untouched; never while
    // paused, scrubbing, or with a menu open. A tap on the video brings them back.
    LaunchedEffect(controls, lastTouch, playing, settings, scrub, menuOpen, groupPanel) {
        if (controls && playing && !settings && !menuOpen && !groupPanel && scrub == null) { delay(3000); controls = false }
    }
    VideoWindow()
    PauseInBackground(player)
    DisposableEffect(Unit) {
        val listener = object : Player.Listener {
            // Once the file's tracks are known, the player uses the ones the server chose for
            // this session (PLAY-8): the show's remembered audio and subtitles, or the viewer's.
            override fun onTracksChanged(tracks: androidx.media3.common.Tracks) {
                val s = session ?: return
                if (tracksApplied == s.id || tracks.groups.isEmpty() || local != null || roll >= 0) return
                tracksApplied = s.id
                val streams = detail?.versions.orEmpty().flatMap { it.files }.firstOrNull { it.id == s.fileId }?.streams.orEmpty()
                applyServerTracks(player, tracks, s, streams)
            }
            override fun onIsPlayingChanged(isPlaying: Boolean) {
                playing = isPlaying
                if (!isPlaying) recordLocal()
                report(if (isPlaying) PlaybackProgress.State.PLAYING else PlaybackProgress.State.PAUSED)
            }
            override fun onPlaybackStateChanged(state: Int) {
                buffering = state == Player.STATE_BUFFERING || state == Player.STATE_IDLE
                if (state != Player.STATE_ENDED) return
                if (roll >= 0) { nextRoll(); return }
                if (endHandled[0]) return
                endHandled[0] = true
                // Watched to the end: maybe ask for a rating (USER-19).
                val d = detail?.takeIf { marquee.wantsRating(it) }
                d?.let { marquee.askedRating(it.id) }
                if (local != null) {
                    recordLocal(ended = true)
                    // In order from the Offline Library: on to the next one if it's downloaded too.
                    val next = queue.getOrNull(queue.indexOf(itemId) + 1)?.takeIf { downloads.localFile(it) != null }
                    if (next != null) playNext(next)
                    else if (stillShowing()) { d?.let { marquee.requestRating(ratingRequestFor(marquee, it)) }; nav.popBackStack() }
                    return
                }
                report(PlaybackProgress.State.PAUSED)
                // Up next: the following episode (or nothing), unless the viewer has already left.
                marquee.scope.launch(Dispatchers.Main) {
                    val next = upNext()
                    if (!stillShowing()) return@launch
                    if (next != null) {
                        // Its details for the Up Next screen, and the show's art behind it.
                        val cur = detail
                        val (nd, show) = withContext(Dispatchers.IO) {
                            val n = async { runCatching { marquee.items.getItem(next) }.getOrNull() }
                            val sh = async { cur?.grandparentId?.takeIf { cur.images?.backdrop == null }?.let { runCatching { marquee.items.getItem(it) }.getOrNull() } }
                            n.await() to sh.await()
                        }
                        if (!stillShowing()) return@launch
                        // The stars sit under the next one's details; ignored, the next one still plays.
                        controls = false
                        nextDetail = nd
                        endBackdrop = cur?.images?.backdrop ?: show?.images?.backdrop ?: nd?.images?.backdrop ?: nd?.images?.thumb
                        endPrompt = d?.let { ratingRequestFor(marquee, it) }
                        countdown = UP_NEXT_SECONDS
                        endNext = next
                    } else {
                        d?.let { marquee.requestRating(ratingRequestFor(marquee, it)) }
                        nav.popBackStack()
                    }
                }
            }
            override fun onPlayerError(e: androidx.media3.common.PlaybackException) {
                // A trailer that won't play is skipped rather than holding up the movie.
                if (roll >= 0) { nextRoll(); return }
                // The decoder wouldn't take a video sent as it is (a 10-bit or HDR kind it doesn't
                // play after all, like H.264 High 10): once more, asking for what every device plays.
                if (!cautious && local == null && e.errorCode in DECODER_ERRORS && AndroidProfile.profile != AndroidProfile.cautious) {
                    cautious = true
                    val at = player.currentPosition
                    scope.launch { start(at, choice) }
                    return
                }
                if (onDemandRoute != null) { playOnDemand(nav, context, onDemandRoute); return }
                error = t("This video can't be played on this device ({error}).", "error" to e.errorCodeName)
            }
        }
        player.addListener(listener)
        onDispose {
            val s = session
            val pos = player.currentPosition
            // Closed after watching most of it (counts as watched): ask for a rating over the page below (USER-19).
            val dur = player.duration
            val d = detail
            if (!endHandled[0] && roll < 0 && !casting && d != null && dur > 0 && pos >= dur * 0.9 && marquee.wantsRating(d)) {
                marquee.askedRating(d.id)
                marquee.requestRating(ratingRequestFor(marquee, d))
            }
            recordLocal()
            // Left for good (not on to the next video, nor rebuilt with the screen): the Offline
            // Library's order ends here, so the same video played later from its own page goes on
            // to the next episode, not that order's next.
            if (!movingOn[0] && (context as? Activity)?.isChangingConfigurations != true) marquee.videoQueue = emptyList()
            // Smart downloads catch up (the next episode, removing a watched one) soon after.
            downloads.smart.runSoon()
            together.leave()
            player.removeListener(listener)
            player.release()
            closeSession(s, pos)
        }
    }

    fun poke() { controls = true; lastTouch++ }

    // Chromecast (D82): when a Cast device connects, the video moves there at the current
    // position; when casting stops, it carries on here from where the TV was.
    val castDevice by marquee.cast.device.collectAsState()
    var castError by remember { mutableStateOf<String?>(null) }
    val onCastFinished = remember { { if (stillShowing()) nav.popBackStack() } }
    LaunchedEffect(castDevice) {
        if (castDevice != null && local == null && !casting) {
            casting = true
            roll = -1
            rolls = emptyList()
            castError = null
            val here = session
            player.pause()
            closeSession(here, player.currentPosition)
            session = null
            // The title, artwork and resume point come from the details, so wait for them.
            val d = detailReady.await()
            // Opened while already casting nothing played here: start where asked, or resume.
            val at = if (here == null) startAt ?: d?.viewOffsetMs ?: 0 else player.currentPosition
            val title = d?.let { if (it.type == ItemType.EPISODE) "${it.grandparentTitle ?: ""} · ${it.title}" else it.title } ?: ""
            marquee.cast.onFinished = onCastFinished
            castError = marquee.cast.load(itemId, at, title, d?.year?.toString(), marquee.imageUrl(d?.images?.backdrop ?: d?.images?.poster, 640), music = false,
                fileId = choice.fileId, audioStreamId = choice.audio, subtitleStreamId = choice.subtitle)
        } else if (castDevice == null && casting) {
            casting = false
            castError = null
            if (marquee.cast.onFinished === onCastFinished) marquee.cast.onFinished = null
            start(marquee.cast.position.value.first, choice)
        }
    }
    DisposableEffect(Unit) {
        // Only clears its own hand-off: the next episode's player may have set one already.
        onDispose { if (marquee.cast.onFinished === onCastFinished) marquee.cast.onFinished = null }
    }
    fun seekBy(ms: Long) {
        val target = ((scrub ?: player.currentPosition) + ms).coerceIn(0, duration.coerceAtLeast(1))
        scrub = target
        poke()
    }
    fun commitScrub() { scrub?.let { player.seekTo(it) }; scrub = null; poke() }

    val rootFocus = remember { FocusRequester() }
    LaunchedEffect(controls, settings) { if (!controls && !settings && endNext == null) runCatching { rootFocus.requestFocus() } }

    Box(
        Modifier.fillMaxSize().background(Color.Black)
            .semantics {
                contentDescription = t("Video player")
                stateDescription = if (playing) t("Playing") else t("Paused")
                // Where it is, in seconds (for TalkBack and the UI tests).
                progressBarRangeInfo = ProgressBarRangeInfo((position / 1000f), 0f..(duration / 1000f).coerceAtLeast(1f))
            }
            .focusRequester(rootFocus)
            // TV remote with the controls hidden, or mid-scrub: left/right scrub with previews,
            // select jumps there (or plays/pauses).
            .onPreviewKeyEvent { e ->
                if (e.type != KeyEventType.KeyDown || settings || endNext != null || (controls && scrub == null)) return@onPreviewKeyEvent false
                when (e.key) {
                    Key.DirectionLeft -> { seekBy(-10_000); true }
                    Key.DirectionRight -> { seekBy(10_000); true }
                    Key.DirectionCenter, Key.Enter, Key.MediaPlayPause -> {
                        if (scrub != null) commitScrub() else { if (player.isPlaying) player.pause() else player.play(); poke() }
                        true
                    }
                    Key.DirectionUp, Key.DirectionDown -> { if (scrub != null) { scrub = null; poke(); true } else { poke(); true } }
                    Key.Back, Key.Escape -> if (scrub != null) { scrub = null; true } else false
                    else -> false
                }
            }
            .focusable()
            .clickable(remember { MutableInteractionSource() }, indication = null) { if (endNext != null) return@clickable; if (controls) controls = false else poke() },
    ) {
        // Subtitle appearance (PLAY-20) follows the person to every app.
        val me by marquee.me.collectAsState()
        val subStyle = me?.preferences?.subtitleStyle
        AndroidView({
            PlayerView(it).apply {
                this.player = player
                useController = false
                keepScreenOn = true
                resizeMode = AspectRatioFrameLayout.RESIZE_MODE_FIT
            }
        }, Modifier.fillMaxSize(), update = { v -> v.subtitleView?.let { applySubtitleStyle(it, subStyle) } })
        if ((buffering && error == null) || (session == null && local == null && error == null)) CircularProgressIndicator(Modifier.align(Alignment.Center))
        error?.let { Text(it, Modifier.align(Alignment.Center).padding(24.dp), color = MaterialTheme.colorScheme.error) }

        // Scrubbing with the controls hidden (TV): just the preview and the bar.
        if (!controls && scrub != null) Column(Modifier.align(Alignment.BottomCenter).fillMaxWidth().padding(horizontal = 48.dp, vertical = 32.dp)) {
            ScrubBar(scrub!!, duration, thumbs, onChange = { scrub = it }, onDone = ::commitScrub)
        }

        if (casting) CastingPanel(castDevice ?: "", detail?.title ?: "", castError, onClose = { nav.popBackStack() })
        AnimatedVisibility(controls && !casting && endNext == null, Modifier.fillMaxSize(), enter = fadeIn(), exit = fadeOut()) {
            Box(Modifier.fillMaxSize().background(Brush.verticalGradient(0f to Color.Black.copy(alpha = 0.7f), 0.3f to Color.Transparent, 0.65f to Color.Transparent, 1f to Color.Black.copy(alpha = 0.8f)))) {
                // Top: back, title, settings.
                Row(Modifier.align(Alignment.TopStart).fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                    IconButton({ nav.popBackStack() }, Modifier.focusRing()) { Icon(Icons.AutoMirrored.Filled.ArrowBack, t("Close player"), tint = Color.White) }
                    Column(Modifier.weight(1f).padding(start = 8.dp)) {
                        val d = detail
                        if (d?.type == ItemType.EPISODE) Text(d.grandparentTitle ?: "", color = Color.White.copy(alpha = 0.75f), style = MaterialTheme.typography.labelLarge)
                        Text(d?.let { if (it.type == ItemType.EPISODE) listOfNotNull(it.parentTitle, it.index?.let { i -> t("E{episode}", "episode" to i) }, it.title).joinToString(" · ") else it.title } ?: "",
                            color = Color.White, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                    // Thumbs up and down on the film, or an episode's show (USER-21): they steer what's suggested.
                    if (roll < 0) detail?.let { VideoThumbs(it) }
                    if (local == null && roll < 0) IconButton({ if (group == null) together.start() else groupPanel = true; poke() }, Modifier.focusRing()) {
                        val g = group
                        if (g == null) Icon(Icons.Filled.Groups, t("Watch together"), tint = Color.White)
                        else Row(verticalAlignment = Alignment.CenterVertically) {
                            Icon(Icons.Filled.Groups, t("Watching together"), tint = Gold)
                            Text("${g.members.size}", color = Gold, style = MaterialTheme.typography.labelSmall)
                        }
                    }
                    if (local == null && roll < 0) CastButton(onOpenChange = { menuOpen = it; poke() })
                    if (local == null && roll < 0) IconButton({ settings = true; poke() }, Modifier.focusRing()) { Icon(Icons.Filled.Settings, t("Playback settings"), tint = Color.White) }
                }
                // Middle: back 10, play/pause, forward 30.
                Row(Modifier.align(Alignment.Center), horizontalArrangement = Arrangement.spacedBy(36.dp), verticalAlignment = Alignment.CenterVertically) {
                    IconButton({ player.seekBack(); poke() }, Modifier.focusRing().size(56.dp)) { Icon(Icons.Filled.Replay10, t("Back 10 seconds"), Modifier.size(36.dp), tint = Color.White) }
                    IconButton({ if (player.isPlaying) player.pause() else player.play(); poke() }, Modifier.focusRing().size(76.dp).initialFocus(marquee.isTv)) {
                        Icon(if (playing) Icons.Filled.Pause else Icons.Filled.PlayArrow, if (playing) t("Pause") else t("Play"), Modifier.size(56.dp), tint = Color.White)
                    }
                    IconButton({ player.seekForward(); poke() }, Modifier.focusRing().size(56.dp)) { Icon(Icons.Filled.Forward30, t("Forward 30 seconds"), Modifier.size(36.dp), tint = Color.White) }
                }
                // Bottom: the scrubber.
                Column(Modifier.align(Alignment.BottomCenter).fillMaxWidth().padding(horizontal = 24.dp, vertical = 16.dp)) {
                    ScrubBar(scrub ?: position, duration, thumbs, scrubbing = scrub != null, onChange = { scrub = it; poke() }, onDone = ::commitScrub)
                }
            }
        }

        val marker = session?.markers?.firstOrNull { position >= it.startMs && position < it.endMs - 1000 }
        if (marker != null) Button(
            onClick = { player.seekTo(marker.endMs + 500) },
            modifier = Modifier.align(Alignment.BottomEnd).padding(bottom = if (controls) 96.dp else 32.dp, end = 32.dp).focusRing(),
        ) { Text(if (marker.kind == Marker.Kind.CREDITS) t("Skip Credits") else t("Skip Intro")) }

        // The trailer playing, and the way past it (PLAY-18).
        rolls.getOrNull(roll)?.let { r ->
            Row(
                Modifier.align(Alignment.BottomEnd).padding(bottom = if (controls) 96.dp else 32.dp, end = 32.dp)
                    .background(Color.Black.copy(alpha = 0.6f), androidx.compose.foundation.shape.RoundedCornerShape(12.dp)).padding(start = 16.dp, end = 8.dp, top = 6.dp, bottom = 6.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text(t("Trailer · {title}", "title" to (r.parentTitle ?: r.title)), color = Color.White, maxLines = 1, overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.widthIn(max = 280.dp))
                TextButton({ nextRoll() }, Modifier.focusRing()) { Text(t("Skip"), color = Gold) }
                Button({ startFeature() }, Modifier.focusRing()) { Text(t("Skip all")) }
            }
        }

        // Up Next: the video just watched, the next one's countdown and details, and the rating request (USER-19).
        endNext?.let { next ->
            UpNextScreen(
                previous = upNextEntry(detail),
                next = upNextEntry(nextDetail),
                backdropUrl = marquee.imageUrl(endBackdrop, 960),
                seconds = countdown, held = countdownHeld,
                onPlayNext = { playNext(next) },
                onReplay = { playNext(itemId) },
                onCancel = { if (stillShowing()) nav.popBackStack() },
                extra = endPrompt?.let { p -> {
                    RatingPromptCard(p, onDone = { endPrompt = null; countdownHeld = false }, Modifier.padding(top = 12.dp), onInteract = { countdownHeld = true })
                } },
            )
        }

        groupError?.let { Text(it, Modifier.align(Alignment.TopCenter).padding(top = 72.dp), color = MaterialTheme.colorScheme.error) }
        val g = group
        if (groupPanel && g != null) androidx.compose.material3.AlertDialog(
            onDismissRequest = { groupPanel = false },
            title = { Text(t("Watching together")) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(t("Play, pause and seeking are shared. Others join from Home."), color = MaterialTheme.colorScheme.onSurfaceVariant)
                    g.members.forEach { m -> Text(if (m.buffering) t("• {name} (loading)", "name" to m.name) else "• ${m.name}") }
                    if (g.lastBy != null && g.lastAction != null) Text("${g.lastBy}: ${g.lastAction}", style = MaterialTheme.typography.bodySmall)
                }
            },
            confirmButton = { TextButton({ together.leave(); groupPanel = false }, Modifier.focusRing()) { Text(t("Leave the group")) } },
            dismissButton = { TextButton({ groupPanel = false }, Modifier.focusRing()) { Text(t("Close")) } },
        )
        if (settings) PlayerSettings(
            detail, session, choice, nightPreference = me?.preferences?.nightMode,
            together = group != null, speed = speed,
            onSpeed = { s ->
                settings = false
                speed = s
                player.setPlaybackSpeed(s)
                poke()
            },
            onTiming = { sub, audio ->
                // Both are sent once either changes; the restart waits for the stepping to stop.
                choice = choice.copy(subOffset = sub, audioOffset = audio)
                timingChange++
            },
            onPick = { c ->
                settings = false
                choice = c
                val at = player.currentPosition
                scope.launch { start(at, c) }
            },
            onClose = { settings = false; poke() },
            onFind = { settings = false; finding = true },
        )
        if (finding) FindSubtitles(itemId, bazarr = detail?.type == ItemType.MOVIE || detail?.type == ItemType.EPISODE, onClose = { finding = false; poke() },
            onQueued = {
                // Bazarr fetches it in the background (META-12): pick up the new track when it lands.
                scope.launch {
                    for (wait in listOf(15_000L, 15_000L, 30_000L)) {
                        delay(wait)
                        withContext(Dispatchers.IO) { runCatching { marquee.items.getItem(itemId) }.getOrNull() }?.let { detail = it }
                    }
                }
            }) { streamId ->
            finding = false
            val c = choice.copy(subtitle = streamId)
            choice = c
            val at = player.currentPosition
            scope.launch {
                detail = withContext(Dispatchers.IO) { runCatching { marquee.items.getItem(itemId) }.getOrNull() } ?: detail
                start(at, c)
            }
        }
    }
}

/** A library video for the Up Next screen: an episode's show, season and number, or a film's year. */
/**
 * The player's thumbs up and down (USER-21), on the film or, for an episode, its show, whose
 * own state is loaded for them. Nothing for other videos.
 */
@Composable
private fun VideoThumbs(d: ItemDetail) {
    val marquee = LocalMarquee.current
    val showId = d.grandparentId?.takeIf { d.type == ItemType.EPISODE }
    if (d.type != ItemType.MOVIE && showId == null) return
    var show by remember(showId) { mutableStateOf<ItemDetail?>(null) }
    LaunchedEffect(showId) {
        if (showId != null) show = withContext(Dispatchers.IO) { runCatching { marquee.items.getItem(showId) }.getOrNull() }
    }
    val id = showId ?: d.id
    val title = if (showId != null) d.grandparentTitle ?: d.title else d.title
    val liked = if (showId != null) show?.liked else d.liked
    val disliked = if (showId != null) show?.disliked else d.disliked
    LikeButton(id, title, liked, Modifier.testTag("player-like"))
    VideoDislikeButton(id, title, disliked, Modifier.testTag("player-dislike"))
}

@Composable
private fun upNextEntry(d: ItemDetail?): UpNextEntry {
    val marquee = LocalMarquee.current
    if (d == null) return UpNextEntry(null, "", null, null)
    val episode = d.type == ItemType.EPISODE
    // Seasons are known by their titles here ("Season 5", "Specials").
    val season = d.parentTitle?.let { t -> Regex("\\d+").find(t)?.value?.toIntOrNull() ?: if (t.startsWith("Special", ignoreCase = true)) 0 else null }
    val label = if (episode) episodeLabel(season, d.index) ?: d.parentTitle?.uppercase() else d.year?.toString()
    val image = if (episode) d.images?.thumb ?: d.images?.backdrop else d.images?.backdrop ?: d.images?.thumb ?: d.images?.poster
    return UpNextEntry(if (episode) d.grandparentTitle else null, d.title, label, marquee.imageUrl(image, 480) ?: marquee.imageUrl(d.images?.poster, 240), d.summary)
}

/** Times and a slider; while scrubbing, the preview frame floats above the thumb. */
@Composable
internal fun ScrubBar(pos: Long, dur: Long, thumbs: TrickplayThumbs?, scrubbing: Boolean = true, onChange: (Long) -> Unit, onDone: () -> Unit) {
    val frac = if (dur > 0) pos.toFloat() / dur else 0f
    BoxWithConstraints(Modifier.fillMaxWidth()) {
        if (scrubbing && thumbs != null && dur > 0) {
            val thumbW = 200.dp
            val x = (maxWidth * frac - thumbW / 2).coerceIn(0.dp, maxWidth - thumbW)
            PreviewThumb(thumbs, pos, Modifier.offset(x = x, y = (-150).dp).width(thumbW))
        }
        Column {
            Slider(
                value = frac, onValueChange = { onChange((it * dur).toLong()) }, onValueChangeFinished = onDone,
                colors = SliderDefaults.colors(thumbColor = Gold, activeTrackColor = Gold, inactiveTrackColor = Color.White.copy(alpha = 0.3f)),
                modifier = Modifier.fillMaxWidth().focusRing().semantics { contentDescription = t("Position") },
            )
            Row(Modifier.fillMaxWidth()) {
                Text(formatTime(pos), color = Color.White, style = MaterialTheme.typography.labelMedium)
                Spacer(Modifier.weight(1f))
                Text("-" + formatTime((dur - pos).coerceAtLeast(0)), color = Color.White, style = MaterialTheme.typography.labelMedium)
            }
        }
    }
}

/** Audio, subtitles, quality and version, applied by restarting the session where it is. */
@Composable
private fun PlayerSettings(
    detail: ItemDetail?, session: PlaybackSession?, choice: Choice, nightPreference: Boolean?, together: Boolean, speed: Float,
    onSpeed: (Float) -> Unit, onTiming: (sub: Int, audio: Int) -> Unit,
    onPick: (Choice) -> Unit, onClose: () -> Unit, onFind: () -> Unit = {},
) {
    val version = detail?.versions?.firstOrNull { v -> v.files.any { it.id == (choice.fileId ?: session?.fileId) } } ?: detail?.versions?.firstOrNull()
    val file = version?.files?.firstOrNull { it.id == (choice.fileId ?: session?.fileId) } ?: version?.files?.firstOrNull()
    val streams = file?.streams.orEmpty()
    val audio = streams.filter { it.kind == MediaStream.Kind.AUDIO }
    val subs = streams.filter { it.kind == MediaStream.Kind.SUBTITLE }
    val curAudio = choice.audio ?: session?.audioStreamId
    val curSub = if (choice.subtitle == -1L) null else choice.subtitle ?: session?.subtitleStreamId
    val subOffset = choice.subOffset ?: session?.subtitleOffsetMs ?: 0
    val audioOffset = choice.audioOffset ?: session?.audioOffsetMs ?: 0
    // Back closes the panel (not the player), on phones and TVs alike. The scrim and the panel catch
    // taps but never the D-pad's focus, which would go somewhere unseen.
    Box(Modifier.fillMaxSize().closeOnBack(onClose).background(Color.Black.copy(alpha = 0.6f)).focusProperties { canFocus = false }
        .clickable(remember { MutableInteractionSource() }, null, onClick = onClose)) {
        LazyColumn(
            Modifier.align(Alignment.CenterEnd).width(340.dp).fillMaxSize().background(MaterialTheme.colorScheme.surface).padding(vertical = 16.dp)
                .focusProperties { canFocus = false }.clickable(remember { MutableInteractionSource() }, null) {},
        ) {
            item { Text(t("Playback"), Modifier.padding(16.dp), style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold) }
            if ((detail?.versions?.size ?: 0) > 1) {
                item { Heading(t("Version")) }
                items(detail!!.versions) { v ->
                    Option(versionLabel(v), v.id == version?.id, first = false) {
                        v.files.firstOrNull()?.let { f -> onPick(choice.copy(fileId = f.id, audio = null, subtitle = null)) }
                    }
                }
            }
            item { Heading(t("Audio")) }
            if (audio.size > 1) items(audio) { a -> Option(streamLabel(a), a.id == curAudio) { onPick(choice.copy(audio = a.id)) } }
            // Night mode: switching restarts the session where it is with the new setting.
            item {
                val night = nightModeOn(choice.nightMode, session?.nightMode, nightPreference)
                ToggleOption(t("Night mode"), NIGHT_MODE_HELP, night) { onPick(choice.copy(nightMode = !night)) }
            }
            item { Heading(t("Subtitles")) }
            item { Option(t("Off"), curSub == null, first = true) { onPick(choice.copy(subtitle = -1)) } }
            items(subs) { s -> Option(streamLabel(s), s.id == curSub) { onPick(choice.copy(subtitle = s.id)) } }
            item { Option(t("Find subtitles…"), false, onClick = onFind) }
            // Speed and timing are each viewer's own, so not while watching together.
            if (!together) {
                item { Heading(t("Speed")) }
                items(speeds) { s -> Option(speedLabel(s), s == speed) { onSpeed(s) } }
                item { Heading(t("Subtitle timing")) }
                item { Timing(t("Subtitle timing"), subOffset) { onTiming(it, audioOffset) } }
                if (file == null || streams.any { it.kind == MediaStream.Kind.VIDEO }) {
                    item { Heading(t("Audio timing")) }
                    item { Timing(t("Audio timing"), audioOffset) { onTiming(subOffset, it) } }
                }
            }
            item { Heading(t("Quality")) }
            items(qualities) { (label, kbps) -> Option(t(label), choice.maxKbps == kbps) { onPick(choice.copy(maxKbps = kbps)) } }
            session?.let { s ->
                item {
                    Text(
                        listOfNotNull(when (s.decision.method) {
                            PlaybackDecision.Method.DIRECT_PLAY -> t("Direct play")
                            PlaybackDecision.Method.DIRECT_STREAM -> t("Direct stream")
                            PlaybackDecision.Method.TRANSCODE -> t("Transcode")
                        }, s.limitReason).joinToString(" · "),
                        Modifier.padding(16.dp), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
            item { TextButton(onClose, Modifier.padding(horizontal = 8.dp).focusRing()) { Text(t("Close")) } }
        }
    }
}

/** Back closes a panel over the player: as a key (TV, where Compose would otherwise only move the focus out) and as a gesture. */
@Composable
internal fun Modifier.closeOnBack(onClose: () -> Unit): Modifier {
    androidx.activity.compose.BackHandler(onBack = onClose)
    return onPreviewKeyEvent { e ->
        if (e.nativeKeyEvent.keyCode != android.view.KeyEvent.KEYCODE_BACK) return@onPreviewKeyEvent false
        if (e.type == KeyEventType.KeyUp) onClose()
        true
    }
}

/** A timing offset: earlier and later by 100 ms, the value, and Reset. Positive = later. */
@Composable
private fun Timing(label: String, ms: Int, onChange: (Int) -> Unit) {
    fun set(v: Int) = onChange(v.coerceIn(-maxOffset, maxOffset))
    Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        IconButton({ set(ms - offsetStep) }, Modifier.focusRing()) { Icon(Icons.Filled.Remove, t("{label} earlier", "label" to label)) }
        Text(if (ms == 0) "0 ms" else String.format(appLocale(), "%+d ms", ms), Modifier.weight(1f).semantics { contentDescription = t("{label} value", "label" to label) },
            textAlign = androidx.compose.ui.text.style.TextAlign.Center, fontWeight = FontWeight.SemiBold)
        IconButton({ set(ms + offsetStep) }, Modifier.focusRing()) { Icon(Icons.Filled.Add, t("{label} later", "label" to label)) }
        TextButton({ set(0) }, Modifier.focusRing(), enabled = ms != 0) { Text(t("Reset")) }
    }
}

@Composable
internal fun Heading(text: String) = Text(text.uppercase(appLocale()), Modifier.padding(start = 16.dp, top = 16.dp, bottom = 4.dp), style = MaterialTheme.typography.labelMedium, color = Gold)

@Composable
internal fun Option(label: String, selected: Boolean, first: Boolean = false, onClick: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().initialFocus(first).focusCard(onClick).semantics { this.selected = selected }.padding(horizontal = 16.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(label, Modifier.weight(1f), fontWeight = if (selected) FontWeight.Bold else FontWeight.Normal)
        if (selected) Icon(Icons.Filled.Check, null, tint = Gold)
    }
}

/** A switch row (the whole row toggles it, for the D-pad), with help under the label. */
@Composable
private fun ToggleOption(label: String, help: String, on: Boolean, onToggle: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().focusCard(onToggle).semantics(mergeDescendants = true) {
            contentDescription = label
            stateDescription = if (on) t("On") else t("Off")
        }.padding(horizontal = 16.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f).padding(end = 12.dp)) {
            Text(label)
            Text(help, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        androidx.compose.material3.Switch(on, null, colors = androidx.compose.material3.SwitchDefaults.colors(checkedTrackColor = Gold))
    }
}

/** A version's name, or what it is when it has none ("4K · HEVC · HDR10"). */
private fun versionLabel(v: app.marquee.api.models.MediaVersion): String {
    if (v.label.isNotBlank()) return v.label
    val f = v.files.firstOrNull() ?: return t("Version {number}", "number" to v.id.toString())
    val res = f.height?.let { h -> when { h >= 2000 -> "4K"; h >= 1000 -> "1080p"; h >= 700 -> "720p"; else -> "${h}p" } }
    return listOfNotNull(res, f.videoCodec?.uppercase(), f.hdrFormat?.value?.uppercase()).joinToString(" · ").ifBlank { t("Version {number}", "number" to v.id.toString()) }
}

private fun streamLabel(s: MediaStream): String {
    val lang = s.language?.let { languageName(it) }
    val bits = listOfNotNull(
        lang, s.title?.takeIf { it.isNotBlank() && it != lang },
        s.codec.uppercase().takeIf { s.kind == MediaStream.Kind.AUDIO }, s.channelLayout ?: s.channels?.let { "${it}ch" },
        t("Forced").takeIf { s.forced }, t("SDH").takeIf { s.hearingImpaired },
    )
    return bits.joinToString(" · ").ifBlank { t("Track {number}", "number" to s.id.toString()) }
}

/** Find subtitles on OpenSubtitles (PLAY-7): hash matches first; picking one downloads it. */
@Composable
private fun FindSubtitles(itemId: Long, bazarr: Boolean, onClose: () -> Unit, onQueued: () -> Unit, onDownloaded: (Long) -> Unit) {
    val marquee = LocalMarquee.current
    val scope = rememberCoroutineScope()
    // The app's language, as OpenSubtitles writes it.
    val lang = remember { when (val l = app.marquee.i18n.I18n.language) { "pt-BR" -> "pt-br"; "fil" -> "tl"; else -> l } }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    val results by androidx.compose.runtime.produceState<List<app.marquee.api.models.SubtitleResult>?>(null) {
        value = withContext(Dispatchers.IO) {
            runCatching { marquee.playback.searchSubtitles(itemId, if (lang == "en") "en" else "$lang,en") }.onFailure { error = serverMessage(it) }.getOrDefault(emptyList())
        }
    }
    Box(Modifier.fillMaxSize().closeOnBack(onClose).background(Color.Black.copy(alpha = 0.6f)).focusProperties { canFocus = false }
        .clickable(remember { MutableInteractionSource() }, null, onClick = onClose)) {
        LazyColumn(
            Modifier.align(Alignment.CenterEnd).width(380.dp).fillMaxSize().background(MaterialTheme.colorScheme.surface).padding(vertical = 16.dp)
                .semantics { contentDescription = t("Find subtitles panel") }
                .focusProperties { canFocus = false }.clickable(remember { MutableInteractionSource() }, null) {},
        ) {
            item { Text(t("Find subtitles"), Modifier.padding(16.dp), style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold) }
            // Bazarr first, when it manages this title (META-12).
            if (bazarr) item { BazarrSection(itemId, Modifier.padding(horizontal = 16.dp), onQueued = onQueued, heading = { Heading(it) }) }
            if (bazarr) item { Heading("OpenSubtitles") }
            error?.let { e -> item { Text(e, Modifier.padding(horizontal = 16.dp), color = MaterialTheme.colorScheme.error) } }
            val list = results
            if (list == null) item { CircularProgressIndicator(Modifier.padding(16.dp)) }
            else if (list.isEmpty() && error == null) item { Text(t("Nothing found."), Modifier.padding(16.dp), color = MaterialTheme.colorScheme.onSurfaceVariant) }
            else items(list) { r ->
                Column(Modifier.fillMaxWidth().focusCard({
                    if (busy) return@focusCard
                    busy = true
                    scope.launch {
                        withContext(Dispatchers.IO) {
                            runCatching { marquee.playback.downloadSubtitle(itemId, app.marquee.api.models.DownloadSubtitleRequest(r.fileId, r.language, r.release, r.hearingImpaired)).streamId }
                        }.onSuccess(onDownloaded).onFailure { error = serverMessage(it); busy = false }
                    }
                }).padding(horizontal = 16.dp, vertical = 10.dp)) {
                    Text(r.release, maxLines = 2, fontWeight = if (r.hashMatch) FontWeight.Bold else FontWeight.Normal)
                    Text(listOfNotNull(r.language.uppercase(), t("Exact match").takeIf { r.hashMatch }, t("SDH").takeIf { r.hearingImpaired },
                        t("Machine translated").takeIf { r.aiTranslated }, tn("{count} download", "{count} downloads", r.downloads)).joinToString(" · "),
                        style = MaterialTheme.typography.bodySmall, color = if (r.hashMatch) Gold else MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
            item { TextButton(onClose, Modifier.padding(horizontal = 8.dp).focusRing()) { Text(t("Close")) } }
        }
    }
}

/** Shown over the video while it plays on a Cast device: what's casting and its controls. */
@Composable
private fun CastingPanel(device: String, title: String, error: String?, onClose: () -> Unit) {
    val cast = LocalMarquee.current.cast
    val playing by cast.playing.collectAsState()
    val pos by cast.position.collectAsState()
    var drag by remember { mutableStateOf<Float?>(null) }
    Box(Modifier.fillMaxSize().background(Color.Black).clickable(remember { MutableInteractionSource() }, indication = null) {}) {
        Row(Modifier.align(Alignment.TopStart).fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
            IconButton(onClose, Modifier.focusRing()) { Icon(Icons.AutoMirrored.Filled.ArrowBack, t("Close player"), tint = Color.White) }
            Spacer(Modifier.weight(1f))
            CastButton()
        }
        Column(Modifier.align(Alignment.Center).fillMaxWidth().padding(horizontal = 48.dp), horizontalAlignment = Alignment.CenterHorizontally) {
            Icon(Icons.Filled.CastConnected, null, Modifier.size(48.dp), tint = Gold)
            Text(t("Playing on {device}", "device" to device), Modifier.padding(top = 12.dp), color = Color.White.copy(alpha = 0.75f))
            Text(title, Modifier.padding(top = 4.dp), color = Color.White, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold,
                maxLines = 2, overflow = TextOverflow.Ellipsis)
            error?.let { Text(t("Couldn't play it there: {error}", "error" to it), Modifier.padding(top = 12.dp), color = MaterialTheme.colorScheme.error) }
            val (p, d) = pos
            if (d > 0) {
                Slider(drag ?: (p.toFloat() / d), { drag = it }, Modifier.padding(top = 24.dp).fillMaxWidth(),
                    onValueChangeFinished = { drag?.let { cast.seek((it * d).toLong()) }; drag = null })
                Row(Modifier.fillMaxWidth()) {
                    Text(formatTime(p), color = Color.White.copy(alpha = 0.75f), style = MaterialTheme.typography.labelMedium)
                    Spacer(Modifier.weight(1f))
                    Text(formatTime(d), color = Color.White.copy(alpha = 0.75f), style = MaterialTheme.typography.labelMedium)
                }
            }
            Row(Modifier.padding(top = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                IconButton({ cast.seek((p - 10_000).coerceAtLeast(0)) }, Modifier.focusRing().size(56.dp)) { Icon(Icons.Filled.Replay10, t("Back 10 seconds"), Modifier.size(36.dp), tint = Color.White) }
                IconButton({ cast.toggle() }, Modifier.focusRing().size(76.dp)) {
                    Icon(if (playing) Icons.Filled.Pause else Icons.Filled.PlayArrow, if (playing) t("Pause") else t("Play"), Modifier.size(56.dp), tint = Color.White)
                }
                IconButton({ cast.seek(p + 30_000) }, Modifier.focusRing().size(56.dp)) { Icon(Icons.Filled.Forward30, t("Forward 30 seconds"), Modifier.size(36.dp), tint = Color.White) }
            }
        }
    }
}

/**
 * An ExoPlayer for video: it takes audio focus (so music pauses) and pauses when headphones
 * are unplugged.
 */
@OptIn(UnstableApi::class)
internal fun videoPlayer(context: android.content.Context, seekIncrements: Boolean = false, audioFocus: Boolean = true): ExoPlayer =
    ExoPlayer.Builder(context)
        .apply { if (seekIncrements) setSeekBackIncrementMs(10_000).setSeekForwardIncrementMs(30_000) }
        .setAudioAttributes(videoAudio, audioFocus)
        .setHandleAudioBecomingNoisy(true)
        .build()

internal val videoAudio: AudioAttributes = AudioAttributes.Builder().setUsage(C.USAGE_MEDIA).setContentType(C.AUDIO_CONTENT_TYPE_MOVIE).build()

/**
 * Pauses [player] when the app goes to the background (Home, the screen turning off, another
 * app on top): a video doesn't carry on unseen with its sound and its stream. With [live] it
 * plays again from the live edge when the app comes back; other videos wait for Play.
 */
@Composable
internal fun PauseInBackground(player: Player, live: Boolean = false) {
    val owner = androidx.lifecycle.compose.LocalLifecycleOwner.current
    DisposableEffect(owner, player) {
        var resume = false
        val observer = androidx.lifecycle.LifecycleEventObserver { _, event ->
            when (event) {
                androidx.lifecycle.Lifecycle.Event.ON_STOP -> {
                    resume = live && player.playWhenReady
                    player.pause()
                }
                androidx.lifecycle.Lifecycle.Event.ON_START -> if (resume) {
                    resume = false
                    player.seekToDefaultPosition()
                    player.play()
                }
                else -> {}
            }
        }
        owner.lifecycle.addObserver(observer)
        onDispose { owner.lifecycle.removeObserver(observer) }
    }
}

/**
 * While a video screen is up: keeps the screen on and, on phones, goes full screen in
 * landscape; a Cast device connected meanwhile is for the video, not music. Counted on
 * Marquee, because when the next episode replaces a player the outgoing screen closes after
 * the new one opened, and mustn't undo it.
 */
@Composable
internal fun VideoWindow() {
    val marquee = LocalMarquee.current
    val context = LocalContext.current
    DisposableEffect(Unit) {
        val activity = context as? Activity
        val window = activity?.window
        val bars = window?.let { WindowCompat.getInsetsController(it, it.decorView) }
        marquee.videoScreens++
        marquee.cast.videoActive = true
        window?.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        // Phones: full screen in landscape, like any video app.
        if (!marquee.isTv) {
            activity?.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
            bars?.systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            bars?.hide(WindowInsetsCompat.Type.systemBars())
        }
        onDispose {
            marquee.videoScreens = (marquee.videoScreens - 1).coerceAtLeast(0)
            if (marquee.videoScreens > 0) return@onDispose
            marquee.cast.videoActive = false
            window?.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            if (!marquee.isTv) {
                activity?.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
                bars?.show(WindowInsetsCompat.Type.systemBars())
            }
        }
    }
}

/** The library's copy of a film or episode on demand couldn't be played: the stream on demand
 *  instead, in place of this player. */
private fun playOnDemand(nav: NavHostController, context: android.content.Context, route: String) {
    android.widget.Toast.makeText(context, t("The library's copy couldn't be played, so this plays on VOD."), android.widget.Toast.LENGTH_LONG).show()
    nav.popBackStack()
    nav.navigate(route)
}
