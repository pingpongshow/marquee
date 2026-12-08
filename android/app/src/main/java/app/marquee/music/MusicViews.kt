package app.marquee.music

import androidx.compose.ui.text.style.TextOverflow
import app.marquee.i18n.t
import app.marquee.i18n.tk
import app.marquee.i18n.tn
import app.marquee.ui.serverMessage

import androidx.compose.material3.TextButton

import androidx.compose.material3.OutlinedButton

import androidx.compose.material.icons.automirrored.filled.PlaylistAdd

import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.Key
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.focusable
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.RecordVoiceOver
import androidx.compose.material.icons.filled.AutoAwesome
import androidx.compose.material.icons.filled.Bedtime
import androidx.compose.material.icons.filled.Favorite
import androidx.compose.material.icons.filled.Headphones
import androidx.compose.material.icons.filled.MusicNote
import androidx.compose.material.icons.filled.Radio
import androidx.compose.material.icons.filled.Star
import androidx.compose.material.icons.filled.SwapHoriz
import androidx.compose.material.icons.filled.ThumbDown
import androidx.compose.material.icons.filled.ThumbDownOffAlt
import androidx.compose.material.icons.filled.Tune
import androidx.compose.material.icons.filled.StarBorder
import androidx.compose.material.icons.automirrored.filled.StarHalf
import androidx.compose.material.icons.filled.Waves
import androidx.compose.material3.AssistChip
import androidx.compose.material3.AssistChipDefaults
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.dp
import app.marquee.api.infrastructure.ClientException
import app.marquee.api.models.ItemType
import app.marquee.api.models.Lyrics
import app.marquee.api.models.MusicMuseRequest
import app.marquee.api.models.MusicStatus
import app.marquee.api.models.RadioRequest
import app.marquee.api.models.Station
import app.marquee.ui.Gold
import app.marquee.ui.LocalMarquee
import app.marquee.ui.LocalMusic
import app.marquee.ui.focusRing
import app.marquee.ui.initialFocus
import app.marquee.ui.sidePadding
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** The moods offered as stations (same as the web and Apple apps). */
val musicMoods = listOf(tk("Chill"), tk("Energetic"), tk("Focus"), tk("Melancholy"), tk("Party"), tk("Romantic"), tk("Dreamy"), tk("Aggressive"))

/** Example Muse prompts. */
val museSuggestions = listOf(tk("Rainy Sunday jazz"), tk("Late-night drive synthwave"), tk("Upbeat 80s pop for cleaning the house"), tk("Acoustic songs for a quiet evening"))

/** What the music home and the Muse page need from the server: analysis status, mixes and the library's decades and styles. */
class MusicDiscoverData(val status: MusicStatus?, val mixes: List<Station>, val decades: List<String>, val styles: List<String> = emptyList()) {
    /**
     * Soundprint is on and has analysed some music, so radios, Muse, moods and mixes work. On with
     * nothing analysed yet they could only fail (as on the Apple apps, they show once there is).
     */
    val enabled get() = status?.let { it.enabled && it.analyzed > 0 } == true
}

@Composable
fun rememberMusicDiscoverData(libraryId: Long): MusicDiscoverData? {
    val marquee = LocalMarquee.current
    // Kept while the page is on the back stack: the music home's rows are there at once on coming
    // back, so its list keeps its place instead of shifting as they load again.
    val data by app.marquee.ui.cachedLoad<MusicDiscoverData>("music-discover-$libraryId", libraryId) {
        withContext(Dispatchers.IO) {
            val st = runCatching { marquee.music.musicStatus() }.getOrNull()
            if (st?.enabled != true) MusicDiscoverData(st, emptyList(), emptyList())
            else {
                val f = runCatching { marquee.items.libraryFilters(libraryId, ItemType.ALBUM) }.getOrNull()
                MusicDiscoverData(
                    st,
                    runCatching { marquee.music.musicMixes(libraryId) }.getOrDefault(emptyList()),
                    f?.decades?.map { it.value }?.take(6).orEmpty(),
                    f?.genres?.sortedByDescending { it.count }?.map { it.value }?.take(18).orEmpty(),
                )
            }
        }
    }
    return data
}

