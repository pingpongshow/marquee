package app.marquee.music

import androidx.compose.foundation.border
import app.marquee.i18n.appLocale
import app.marquee.i18n.t
import app.marquee.i18n.tn
import app.marquee.ui.serverMessage

import androidx.compose.material.icons.automirrored.filled.PlaylistAdd

import app.marquee.ui.CastButton
import kotlinx.coroutines.launch
import app.marquee.ui.initialFocus
import app.marquee.ui.focusRing
import app.marquee.ui.LocalMarquee
import app.marquee.api.models.RadioRequest
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.material.icons.filled.Radio
import androidx.compose.material.icons.filled.Lyrics
import androidx.compose.material.icons.automirrored.filled.QueueMusic
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.layout.systemBarsPadding
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Repeat
import androidx.compose.material.icons.filled.RepeatOne
import androidx.compose.material.icons.filled.Shuffle
import androidx.compose.material.icons.filled.SkipNext
import androidx.compose.material.icons.filled.SkipPrevious
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Slider
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.media3.common.Player
import app.marquee.ui.Gold
import app.marquee.ui.LocalMusic
import app.marquee.ui.Surface2
import app.marquee.ui.focusCard
import app.marquee.ui.formatTime
import coil3.compose.AsyncImage

/**
 * The bar above the tabs while music plays: opens Now Playing, with the track's own buttons (which
 * don't) for adding it to a playlist, its heart and rating, play and next, and a ✕ that closes the player. Narrow phones
 * shorten the title rather than the buttons.
 */