/** Muse and the stations (M6.5): the Muse page opened from the music home. */
@Composable
fun MusicDiscover(libraryId: Long, d: MusicDiscoverData, onOpenPlaylist: ((Long) -> Unit)? = null) {
    val marquee = LocalMarquee.current
    val museOn by marquee.muse.collectAsState()
    val music = LocalMusic.current
    val scope = rememberCoroutineScope()
    var prompt by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    // The last Muse mix started here, to save as a playlist; then the saved playlist.
    var mix by remember { mutableStateOf<Station?>(null) }
    var savingMix by remember { mutableStateOf(false) }
    var savedMix by remember { mutableStateOf<app.marquee.api.models.Playlist?>(null) }
    val st = d.status
    if (st == null || !d.enabled) {
        Text(when {
            st?.enabled == true && museOn -> t("Muse and stations start once Soundprint has analysed some of your music.")
            st?.enabled == true -> t("Stations start once Soundprint has analysed some of your music.")
            museOn -> t("Muse and stations need the Soundprint analysis service, which isn't turned on.")
            else -> t("Stations need the Soundprint analysis service, which isn't turned on.")
        }, color = MaterialTheme.colorScheme.onSurfaceVariant)
        return
    }

    fun run(work: suspend () -> Unit) {
        if (busy) return
        busy = true
        error = null
        scope.launch {
            runCatching { work() }.onFailure { error = serverMessage(it, t("Couldn't start that")) }
            busy = false
        }
    }
    fun muse(text: String) {
        val p = text.trim()
        if (p.length < 2) return
        run {
            val station = withContext(Dispatchers.IO) { marquee.music.musicMuse(MusicMuseRequest(p, 40, libraryId)) }
            if (station.items.isEmpty()) throw IllegalStateException(t("Muse found nothing for that."))
            music.playStation(station)
            mix = station
            savedMix = null
        }
    }
    fun radio(req: RadioRequest) = run { music.startRadio(req) }

    Column(Modifier.padding(bottom = 8.dp), verticalArrangement = Arrangement.spacedBy(20.dp)) {
        AnalysisNote(st)
        error?.let { Text(it, color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall) }

        if (museOn) Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Icon(Icons.Filled.AutoAwesome, null, tint = Gold)
                Text("Muse", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
            }
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                OutlinedTextField(
                    prompt, { prompt = it }, Modifier.weight(1f).initialFocus(marquee.isTv), singleLine = true,
                    placeholder = { Text(t("Describe what you want to hear…")) },
                    keyboardOptions = KeyboardOptions(imeAction = ImeAction.Go),
                    keyboardActions = KeyboardActions(onGo = { muse(prompt) }),
                )
                Button({ muse(prompt) }, Modifier.focusRing(), enabled = prompt.trim().length >= 2 && !busy) {
                    if (busy) CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp) else Text(t("Play"))
                }
            }
            ChipRow(museSuggestions.map { s -> Chip(t(s), null) { prompt = t(s); muse(t(s)) } })
            mix?.let { m ->
                val sv = savedMix
                if (sv == null) OutlinedButton({ savingMix = true }, Modifier.focusRing()) {
                    Icon(Icons.AutoMirrored.Filled.PlaylistAdd, null)
                    Text(t("Save “{title}” as playlist", "title" to m.title), Modifier.padding(start = 6.dp), maxLines = 1, overflow = TextOverflow.Ellipsis)
                } else TextButton({ onOpenPlaylist?.invoke(sv.id) }, Modifier.focusRing(), enabled = onOpenPlaylist != null) { Text(t("Saved · Open “{title}”", "title" to sv.title)) }
                if (savingMix) SaveAsPlaylistDialog(defaultPlaylistTitle(m.title), m.items.map { it.id }) { pl ->
                    savingMix = false
                    if (pl != null) savedMix = pl
                }
            }
        }

        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text(t("Stations"), style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
            ChipRow(
                listOf(
                    Chip(t("Library Radio"), Icons.Filled.Radio) { radio(RadioRequest(RadioRequest.Seed.LIBRARY, libraryId = libraryId)) },
                    Chip(t("Favourites Radio"), Icons.Filled.Favorite) { radio(RadioRequest(RadioRequest.Seed.FAVOURITES, libraryId = libraryId)) },
                ) + musicMoods.map { m -> Chip(t(m), Icons.Filled.Waves) { radio(RadioRequest(RadioRequest.Seed.MOOD, value = m.lowercase(), libraryId = libraryId)) } } +
                    d.decades.map { dec -> Chip(t("{decade}s", "decade" to dec), Icons.Filled.Radio) { radio(RadioRequest(RadioRequest.Seed.DECADE, value = dec, libraryId = libraryId)) } },
            )
        }
    }
}

/** How far Soundprint has got, while it's still listening (or that it isn't running). */
@Composable
fun AnalysisNote(st: MusicStatus) {
    val museOn by LocalMarquee.current.muse.collectAsState()
    if (st.analyzed < st.total) Text(
        if (st.available) t("Listening to your music: {done} of {total} tracks analysed. Radios and mixes improve as it goes.", "done" to st.analyzed, "total" to st.total)
        else if (museOn) t("The Soundprint analysis service isn't running, so radios and Muse are unavailable.")
        else t("The Soundprint analysis service isn't running, so radios are unavailable."),
        style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
    )
}

/** The daily mixes as one row; each plays its mix. */
@Composable
fun MixesRow(mixes: List<Station>, contentPadding: PaddingValues = PaddingValues(vertical = 6.dp)) {
    val music = LocalMusic.current
    LazyRow(horizontalArrangement = Arrangement.spacedBy(14.dp), contentPadding = contentPadding) {
        itemsIndexed(mixes) { i, m -> MixCard(m, i) { music.playStation(m) } }
    }
}

/** Moods and styles (MUSIC-18): each opens a page with its radio and music. */
@Composable
fun MoodStyleTiles(styles: List<String>, contentPadding: PaddingValues, onBrowse: (kind: String, name: String) -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(16.dp)) {
        TileRow(t("Moods"), musicMoods, contentPadding, { t(it) }, { t("{name} mood", "name" to t(it)) }) { onBrowse("mood", it) }
        if (styles.isNotEmpty()) TileRow(t("Styles"), styles, contentPadding, { it }, { t("{name} style", "name" to it) }) { onBrowse("style", it) }
    }
}

private class Chip(val label: String, val icon: ImageVector?, val focus: Boolean = false, val onClick: () -> Unit)

@Composable
private fun ChipRow(chips: List<Chip>) {
    LazyRow(horizontalArrangement = Arrangement.spacedBy(8.dp), contentPadding = PaddingValues(vertical = 4.dp)) {
        items(chips) { c ->
            AssistChip(
                onClick = c.onClick,
                label = { Text(c.label) },
                leadingIcon = c.icon?.let { { Icon(it, null, Modifier.size(AssistChipDefaults.IconSize)) } },
                modifier = Modifier.focusRing(RoundedCornerShape(8.dp)).initialFocus(c.focus),
            )
        }
    }
}

private val mixColors = listOf(Color(0xFF7C4DFF), Color(0xFF00897B), Color(0xFFE65100), Color(0xFF1E88E5), Color(0xFFC2185B), Color(0xFF558B2F))