@Composable
fun MiniPlayer(onOpen: () -> Unit) {
    val music = LocalMusic.current
    val marquee = LocalMarquee.current
    val now by music.now.collectAsState()
    val playing by music.playing.collectAsState()
    val offline by marquee.offline.collectAsState()
    val rating by music.rating.collectAsState()
    val favorite by music.favorite.collectAsState()
    val disliked by music.disliked.collectAsState()
    val marks by marquee.dislikes.marks.collectAsState()
    val (pos, dur) = music.position.collectAsState().value
    var adding by remember { mutableStateOf(false) }
    val n = now ?: return
    Surface(color = MaterialTheme.colorScheme.surface) {
        Column {
            LinearProgressIndicator(progress = { if (dur > 0) pos.toFloat() / dur else 0f }, modifier = Modifier.fillMaxWidth().height(2.dp), color = Gold, trackColor = Surface2)
            Row(Modifier.fillMaxWidth().clickable(onClick = onOpen).semantics { contentDescription = t("Open Now Playing") }.padding(start = 12.dp, end = 4.dp, top = 8.dp, bottom = 8.dp),
                verticalAlignment = Alignment.CenterVertically) {
                AsyncImage(n.artwork, null, contentScale = ContentScale.Crop, modifier = Modifier.size(44.dp).clip(RoundedCornerShape(6.dp)).background(Surface2))
                Column(Modifier.weight(1f).padding(horizontal = 10.dp)) {
                    Text(n.title, maxLines = 1, overflow = TextOverflow.Ellipsis, fontWeight = FontWeight.SemiBold)
                    Text(n.artist, maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                // Adding needs the server; the heart and rating are queued while offline.
                if (!offline) IconButton({ adding = true }, Modifier.size(36.dp)) { Icon(Icons.Filled.Add, t("Add to playlist"), Modifier.size(22.dp)) }
                app.marquee.ui.FavoriteButton(n.id, n.title, favorite ?: n.favorite, small = true)
                // Its own for each track: a popover left open closes when the song changes, and what it picks is for this song.
                key(n.id) {
                    RatingPopover(marks.rating(n.id, rating), n.title, { music.rate(n.id, it) }, compact = true, disliked = marks.disliked(n.id, disliked ?: n.disliked),
                        onDislike = { on -> music.setDisliked(n.id, n.title, on) })
                }
                IconButton(onClick = music::toggle, Modifier.size(40.dp)) { Icon(if (playing) Icons.Filled.Pause else Icons.Filled.PlayArrow, if (playing) t("Pause") else t("Play")) }
                IconButton(onClick = music::next, Modifier.size(40.dp)) { Icon(Icons.Filled.SkipNext, t("Next track")) }
                // Stops the music and takes the bar away until something is played again.
                IconButton(onClick = music::close, Modifier.size(36.dp)) { Icon(Icons.Filled.Close, t("Close player"), Modifier.size(20.dp)) }
            }
        }
    }
    if (adding) app.marquee.ui.AddToPlaylistDialog(n.id) { adding = false }
}

/** Full-screen Now Playing: artwork or lyrics or the queue, rating, radio, sleep timer and DJ. */
@OptIn(androidx.compose.foundation.layout.ExperimentalLayoutApi::class)
@Composable
fun NowPlayingScreen(onClose: () -> Unit, onOpenPlaylist: ((Long) -> Unit)? = null) {
    val music = LocalMusic.current
    val marquee = LocalMarquee.current
    val now by music.now.collectAsState()
    val source by music.source.collectAsState()
    val castDevice by marquee.cast.device.collectAsState()
    val offline by marquee.offline.collectAsState()
    var panel by remember { mutableStateOf(Panel.Art) }
    var adding by remember { mutableStateOf(false) }
    var radioError by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    val n = now
    // Save as playlist: the whole queue (played and upcoming), named after the station or mix.
    var saving by remember { mutableStateOf(false) }
    val snackbar = remember { androidx.compose.material3.SnackbarHostState() }
    fun saveQueue() { if (music.queue.value.isNotEmpty()) saving = true }
    fun startRadio() {
        val id = n?.id ?: return
        scope.launch {
            radioError = runCatching { music.startRadio(RadioRequest(RadioRequest.Seed.ITEM, itemId = id)) }.exceptionOrNull()?.let { serverMessage(it) }
        }
    }

    // A row of same-size icon buttons (close on the left, the rest on the right), then the
    // title centred on its own line, so the buttons never crowd or cover it.
    val header: @Composable () -> Unit = {
        Row(Modifier.fillMaxWidth().semantics { contentDescription = t("Now Playing header") }, verticalAlignment = Alignment.CenterVertically) {
            IconButton(onClick = onClose, modifier = Modifier.focusRing()) { Icon(Icons.Filled.KeyboardArrowDown, t("Close Now Playing")) }
            Spacer(Modifier.weight(1f))
            // Casting and lyrics need the server.
            if (!offline) CastButton(MaterialTheme.colorScheme.onSurface)
            if (!offline) PanelButton(Icons.Filled.Lyrics, t("Lyrics"), panel == Panel.Lyrics) { panel = if (panel == Panel.Lyrics) Panel.Art else Panel.Lyrics }
            PanelButton(Icons.AutoMirrored.Filled.QueueMusic, t("Up Next"), panel == Panel.Queue) { panel = if (panel == Panel.Queue) Panel.Art else Panel.Queue }
        }
        Column(Modifier.fillMaxWidth().padding(horizontal = 8.dp).semantics(mergeDescendants = true) {}, horizontalAlignment = Alignment.CenterHorizontally) {
            Text((if (source == null) t("Now Playing") else t("Playing from")).uppercase(appLocale()), style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            source?.let { Text(it, style = MaterialTheme.typography.labelLarge, maxLines = 1, overflow = TextOverflow.Ellipsis) }
            castDevice?.let { Text(t("Playing on {device}", "device" to it), style = MaterialTheme.typography.labelMedium, color = Gold, maxLines = 1) }
        }
    }
    val panelContent: @Composable (Modifier) -> Unit = { m ->
        when {
            n == null -> Box(m, contentAlignment = Alignment.Center) { Text(t("Nothing playing"), color = MaterialTheme.colorScheme.onSurfaceVariant) }
            panel == Panel.Lyrics && !offline -> LyricsPanel(n.id, music.position.collectAsState().value.first, music::seek, m)
            panel == Panel.Queue -> QueueList(m, ::saveQueue)
            else -> Box(m, contentAlignment = Alignment.Center) {
                AsyncImage(n.artwork, null, contentScale = ContentScale.Crop,
                    modifier = Modifier.widthIn(max = 420.dp).fillMaxWidth().aspectRatio(1f).clip(RoundedCornerShape(12.dp)).background(Surface2))
            }
        }
    }
    val details: @Composable () -> Unit = {
        if (n != null) Column(horizontalAlignment = Alignment.CenterHorizontally, modifier = Modifier.fillMaxWidth()) {
            n.dj?.let { Text(t(it).uppercase(appLocale()), style = MaterialTheme.typography.labelSmall, color = Gold) }
            Text(n.title, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(listOf(n.artist, n.album).filter { it.isNotBlank() }.joinToString(" · "), color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1)
            QualityBadge(n)
            Transport()
            // Wraps onto a second line on narrow phones.
            androidx.compose.foundation.layout.FlowRow(horizontalArrangement = Arrangement.spacedBy(4.dp, Alignment.CenterHorizontally)) {
                val marks by marquee.dislikes.marks.collectAsState()
                val shownRating = marks.rating(n.id, music.rating.collectAsState().value)
                val dislikedOnServer = music.disliked.collectAsState().value ?: n.disliked
                val disliked = marks.disliked(n.id, dislikedOnServer)
                val starSize = if (marquee.isTv) 22 else 24
                // A thumbs down where the stars would be, taking their room so the buttons beside them stay put.
                Box(Modifier.height(48.dp).then(if (disliked) Modifier.width(((starSize + 14) * 5).dp) else Modifier), contentAlignment = Alignment.Center) {
                    if (disliked) key(n.id) {
                        RatingPopover(shownRating, n.title, { music.rate(n.id, it) }, disliked = true,
                            onDislike = { on -> music.setDisliked(n.id, n.title, on) })
                    } else RatingStars(shownRating, { music.rate(n.id, it) }, size = starSize)
                }
                // The heart (USER-12), from the track's current state.
                app.marquee.ui.FavoriteButton(n.id, n.title, music.favorite.collectAsState().value ?: n.favorite,
                    Modifier.testTag("now-playing-favorite"))
                // Thumbs up and down (USER-21): liked steers radios and mixes; disliked keeps it out of them.
                app.marquee.ui.LikeButton(n.id, n.title, music.liked.collectAsState().value, Modifier.testTag("now-playing-like"))
                app.marquee.ui.DislikeButton(n.id, n.title, dislikedOnServer, Modifier.testTag("now-playing-dislike"))
                // What needs the server goes while offline; the rating and heart above are queued.
                if (!offline) {
                    IconButton({ adding = true }, Modifier.focusRing()) { Icon(Icons.Filled.Add, t("Add to playlist"), tint = MaterialTheme.colorScheme.onSurfaceVariant) }
                    IconButton(::startRadio, Modifier.focusRing()) { Icon(Icons.Filled.Radio, t("Start Radio"), tint = MaterialTheme.colorScheme.onSurfaceVariant) }
                    IconButton(::saveQueue, Modifier.focusRing()) {
                        Icon(Icons.AutoMirrored.Filled.PlaylistAdd, t("Save as playlist"), tint = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
                // TV has no bar to close: stopping the music and emptying the queue is here.
                if (marquee.isTv) IconButton({ music.close(); onClose() }, Modifier.focusRing()) {
                    Icon(Icons.Filled.Close, t("Close player"), tint = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                SleepButton()
                if (!offline) DJButton()
                CrossfadeButton()
            }
            radioError?.let { Text(it, color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall) }
        }
    }

    Box(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background)) {
        if (marquee.isTv) {
            // TV: artwork, lyrics or the queue on the left, details and controls on the right.
            Column(Modifier.fillMaxSize().padding(horizontal = 48.dp, vertical = 24.dp)) {
                header()
                Row(Modifier.fillMaxSize().padding(top = 12.dp), horizontalArrangement = Arrangement.spacedBy(48.dp), verticalAlignment = Alignment.CenterVertically) {
                    panelContent(Modifier.weight(1f).fillMaxHeight())
                    Box(Modifier.weight(1f), contentAlignment = Alignment.Center) { details() }
                }
            }
        } else {
            Column(Modifier.fillMaxSize().systemBarsPadding().padding(horizontal = 24.dp, vertical = 12.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                header()
                panelContent(Modifier.weight(1f).fillMaxWidth().padding(vertical = 16.dp))
                details()
            }
        }
        androidx.compose.material3.SnackbarHost(snackbar, Modifier.align(Alignment.BottomCenter).padding(bottom = 24.dp))
    }
    if (adding && n != null) app.marquee.ui.AddToPlaylistDialog(n.id) { adding = false }
    if (saving) SaveAsPlaylistDialog(defaultPlaylistTitle(source), music.queue.value.map { it.id }) { pl ->
        saving = false
        if (pl != null) scope.launch {
            val r = snackbar.showSnackbar(t("Saved “{title}”", "title" to pl.title), actionLabel = if (onOpenPlaylist != null) t("Open") else null,
                duration = androidx.compose.material3.SnackbarDuration.Long)
            if (r == androidx.compose.material3.SnackbarResult.ActionPerformed) onOpenPlaylist?.invoke(pl.id)
        }
    }
}

private enum class Panel { Art, Lyrics, Queue }

@Composable
private fun PanelButton(icon: androidx.compose.ui.graphics.vector.ImageVector, label: String, on: Boolean, onClick: () -> Unit) {
    IconButton(onClick = onClick, modifier = Modifier.focusRing()) { Icon(icon, label, tint = if (on) Gold else MaterialTheme.colorScheme.onSurface) }
}

/** Scrubber, times and the play controls. */
@Composable
private fun Transport() {
    val music = LocalMusic.current
    val playing by music.playing.collectAsState()
    val (pos, dur) = music.position.collectAsState().value
    val shuffle by music.shuffle.collectAsState()
    val repeat by music.repeat.collectAsState()
    var scrub by remember { mutableStateOf<Float?>(null) }
    Slider(
        value = scrub ?: if (dur > 0) pos.toFloat() / dur else 0f,
        onValueChange = { scrub = it },
        onValueChangeFinished = { scrub?.let { music.seek((it * dur).toLong()) }; scrub = null },
        modifier = Modifier.widthIn(max = 480.dp).padding(top = 8.dp).semantics { contentDescription = t("Position") },
    )
    Row(Modifier.widthIn(max = 480.dp).fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
        Text(formatTime(pos), style = MaterialTheme.typography.labelSmall)
        Text("-" + formatTime((dur - pos).coerceAtLeast(0)), style = MaterialTheme.typography.labelSmall)
    }
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(16.dp), modifier = Modifier.padding(vertical = 4.dp)) {
        IconButton(onClick = music::toggleShuffle, modifier = Modifier.focusRing()) { Icon(Icons.Filled.Shuffle, t("Shuffle"), tint = if (shuffle) Gold else MaterialTheme.colorScheme.onSurfaceVariant) }
        IconButton(onClick = music::previous, modifier = Modifier.focusRing()) { Icon(Icons.Filled.SkipPrevious, t("Previous track"), Modifier.size(36.dp)) }
        IconButton(onClick = music::toggle, modifier = Modifier.focusRing().size(68.dp).clip(RoundedCornerShape(34.dp)).background(Gold).initialFocus(LocalMarquee.current.isTv)) {
            Icon(if (playing) Icons.Filled.Pause else Icons.Filled.PlayArrow, if (playing) t("Pause") else t("Play"), Modifier.size(38.dp), tint = MaterialTheme.colorScheme.onPrimary)
        }
        IconButton(onClick = music::next, modifier = Modifier.focusRing()) { Icon(Icons.Filled.SkipNext, t("Next track"), Modifier.size(36.dp)) }
        IconButton(onClick = music::cycleRepeat, modifier = Modifier.focusRing()) {
            Icon(if (repeat == Player.REPEAT_MODE_ONE) Icons.Filled.RepeatOne else Icons.Filled.Repeat, t("Repeat"),
                tint = if (repeat == Player.REPEAT_MODE_OFF) MaterialTheme.colorScheme.onSurfaceVariant else Gold)
        }
    }
}

/** Up Next: tap to jump, with the DJ's picks marked and each track's heart. While offline, only what's downloaded. */
@Composable
private fun QueueList(modifier: Modifier, onSave: () -> Unit) {
    val music = LocalMusic.current
    val queue by music.queue.collectAsState()
    val index by music.index.collectAsState()
    val offline by LocalMarquee.current.offline.collectAsState()
    val downloads = app.marquee.ui.LocalDownloads.current
    val entries by downloads.entries.collectAsState()
    val state = rememberLazyListState()
    LaunchedEffect(Unit) { state.scrollToItem(index.coerceAtLeast(0) + 1) } // past the header
    LazyColumn(modifier, state = state) {
        item {
            Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(tn("{count} track", "{count} tracks", queue.size), Modifier.weight(1f), style = MaterialTheme.typography.labelMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant)
                if (!offline) androidx.compose.material3.TextButton(onSave, Modifier.focusRing()) {
                    Icon(Icons.AutoMirrored.Filled.PlaylistAdd, null)
                    Text(t("Save as playlist"), Modifier.padding(start = 6.dp))
                }
            }
        }
        itemsIndexed(queue) { i, q ->
            if (offline && i != index && entries[q.id]?.state != app.marquee.core.Downloads.State.Done) return@itemsIndexed
            Row(Modifier.fillMaxWidth().focusCard({ music.jump(i) }).padding(vertical = 10.dp, horizontal = 8.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                AsyncImage(q.artwork, null, contentScale = ContentScale.Crop, modifier = Modifier.size(40.dp).clip(RoundedCornerShape(4.dp)).background(Surface2))
                Column(Modifier.weight(1f)) {
                    Text(q.title, color = if (i == index) Gold else MaterialTheme.colorScheme.onSurface, maxLines = 1, overflow = TextOverflow.Ellipsis,
                        fontWeight = if (i == index) FontWeight.Bold else FontWeight.Normal)
                    Text(listOfNotNull(q.artist.ifBlank { null }, q.dj?.let { t(it) }).joinToString(" · "), style = MaterialTheme.typography.bodySmall,
                        color = if (q.dj != null) Gold else MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1)
                }
                app.marquee.ui.FavoriteButton(q.id, q.title, if (i == index) music.favorite.collectAsState().value ?: q.favorite else q.favorite, small = true)
            }
        }
    }
}

/** Show audio quality (MUSIC-23): the track's format, a Hi-Res tag, and what's streamed when it isn't the original. */
@Composable
private fun QualityBadge(n: MusicController.Now) {
    val music = LocalMusic.current
    val on by music.showQuality.collectAsState()
    val f = n.audio
    if (!on || f == null) return
    val streamed by MusicService.streamed.collectAsState()
    val text = AudioQuality.label(f) + (streamed[n.id]?.let { " → $it" } ?: "")
    Row(Modifier.padding(top = 4.dp).semantics(mergeDescendants = true) { contentDescription = if (AudioQuality.isHiRes(f)) t("Audio quality: {quality}, Hi-Res", "quality" to text) else t("Audio quality: {quality}", "quality" to text) },
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        if (AudioQuality.isHiRes(f)) Text(t("Hi-Res"), Modifier.clip(RoundedCornerShape(4.dp)).background(Gold).padding(horizontal = 5.dp, vertical = 1.dp),
            style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onPrimary, fontWeight = FontWeight.Bold, maxLines = 1)
        Text(text, Modifier.clip(RoundedCornerShape(4.dp)).border(1.dp, MaterialTheme.colorScheme.outline, RoundedCornerShape(4.dp)).padding(horizontal = 6.dp, vertical = 1.dp),
            style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}