/** A daily mix: a tinted square with its name; plays the mix. */
@Composable
private fun MixCard(station: Station, index: Int, onPlay: () -> Unit) {
    val tint = mixColors[index % mixColors.size]
    Column(Modifier.width(140.dp)) {
        Box(
            Modifier.fillMaxWidth().aspectRatio(1f).focusRing(RoundedCornerShape(10.dp)).clip(RoundedCornerShape(10.dp))
                .background(Brush.linearGradient(listOf(tint, tint.copy(alpha = 0.35f))))
                .semantics { contentDescription = t("Play {title}", "title" to station.title) }
                .clickable(onClick = onPlay),
            contentAlignment = Alignment.BottomStart,
        ) {
            // The Favourites Mix (your hearted songs) wears a heart.
            Icon(if (station.id == "favorites") Icons.Filled.Favorite else Icons.Filled.Headphones, null, Modifier.align(Alignment.TopEnd).padding(10.dp), tint = Color.White.copy(alpha = 0.8f))
            Text(station.title, Modifier.padding(10.dp), color = Color.White, fontWeight = FontWeight.Bold, maxLines = 2)
        }
        station.description?.let { Text(it, Modifier.padding(top = 6.dp), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 2) }
    }
}

/**
 * Star rating in half stars (MUSIC-11): the left half of a star gives a half star; choosing
 * the current value again clears it. With a D-pad, left/right on the stars move in halves.
 */
@Composable
fun RatingStars(rating: Double?, onRate: (Double?) -> Unit, size: Int = 26) {
    val stars = (rating ?: 0.0) / 2
    val state = if (rating == null) t("Not rated") else t("{stars} of 5 stars", "stars" to stars)
    fun pick(v: Double) = onRate(if (v == rating || v <= 0) null else v.coerceAtMost(10.0))
    Row(
        Modifier.semantics { contentDescription = t("Rating"); stateDescription = state }
            .focusRing(RoundedCornerShape(8.dp))
            .onPreviewKeyEvent { e ->
                if (e.type != KeyEventType.KeyDown) return@onPreviewKeyEvent false
                when (e.key) {
                    Key.DirectionRight -> { pick((rating ?: 0.0) + 1); true }
                    Key.DirectionLeft -> { if ((rating ?: 0.0) > 0) { pick((rating ?: 0.0) - 1); true } else false }
                    else -> false
                }
            }
            .focusable(),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        for (star in 1..5) {
            val icon = when {
                stars >= star -> Icons.Filled.Star
                stars >= star - 0.5 -> Icons.AutoMirrored.Filled.StarHalf
                else -> Icons.Filled.StarBorder
            }
            Box(Modifier.size((size + 14).dp), contentAlignment = Alignment.Center) {
                Icon(icon, null, Modifier.size(size.dp), tint = if (stars >= star - 0.5) Gold else MaterialTheme.colorScheme.onSurfaceVariant)
                Row(Modifier.matchParentSize()) {
                    Box(Modifier.weight(1f).fillMaxHeight().semantics { contentDescription = tn("{count} star", "{count} stars", star - 0.5) }.clickable { pick(star * 2.0 - 1) })
                    Box(Modifier.weight(1f).fillMaxHeight().semantics { contentDescription = tn("{count} star", "{count} stars", star) }.clickable { pick(star * 2.0) })
                }
            }
        }
    }
}

/**
 * A track row's rating you can change right in the row: the small stars when rated, or a faint
 * outline star when not. Tapping opens a small popover of half-star stars; choosing shows at once,
 * saves, and reverts if the server refuses (choosing the current value again clears it).
 */
@Composable
fun TrackRating(track: app.marquee.api.models.ItemSummary, modifier: Modifier = Modifier) {
    val marquee = LocalMarquee.current
    val context = androidx.compose.ui.platform.LocalContext.current
    val scope = rememberCoroutineScope()
    // A rating made offline and not yet sent shows over the list's older value (USER-18).
    var rating by remember(track.id, track.userRating) {
        // A queued clear (rating null) wins too, rather than falling back to the old rating.
        val queued = marquee.sync.queued(track.id, app.marquee.core.PendingChange.Kind.Rating)
        mutableStateOf(if (queued != null) queued.rating else track.userRating?.takeIf { it > 0 })
    }
    val music = LocalMusic.current
    val marks by marquee.dislikes.marks.collectAsState()
    fun rate(r: Double?) {
        val before = rating
        rating = r
        music.ratingChanged(track.id, r)
        val undo = marquee.dislikes.rated(track.id, r)
        scope.launch {
            val ok = marquee.sync.saveShowing(marquee.sync.rating(track.id, r), context)
            if (!ok) {
                undo()
                rating = before
                music.ratingChanged(track.id, before)
                android.widget.Toast.makeText(context, t("Couldn't save the rating"), android.widget.Toast.LENGTH_SHORT).show()
            }
        }
    }
    // A narrow phone's row gives the title the room the five small stars would take.
    val narrow = !marquee.isTv && androidx.compose.ui.platform.LocalConfiguration.current.screenWidthDp < 400
    RatingPopover(marks.rating(track.id, rating), track.title, ::rate, modifier, compact = narrow, disliked = marks.disliked(track.id, track.disliked),
        onDislike = { on -> music.setDisliked(track.id, track.title, on) })
}

/** The menu line for a song's thumbs down. */
fun dislikeLabel(disliked: Boolean) = if (disliked) t("Take back thumbs down") else t("Thumbs down")

/**
 * A rating that takes little room: the stars (or an empty star to rate), opening a small popover
 * of stars to choose from. [compact] shows one star and the number, for the now-playing bar.
 * A song with a thumbs down ([disliked]) shows that instead; [onDislike] offers giving it or
 * taking it back in the popover.
 */
@Composable
fun RatingPopover(rating: Double?, title: String, onRate: (Double?) -> Unit, modifier: Modifier = Modifier, compact: Boolean = false,
    disliked: Boolean = false, onDislike: ((Boolean) -> Unit)? = null) {
    var open by remember { mutableStateOf(false) }
    Box(modifier) {
        val r = rating?.takeIf { it > 0 }
        Box(
            Modifier.clip(RoundedCornerShape(6.dp)).focusRing(RoundedCornerShape(6.dp)).clickable { open = true }
                .semantics(mergeDescendants = true) {
                    contentDescription = when {
                        disliked -> t("Thumbs down on {title}", "title" to title)
                        r != null -> tn("Rated {count} star", "Rated {count} stars", r / 2)
                        else -> t("Rate {title}", "title" to title)
                    }
                    role = androidx.compose.ui.semantics.Role.Button
                }
                .padding(horizontal = 6.dp, vertical = 10.dp),
            contentAlignment = Alignment.Center,
        ) {
            when {
                disliked -> Icon(Icons.Filled.ThumbDown, null, Modifier.size(16.dp), tint = Gold)
                r != null && compact -> Row(verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.Filled.Star, null, Modifier.size(16.dp), tint = Gold)
                    Text(app.marquee.ui.starsLabel(r), Modifier.padding(start = 2.dp), style = MaterialTheme.typography.labelSmall, maxLines = 1, softWrap = false)
                }
                r != null -> app.marquee.ui.RatingBadge(r)
                else -> Icon(Icons.Filled.StarBorder, null, Modifier.size(16.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = if (compact) 1f else 0.45f))
            }
        }
        DropdownMenu(open, { open = false }) {
            Box(Modifier.padding(horizontal = 8.dp).semantics { contentDescription = t("Rate {title}", "title" to title) }) {
                RatingStars(r, { open = false; onRate(it) }, size = 24)
            }
            if (onDislike != null) DropdownMenuItem({ Text(dislikeLabel(disliked)) }, { open = false; onDislike(!disliked) },
                leadingIcon = { Icon(if (disliked) Icons.Filled.ThumbDown else Icons.Filled.ThumbDownOffAlt, null) })
        }
    }
}

/** The small note on a song's row: a radio seeded with that track (MUSIC-3). */
@Composable
fun TrackRadioButton(track: app.marquee.api.models.ItemSummary, modifier: Modifier = Modifier, tint: Color? = null) = TrackRadioButton(track.id, modifier, tint)

/** A radio needs the server, so the note goes while offline: a row using it for [app.marquee.ui.inRowFirst] must not then ask for its focus. */
@Composable
fun TrackRadioButton(trackId: Long, modifier: Modifier = Modifier, tint: Color? = null) {
    val marquee = LocalMarquee.current
    val music = LocalMusic.current
    val context = androidx.compose.ui.platform.LocalContext.current
    val scope = rememberCoroutineScope()
    val offline by marquee.offline.collectAsState()
    if (offline) return
    IconButton({
        scope.launch {
            runCatching { music.startRadio(RadioRequest(RadioRequest.Seed.ITEM, itemId = trackId)) }
                .onFailure { android.widget.Toast.makeText(context, serverMessage(it, t("Couldn't start a radio")), android.widget.Toast.LENGTH_LONG).show() }
        }
    }, modifier.focusRing().size(36.dp)) {
        Icon(Icons.Filled.MusicNote, t("Track Radio"), Modifier.size(18.dp), tint = tint ?: MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.6f))
    }
}

/** Lyrics for a track, following along when they're synced. */
@Composable
fun LyricsPanel(trackId: Long, positionMs: Long, onSeek: (Long) -> Unit, modifier: Modifier = Modifier) {
    val marquee = LocalMarquee.current
    val lyrics by produceState<Result<Lyrics?>?>(null, trackId) {
        value = withContext(Dispatchers.IO) {
            // 404: the track has no lyrics.
            runCatching<Lyrics?> { marquee.music.getLyrics(trackId) }.recoverCatching { e -> if ((e as? ClientException)?.statusCode == 404) null else throw e }
        }
    }
    val l = lyrics
    when {
        l == null -> Box(modifier, contentAlignment = Alignment.Center) { CircularProgressIndicator() }
        l.getOrNull() == null -> Box(modifier, contentAlignment = Alignment.Center) {
            Text(t("No lyrics for this track."), color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        else -> {
            val ly = l.getOrNull()!!
            val active = if (ly.synced) ly.lines.indexOfLast { it.timeMs != null && it.timeMs!! <= positionMs + 150 } else -1
            val state = rememberLazyListState()
            LaunchedEffect(active) { if (active >= 0) state.animateScrollToItem((active - 2).coerceAtLeast(0)) }
            LazyColumn(modifier, state = state, verticalArrangement = Arrangement.spacedBy(14.dp), contentPadding = PaddingValues(vertical = 24.dp)) {
                itemsIndexed(ly.lines) { i, line ->
                    val alpha by animateFloatAsState(if (!ly.synced || i == active) 1f else 0.45f, label = "lyric")
                    Text(
                        line.text.ifBlank { "♪" },
                        Modifier.fillMaxWidth().then(if (line.timeMs != null) Modifier.focusRing(RoundedCornerShape(6.dp)).clickable { onSeek(line.timeMs!!) } else Modifier),
                        style = if (ly.synced) MaterialTheme.typography.headlineSmall else MaterialTheme.typography.bodyLarge,
                        fontWeight = if (i == active) FontWeight.Bold else FontWeight.Medium,
                        color = Color.White.copy(alpha = alpha),
                    )
                }
            }
        }
    }
}

private val sleepMinutes = listOf(15, 30, 45, 60, 90)

/** Sleep timer and DJ choices for Now Playing. */
@Composable
fun SleepButton() {
    val music = LocalMusic.current
    val sleep by music.sleep.collectAsState()
    var open by remember { mutableStateOf(false) }
    Box {
        IconButton({ open = true }, Modifier.focusRing()) {
            Icon(Icons.Filled.Bedtime, if (sleep == null) t("Sleep timer") else t("Sleep timer on"), tint = if (sleep == null) MaterialTheme.colorScheme.onSurfaceVariant else Gold)
        }
        DropdownMenu(open, { open = false }) {
            sleepMinutes.forEach { m ->
                DropdownMenuItem({ Text(tn("{count} minute", "{count} minutes", m)) }, { music.setSleep(MusicController.Sleep.At(System.currentTimeMillis() + m * 60_000L)); open = false })
            }
            DropdownMenuItem({ Text(t("End of track")) }, { music.setSleep(MusicController.Sleep.EndOfTrack); open = false })
            if (sleep != null) DropdownMenuItem({ Text(t("Turn off"), color = MaterialTheme.colorScheme.error) }, { music.setSleep(null); open = false })
        }
    }
}

@Composable
fun DJButton() {
    val music = LocalMusic.current
    val dj by music.dj.collectAsState()
    var open by remember { mutableStateOf(false) }
    Box {
        IconButton({ open = true }, Modifier.focusRing()) {
            Icon(Icons.Filled.RecordVoiceOver, dj?.label?.let { t(it) } ?: t("DJ"), tint = if (dj == null) MaterialTheme.colorScheme.onSurfaceVariant else Gold)
        }
        DropdownMenu(open, { open = false }) {
            DropdownMenuItem({ Text(t("DJ off")) }, { music.setDJ(null); open = false })
            MusicController.DJ.entries.forEach { d ->
                DropdownMenuItem(
                    { Column { Text(t(d.label), fontWeight = if (d == dj) FontWeight.Bold else FontWeight.Normal); Text(t(d.blurb), style = MaterialTheme.typography.bodySmall) } },
                    { music.setDJ(d); open = false },
                )
            }
        }
    }
}

@Composable
private fun TileRow(title: String, names: List<String>, contentPadding: PaddingValues, show: (String) -> String, describe: (String) -> String, onOpen: (String) -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Text(title, Modifier.padding(start = contentPadding.calculateLeftPadding(androidx.compose.ui.unit.LayoutDirection.Ltr)),
            style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
        LazyRow(horizontalArrangement = Arrangement.spacedBy(10.dp), contentPadding = contentPadding) {
            items(names) { n ->
                val h = (n.fold(7) { a, c -> (a * 37 + c.code) % 360 }).toFloat()
                val tint = Color.hsv(h, 0.6f, 0.55f)
                Box(
                    Modifier.size(width = 130.dp, height = 72.dp).focusRing(RoundedCornerShape(10.dp)).clip(RoundedCornerShape(10.dp))
                        .background(Brush.linearGradient(listOf(tint, tint.copy(alpha = 0.4f)))).clickable { onOpen(n) }
                        .semantics { contentDescription = describe(n) }.padding(10.dp),
                    contentAlignment = Alignment.BottomStart,
                ) { Text(show(n), color = Color.White, fontWeight = FontWeight.SemiBold, maxLines = 2) }
            }
        }
    }
}

/** Crossfade: off, or 2–12 seconds (albums played in order stay gapless). */
@Composable
fun CrossfadeButton() {
    val music = LocalMusic.current
    val secs by music.crossfade.collectAsState()
    var open by remember { mutableStateOf(false) }
    Box {
        IconButton({ open = true }, Modifier.focusRing()) {
            Icon(Icons.Filled.SwapHoriz, if (secs == 0) t("Crossfade off") else tn("Crossfade {count} second", "Crossfade {count} seconds", secs), tint = if (secs == 0) MaterialTheme.colorScheme.onSurfaceVariant else Gold)
        }
        DropdownMenu(open, { open = false }) {
            listOf(0, 2, 4, 6, 8, 12).forEach { s ->
                DropdownMenuItem({ Text(if (s == 0) t("Crossfade off") else t("Crossfade {seconds} s", "seconds" to s), fontWeight = if (s == secs) FontWeight.Bold else FontWeight.Normal) },
                    { music.setCrossfade(s); open = false })
            }
        }
    }
}
