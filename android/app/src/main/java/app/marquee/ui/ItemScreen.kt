package app.marquee.ui

import app.marquee.i18n.appLocale
import app.marquee.i18n.t
import androidx.compose.runtime.remember
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.IconButton
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.Warning
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.testTag
import app.marquee.core.TrackSummary
import androidx.compose.material.icons.filled.RemoveDone
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Explore
import androidx.compose.material.icons.filled.Album
import androidx.compose.material.icons.filled.Theaters

import androidx.compose.runtime.setValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.material.icons.filled.RadioButtonUnchecked
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.BookmarkAdded
import androidx.compose.material.icons.filled.BookmarkAdd
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.horizontalScroll
import app.marquee.api.models.RadioRequest
import androidx.compose.ui.platform.LocalContext
import androidx.compose.material.icons.filled.Radio
import android.widget.Toast
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.AutoAwesome
import androidx.compose.foundation.layout.size
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Replay
import androidx.compose.material.icons.filled.Shuffle
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.ListItem
import androidx.compose.material3.ListItemDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.navigation.NavHostController
import app.marquee.api.models.Credit
import app.marquee.api.models.ItemDetail
import app.marquee.api.models.ItemSummary
import app.marquee.api.models.ItemType
import coil3.compose.AsyncImage
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

private data class Page(val detail: ItemDetail, val children: List<ItemSummary>, val related: List<ItemSummary>, val similar: List<ItemSummary>,
    val topSongs: List<ItemSummary> = emptyList(), val topSongsTotal: Int = 0)

/** Detail page for any item: header, play buttons, contents, cast and related titles. */
@OptIn(androidx.compose.foundation.layout.ExperimentalLayoutApi::class)
@Composable
fun ItemScreen(nav: NavHostController, itemId: Long) {
    val marquee = LocalMarquee.current
    val music = LocalMusic.current
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    val me by marquee.me.collectAsState()
    var reload by remember { mutableIntStateOf(0) }
    // Reloads after a reconnection or after changes made offline were sent.
    val connection by marquee.connection.collectAsState()
    // And after watched marks reached the server (USER-6), so episodes and progress show the server's truth.
    val changes by marquee.watch.changes.collectAsState()
    // Kept while on the back stack, so coming back (from a player or another item) keeps the page's place.
    val pageState = rememberCached("item-$itemId") { mutableStateOf<Result<Page>?>(null) }
    val page by pageState
    LaunchedEffect(itemId, reload, connection, changes) {
        val value = pageState.value
        val fresh = withContext(Dispatchers.IO) {
            runCatching {
                val d = marquee.items.getItem(itemId)
                val children = if (d.childCount > 0) marquee.items.listItemChildren(itemId, limit = 500).items else emptyList()
                val related = if (d.type in listOf(ItemType.MOVIE, ItemType.SHOW, ItemType.ALBUM, ItemType.ARTIST)) runCatching { marquee.items.relatedItems(itemId) }.getOrDefault(emptyList()) else emptyList()
                // Music: what sounds like it, from Soundprint analysis (MUSIC-2).
                val similar = if (d.type in listOf(ItemType.ALBUM, ItemType.ARTIST, ItemType.TRACK)) runCatching { marquee.music.soundsLike(itemId, 20) }.getOrDefault(emptyList()) else emptyList()
                // An artist's top songs for this person (MUSIC-24).
                val top = if (d.type == ItemType.ARTIST) runCatching { marquee.items.listTopSongs(itemId, limit = TOP_SONGS_SHOWN) }.getOrNull() else null
                Page(d, children, related, similar, top?.items.orEmpty(), top?.total ?: 0)
            }
        }
        // Gone since it was shown (an album emptied by moving its tracks, an artist merged by a match): back.
        val gone = (fresh.exceptionOrNull() as? app.marquee.api.infrastructure.ClientException)?.statusCode == 404
        if (gone && value?.isSuccess == true) { nav.popBackStack(); return@LaunchedEffect }
        // A reload that fails keeps the page already shown.
        if (fresh.isSuccess || value?.isSuccess != true) pageState.value = fresh
    }
    // Also on VOD: films (for a movie) or series (for a show) on demand like this one (LIVE-6, USER-16).
    val vodOn by marquee.vod.collectAsState()
    val itemType = page?.getOrNull()?.detail?.type
    val alsoOnVod by cachedLoad<List<app.marquee.api.models.VodSuggestion>>("item-$itemId:vod-similar", vodOn, itemType) {
        if (!vodOn || marquee.offline.value || itemType !in listOf(ItemType.MOVIE, ItemType.SHOW)) null
        else withContext(Dispatchers.IO) { runCatching { marquee.items.itemVodSimilar(itemId, 20) }.getOrNull() }
    }
    val p = page
    if (p == null) { Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { CircularProgressIndicator() }; return }
    val pg = p.getOrElse { Text(t("Couldn't load: {error}", "error" to serverMessage(it)), Modifier.padding(sidePadding), color = MaterialTheme.colorScheme.error); return }
    val d = pg.detail
    fun leaves(shuffle: Boolean = false, unwatched: Boolean = false, then: (List<ItemSummary>) -> Unit) = scope.launch {
        val l = withContext(Dispatchers.IO) { runCatching { marquee.items.itemLeaves(d.id, shuffle, unwatched) }.getOrDefault(emptyList()) }
        then(l)
    }
    val square = d.type in listOf(ItemType.ALBUM, ItemType.ARTIST, ItemType.TRACK)
    /** A station seeded from this album, artist or track (MUSIC-3). */
    @Composable fun RadioButton() = OutlinedButton(modifier = Modifier.focusRing(), onClick = {
        scope.launch {
            runCatching { music.startRadio(RadioRequest(RadioRequest.Seed.ITEM, itemId = d.id)) }
                .onFailure { toast(context, serverMessage(it, t("Couldn't start a radio")), long = true) }
        }
    }) { Icon(Icons.Filled.Radio, null); Text(t("Radio")) }
    /** An artist's station, next to Play and Shuffle and as easy to find (MUSIC-3). */
    @Composable fun ArtistRadioButton() = Button(modifier = Modifier.focusRing(), colors = ButtonDefaults.buttonColors(containerColor = Gold.copy(alpha = 0.2f), contentColor = Gold), onClick = {
        scope.launch {
            runCatching { music.startRadio(RadioRequest(RadioRequest.Seed.ITEM, itemId = d.id)) }
                .onFailure { toast(context, serverMessage(it, t("Couldn't start a radio")), long = true) }
        }
    }) { Icon(Icons.Filled.Radio, null); Text(t("Artist Radio")) }
    /** The heart (USER-12), watchlist (USER-8) and watched state. */
    @Composable fun StateButtons() {
        if (d.type in app.marquee.core.FavoriteState.types) FavoriteButton(d.id, d.title, d.favorite)
        // Changes made offline and not yet sent show over the page's older values (USER-18).
        var listed by remember(d.id, d.watchlisted) {
            mutableStateOf(marquee.sync.queued(d.id, app.marquee.core.PendingChange.Kind.Watchlist)?.on ?: (d.watchlisted == true))
        }
        // This device's marks show at once, over the page's older values (USER-6).
        val watched = isWatched(d.summary())
        if (d.type == ItemType.MOVIE || d.type == ItemType.SHOW) OutlinedButton(modifier = Modifier.focusRing(), onClick = {
            val on = !listed
            listed = on
            scope.launch { if (!marquee.sync.saveShowing(marquee.sync.watchlist(d.id, on), context)) listed = !on }
        }) { Icon(if (listed) Icons.Filled.BookmarkAdded else Icons.Filled.BookmarkAdd, null); Text(if (listed) t("On Watchlist") else t("Watchlist")) }
        if (d.type in listOf(ItemType.MOVIE, ItemType.SHOW, ItemType.SEASON, ItemType.EPISODE, ItemType.VIDEO)) OutlinedButton(modifier = Modifier.focusRing(), onClick = {
            val id = d.id
            val on = !watched
            // The app's scope: leaving the page doesn't cancel the change.
            marquee.scope.launch { if (!marquee.sync.setWatched(id, on)) toast(context, t("Couldn't update “{title}”", "title" to d.title)) }
        }) { Icon(if (watched) Icons.Filled.CheckCircle else Icons.Filled.RadioButtonUnchecked, null); Text(if (watched) t("Watched") else t("Mark watched")) }
        // Part-way through (or a show or season partly watched): unwatched too, which forgets the resume point (PLAY-5).
        if (d.type in app.marquee.core.WatchState.videoTypes && !watched && watchChoices(d.summary()).markUnwatched) OutlinedButton(modifier = Modifier.focusRing(), onClick = {
            val id = d.id
            marquee.scope.launch { if (!marquee.sync.setWatched(id, false)) toast(context, t("Couldn't update “{title}”", "title" to d.title)) }
        }) { Icon(Icons.Filled.RemoveDone, null); Text(t("Mark unwatched")) }
        // Music goes into playlists; videos into the person's collections of their library (USER-23).
        if (d.type in listOf(ItemType.ALBUM, ItemType.ARTIST, ItemType.TRACK)) AddToPlaylistButton(d.id)
        else if (d.type in listOf(ItemType.MOVIE, ItemType.SHOW, ItemType.SEASON, ItemType.EPISODE, ItemType.VIDEO)) AddToCollectionButton(d.id, d.libraryId)
    }
    @Composable fun Download() {
        if (!marquee.isTv && d.type in listOf(ItemType.MOVIE, ItemType.EPISODE, ItemType.VIDEO, ItemType.TRACK, ItemType.ALBUM, ItemType.ARTIST, ItemType.SEASON, ItemType.SHOW))
            DownloadButton(d.summary())
    }
    /**
     * The "…" menu: Fix match for admins (movies and shows on TMDB, artists and albums on MusicBrainz),
     * Sound Journey for tracks and Move to album for admins (META-3).
     */
    @Composable fun MoreMenu() {
        val isAdmin = me?.isAdmin == true
        val admin = isAdmin && (matchable(d.type) || musicMatchable(d.type))
        val track = d.type == ItemType.TRACK
        if (!admin && !track) return
        var open by remember { mutableStateOf(false) }
        var match by remember { mutableStateOf(false) }
        var journey by remember { mutableStateOf(false) }
        var move by remember { mutableStateOf(false) }
        Box {
            IconButton({ open = true }, Modifier.focusRing()) { Icon(Icons.Filled.MoreVert, t("More actions")) }
            DropdownMenu(open, { open = false }) {
                if (admin) DropdownMenuItem({ Text(t("Fix match…")) }, { match = true; open = false }, leadingIcon = { Icon(Icons.Filled.Search, null) })
                if (track) DropdownMenuItem({ Text(t("Sound Journey…")) }, { journey = true; open = false }, leadingIcon = { Icon(Icons.Filled.Explore, null) })
                if (track && isAdmin) DropdownMenuItem({ Text(t("Move to album…")) }, { move = true; open = false }, leadingIcon = { Icon(Icons.Filled.Album, null) })
            }
        }
        val matched = { updated: ItemDetail? ->
            match = false
            if (updated != null) { Toast.makeText(context, t("Matched “{title}”", "title" to updated.title), Toast.LENGTH_SHORT).show(); reload++ }
        }
        if (match) { if (musicMatchable(d.type)) MusicMatchDialog(d, matched) else FixMatchDialog(d.id, matched) }
        if (move) MoveTrackDialog(d.id, d.title) { moved ->
            move = false
            if (moved != null) { Toast.makeText(context, t("Moved “{title}”", "title" to moved.title), Toast.LENGTH_SHORT).show(); reload++ }
        }
        if (journey) app.marquee.music.SoundJourneyDialog(d.id, d.title) { journey = false }
    }
    // A trailer (PLAY-22), only once the server says there is one; movies and shows, not episodes.
    val trailer by produceState<app.marquee.api.models.ItemTrailer?>(null, d.id) {
        value = if (d.type != ItemType.MOVIE && d.type != ItemType.SHOW) null
            else Trailers.fake ?: withContext(Dispatchers.IO) { runCatching { marquee.items.getItemTrailer(d.id) }.getOrNull() }
    }
    // A YouTube trailer plays full screen inside Marquee; the YouTube app only on a TV without WebView.
    var youTubeTrailer by remember(d.id) { mutableStateOf<String?>(null) }
    youTubeTrailer?.let { key -> YouTubeTrailerPlayer(key, trailer?.name ?: d.title) { youTubeTrailer = null } }
    @Composable fun TrailerButton() {
        val tr = trailer ?: return
        OutlinedButton(modifier = Modifier.focusRing(), onClick = {
            when (tr.source) {
                app.marquee.api.models.ItemTrailer.Source.LOCAL -> tr.itemId?.let { nav.navigate("player/$it") }
                app.marquee.api.models.ItemTrailer.Source.YOUTUBE -> tr.youtubeKey?.let {
                    if (Trailers.webViewAvailable()) youTubeTrailer = it else Trailers.openYouTube(context, it, tr.name ?: d.title)
                }
            }
        }) { Icon(Icons.Filled.Theaters, null); Text(t("Trailer")) }
    }
    @Composable fun Actions() {
            when (d.type) {
                ItemType.MOVIE, ItemType.EPISODE, ItemType.VIDEO -> {
                    // Marked watched or unwatched on this device: the resume point is gone (PLAY-5), as on its tile.
                    val marks by marquee.watch.marks.collectAsState()
                    val resume = (d.viewOffsetMs ?: 0) > 0 && marquee.watch.markFor(d.summary(), marks) == null
                    Button(onClick = { nav.navigate("player/${d.id}") }, modifier = Modifier.focusRing().initialFocus(marquee.isTv)) {
                        Icon(Icons.Filled.PlayArrow, null)
                        Text(if (resume) t("Resume") else t("Play"))
                    }
                    if (resume) OutlinedButton(modifier = Modifier.focusRing(), onClick = { nav.navigate("player/${d.id}?start=0") }) {
                        Icon(Icons.Filled.Replay, null)
                        Text(t("From start"))
                    }
                }
                // Everything watched: from the first episode again (there's no unwatched one to go to).
                ItemType.SHOW, ItemType.SEASON -> Button(onClick = {
                    leaves(unwatched = true) { l ->
                        l.firstOrNull()?.let { nav.navigate("player/${it.id}") } ?: leaves { all -> all.firstOrNull()?.let { nav.navigate("player/${it.id}?start=0") } }
                    }
                }, modifier = Modifier.focusRing().initialFocus(marquee.isTv)) {
                    val seen = d.watchedLeafCount ?: 0
                    val again = seen > 0 && seen >= d.leafCount
                    Icon(if (again) Icons.Filled.Replay else Icons.Filled.PlayArrow, null)
                    Text(when { again -> t("Play again"); seen > 0 -> t("Continue"); else -> t("Play") })
                }
                ItemType.ALBUM, ItemType.ARTIST -> {
                    Button(onClick = { leaves { music.play(it, 0, source = d.title) } }, modifier = Modifier.focusRing().initialFocus(marquee.isTv)) { Icon(Icons.Filled.PlayArrow, null); Text(t("Play")) }
                    OutlinedButton(modifier = Modifier.focusRing(), onClick = { leaves(shuffle = true) { music.play(it, 0, source = d.title) } }) { Icon(Icons.Filled.Shuffle, null); Text(t("Shuffle")) }
                    if (d.type == ItemType.ARTIST) ArtistRadioButton() else RadioButton()
                }
                ItemType.TRACK -> {
                    Button(onClick = { leaves { music.play(it, 0) } }, modifier = Modifier.focusRing().initialFocus(marquee.isTv)) { Icon(Icons.Filled.PlayArrow, null); Text(t("Play")) }
                    RadioButton()
                }
                ItemType.COLLECTION -> PinToHomeButton("collection-${d.id}")
                else -> {}
            }
        TrailerButton()
        StateButtons()
        Download()
        MoreMenu()
    }
    // Ratings & comments (USER-17): everyone's, reloaded when yours changes.
    var reviewsVersion by remember(d.id) { mutableIntStateOf(0) }
    val reviews by produceState<app.marquee.api.models.ItemReviews?>(null, d.id, reviewsVersion) {
        value = if (!reviewable(d.type)) null else withContext(Dispatchers.IO) { runCatching { marquee.items.itemReviews(d.id) }.getOrNull() } ?: value
    }
    val listState = androidx.compose.foundation.lazy.rememberLazyListState()
    @Composable fun Ratings() = ItemRatings(d, reviews?.let { r -> r.average?.let { app.marquee.api.models.CommunityRating(it, r.count) } } ?: d.communityRating.takeIf { reviews == null },
        onRated = { reviewsVersion++ },
        onOpen = { scope.launch { listState.animateScrollToItem((listState.layoutInfo.totalItemsCount - 1).coerceAtLeast(0)) } })
    LazyColumn(state = listState, contentPadding = PaddingValues(bottom = 32.dp), verticalArrangement = Arrangement.spacedBy(22.dp)) {
        item {
            if (marquee.isTv) TvHeader(d, square, { Ratings() }) { Actions() } else {
                // A backdrop when there is one; otherwise just room under the status bar.
                val backdrop = marquee.imageUrl(d.images?.backdrop, 1280)
                Box(Modifier.fillMaxWidth().height(if (backdrop != null) 220.dp else 24.dp)) {
                    backdrop?.let { AsyncImage(it, null, contentScale = ContentScale.Crop, modifier = Modifier.matchParentSize()) }
                    Box(Modifier.matchParentSize().background(Brush.verticalGradient(listOf(Color.Transparent, MaterialTheme.colorScheme.background))))
                }
                Row(Modifier.padding(horizontal = sidePadding), horizontalArrangement = Arrangement.spacedBy(18.dp)) {
                    Artwork(marquee.imageUrl(d.images?.poster ?: d.images?.thumb, 300), d.title, if (square) Shape.Square else Shape.Poster, Modifier.width(120.dp))
                    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) { Meta(d); Ratings() }
                }
            }
        }
        if (!marquee.isTv) {
            // Buttons wrap onto more lines rather than hiding off the edge of a phone.
            item {
                FlowRow(Modifier.padding(horizontal = sidePadding), horizontalArrangement = Arrangement.spacedBy(10.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp)) { Actions() }
            }
        }
        // An artist's page starts with their songs, above the biography.
        if (pg.topSongs.isNotEmpty()) item { TopSongsSection(nav, d.id, d.title, pg.topSongs, pg.topSongsTotal) }
        if (!marquee.isTv) {
            d.summary?.takeIf { it.isNotBlank() }?.let { s -> item { Text(s, Modifier.padding(horizontal = sidePadding), maxLines = 8, overflow = TextOverflow.Ellipsis) } }
        }
        TrackSummary.forPage(d.versions)?.let { t -> item { TrackList(t, Modifier.padding(horizontal = sidePadding)) } }
        // What Library Health found wrong with the files (admins only: the server sends problems to them alone).
        val problems = d.versions.flatMap { v -> v.files.flatMap { it.problems.orEmpty() } }
        if (problems.isNotEmpty()) item { FileProblems(problems) { check -> nav.navigate("health/$check") } }
        if (pg.children.isNotEmpty()) item {
            when (d.type) {
                ItemType.SEASON -> Column {
                    Text(t("Episodes"), Modifier.padding(horizontal = sidePadding, vertical = 4.dp), style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
                    pg.children.forEach { ep -> EpisodeRow(nav, ep) }
                }
                ItemType.ALBUM -> Column {
                    val tracks = pg.children.filter { it.type == ItemType.TRACK }
                    val showQuality by music.showQuality.collectAsState()
                    // Show audio quality (MUSIC-23): the album's format once when every track shares it.
                    val shared = tracks.mapNotNull { it.audioFormat?.let(app.marquee.music.AudioQuality::short) }.distinct()
                        .singleOrNull()?.takeIf { showQuality && tracks.all { it.audioFormat != null } }
                    Row(Modifier.padding(horizontal = sidePadding, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text(t("Tracks"), style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
                        shared?.let { Text(it, Modifier.padding(start = 10.dp).semantics { contentDescription = t("Album audio quality: {format}", "format" to it) },
                            style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant) }
                    }
                    tracks.forEachIndexed { i, t ->
                        val inRow = rememberInRowFocus()
                        ListItem(
                            headlineContent = { Text(t.title, maxLines = 2, overflow = TextOverflow.Ellipsis) },
                            supportingContent = t.audioFormat?.takeIf { showQuality }?.let { f -> {
                                Text(app.marquee.music.AudioQuality.short(f), style = MaterialTheme.typography.labelSmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1)
                            } },
                            leadingContent = { Text("${t.index ?: i + 1}", color = MaterialTheme.colorScheme.onSurfaceVariant) },
                            trailingContent = {
                                Row(verticalAlignment = Alignment.CenterVertically) {
                                    FavoriteButton(t, Modifier.inRowFirst(inRow), small = true)
                                    app.marquee.music.TrackRating(t)
                                    app.marquee.music.TrackRadioButton(t, Modifier.padding(end = 8.dp))
                                    Text(t.durationMs?.let { formatTime(it) } ?: "", maxLines = 1, softWrap = false)
                                    if (!marquee.isTv) TrackMenu(t, onMoved = { reload++ })
                                }
                            },
                            colors = ListItemDefaults.colors(containerColor = MaterialTheme.colorScheme.background),
                            modifier = Modifier.rowFocus(inRow).focusCard({ music.play(tracks, i, source = d.title) }),
                        )
                    }
                }
                ItemType.ARTIST -> Column(verticalArrangement = Arrangement.spacedBy(20.dp)) {
                    // Sections by release type (MusicBrainz, META-3).
                    releaseSections(pg.children).forEach { (title, list) ->
                        Shelf(title, list, sidePadding) { _, it ->
                            PosterCard(it, marquee.imageUrl(it.images?.poster, 240), if (marquee.isTv) 130.dp else 110.dp, { openItem(nav, it) })
                        }
                    }
                }
                else -> Shelf(when (d.type) { ItemType.SHOW -> t("Seasons"); ItemType.ARTIST -> t("Albums"); else -> t("In this collection") }, pg.children, sidePadding) { _, it ->
                    PosterCard(it, marquee.imageUrl(it.images?.poster, 240), if (marquee.isTv) 130.dp else 110.dp, { openItem(nav, it) }, actions = tileActions(it, nav = nav))
                }
            }
        }
        val cast = d.credits.filter { it.role == Credit.Role.ACTOR }.take(20)
        if (cast.isNotEmpty()) item {
            Column {
                Text(t("Cast"), Modifier.padding(start = sidePadding, bottom = 10.dp), style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
                LazyRow(contentPadding = PaddingValues(horizontal = sidePadding), horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                    items(cast) { c ->
                        Column(Modifier.width(84.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                            Avatar(c.name, if (c.hasPhoto == true) marquee.absolute("/api/v1/people/${c.personId}/photo?w=160") else null, 72)
                            Text(c.name, maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodySmall)
                            c.character?.let { Text(it, maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant) }
                        }
                    }
                }
            }
        }
        if (pg.similar.isNotEmpty()) item {
            Shelf(if (d.type == ItemType.ARTIST) t("Similar artists") else t("Sounds like this"), pg.similar, sidePadding) { _, it ->
                PosterCard(it, marquee.imageUrl(it.images?.poster, 240), if (marquee.isTv) 130.dp else 110.dp, { openItem(nav, it) })
            }
        }
        // Extras: trailers, featurettes and more (LIB-8).
        d.extras?.takeIf { it.isNotEmpty() }?.let { extras ->
            item {
                Shelf(t("Extras"), extras, sidePadding) { _, it ->
                    Column(Modifier.width(if (marquee.isTv) 220.dp else 180.dp)) {
                        Artwork(marquee.imageUrl(it.images?.thumb ?: it.images?.poster, 300), it.title, Shape.Wide,
                            Modifier.fillMaxWidth().focusCard({ nav.navigate("player/${it.id}") }).semantics { contentDescription = t("Play {title}", "title" to it.title) })
                        Text(it.title, Modifier.padding(top = 6.dp), maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodyMedium)
                        it.extraType?.let { x -> Text(extraLabel(x), style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant) }
                    }
                }
            }
        }
        // Film series this belongs to (META-7).
        d.collections?.takeIf { it.isNotEmpty() }?.let { cols ->
            item {
                Shelf(t("Part of"), cols, sidePadding) { _, it ->
                    PosterCard(it, marquee.imageUrl(it.images?.poster, 240), if (marquee.isTv) 130.dp else 110.dp, { openItem(nav, it) })
                }
            }
        }
        if (pg.related.isNotEmpty()) item {
            Shelf(t("More like this"), pg.related, sidePadding) { _, it ->
                PosterCard(it, marquee.imageUrl(it.images?.poster, 240), if (marquee.isTv) 130.dp else 110.dp, { openItem(nav, it) })
            }
        }
        if (vodOn && d.type in listOf(ItemType.MOVIE, ItemType.SHOW) && !alsoOnVod.isNullOrEmpty()) item(key = "alsoOnVod") {
            VodSuggestionRow(nav, t("Also on VOD"), alsoOnVod)
        }
        // Last, so the Community rating can scroll here.
        if (reviewable(d.type)) item { ReviewsSection(d, reviews, me?.isAdmin == true) { reviewsVersion++ } }
    }
}

/** A season's episode: plays on a tap; the heart; a long press (TV: hold OK, or the menu key) marks it watched or unwatched or a favourite. */
@Composable
private fun EpisodeRow(nav: NavHostController, ep: ItemSummary) {
    val marquee = LocalMarquee.current
    val watched = isWatched(ep)
    val actions = tileActions(ep, nav = nav)
    var menu by remember { mutableStateOf(false) }
    Box {
        ListItem(
            headlineContent = { Text("${ep.index ?: ""}. ${ep.title}") },
            supportingContent = { Text(listOfNotNull(ep.durationMs?.let { formatTime(it) }, if (watched) t("Watched") else null).joinToString(" · ")) },
            leadingContent = { Artwork(marquee.imageUrl(ep.images?.thumb, 200), ep.title, Shape.Wide, Modifier.width(120.dp)) },
            trailingContent = {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    FavoriteButton(ep, small = true)
                    if (watched) Icon(Icons.Filled.CheckCircle, t("Watched"), tint = Gold)
                }
            },
            colors = ListItemDefaults.colors(containerColor = MaterialTheme.colorScheme.background),
            modifier = Modifier.focusCard({ nav.navigate("player/${ep.id}") }, onLongClick = { menu = true })
                .semantics { customActions = actions.map { a -> androidx.compose.ui.semantics.CustomAccessibilityAction(a.label) { a.run(); true } } },
        )
        DropdownMenu(menu, { menu = false }) { actions.forEach { a -> DropdownMenuItem({ Text(a.label) }, { menu = false; a.run() }) } }
    }
}

@Composable
private fun Meta(d: ItemDetail) {
    // The show an episode or season belongs to, above its own title.
    when (d.type) {
        ItemType.EPISODE -> d.grandparentTitle
        ItemType.SEASON -> d.parentTitle
        else -> null
    }?.let { Text(it, color = MaterialTheme.colorScheme.onSurfaceVariant) }
    Text(d.title, style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold, maxLines = 3)
    // Smart collections (META-7) fill themselves from their rules.
    if (d.type == ItemType.COLLECTION && d.smartRules != null) Row(verticalAlignment = Alignment.CenterVertically) {
        Icon(Icons.Filled.AutoAwesome, null, Modifier.size(16.dp), tint = Gold)
        Text(t("Smart collection"), Modifier.padding(start = 6.dp), style = MaterialTheme.typography.labelLarge, color = Gold)
    }
    if (d.type != ItemType.ARTIST) d.artistCredit?.let { Text(it, color = MaterialTheme.colorScheme.onSurfaceVariant) }
    Text(listOfNotNull(d.year?.toString(), d.contentRating, d.durationMs?.takeIf { d.type in listOf(ItemType.MOVIE, ItemType.EPISODE, ItemType.VIDEO) }?.let { formatTime(it) }).joinToString(" · "),
        style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
    if (d.genres.isNotEmpty()) Text(d.genres.joinToString(", "), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
    // Critic and community ratings, where known (AniList for anime).
    d.ratings?.let { r ->
        val parts = listOfNotNull(
            r.imdb?.let { String.format(appLocale(), "IMDb %.1f", it) },
            r.rottenTomatoes?.let { "RT $it%" },
            r.metacritic?.let { "Metacritic $it" },
            r.anilist?.let { "AniList $it%" },
        )
        if (parts.isNotEmpty()) Text(parts.joinToString(" · "), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

/** TV: the backdrop fills the screen's top with the details and actions over it, in view from the start. */
@OptIn(androidx.compose.foundation.layout.ExperimentalLayoutApi::class)
@Composable
private fun TvHeader(d: ItemDetail, square: Boolean, ratings: @Composable () -> Unit, actions: @Composable () -> Unit) {
    val marquee = LocalMarquee.current
    val bg = MaterialTheme.colorScheme.background
    Box(Modifier.fillMaxWidth().height(400.dp)) {
        marquee.imageUrl(d.images?.backdrop, 1280)?.let { AsyncImage(it, null, contentScale = ContentScale.Crop, modifier = Modifier.matchParentSize()) }
        Box(Modifier.matchParentSize().background(Brush.horizontalGradient(0f to bg, 0.65f to bg.copy(alpha = 0.6f), 1f to Color.Transparent)))
        Box(Modifier.matchParentSize().background(Brush.verticalGradient(0.6f to Color.Transparent, 1f to bg)))
        Row(Modifier.align(Alignment.BottomStart).padding(horizontal = 48.dp, vertical = 16.dp), horizontalArrangement = Arrangement.spacedBy(28.dp), verticalAlignment = Alignment.Bottom) {
            Artwork(marquee.imageUrl(d.images?.poster ?: d.images?.thumb, 300), d.title, if (square) Shape.Square else Shape.Poster, Modifier.width(if (square) 200.dp else 160.dp))
            Column(Modifier.widthIn(max = 560.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Meta(d)
                ratings()
                d.summary?.takeIf { it.isNotBlank() }?.let { Text(it, maxLines = 3, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodyMedium) }
                // Wraps rather than squeezing labels when an album or artist has many actions.
                FlowRow(Modifier.padding(top = 10.dp), horizontalArrangement = Arrangement.spacedBy(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) { actions() }
            }
        }
    }
}

/** The audio tracks and subtitles the title has (every version's, each once). */
@Composable
private fun TrackList(tracks: TrackSummary, modifier: Modifier = Modifier) {
    val muted = MaterialTheme.colorScheme.onSurfaceVariant
    Column(modifier.widthIn(max = 720.dp).semantics(mergeDescendants = true) {}.testTag("trackList"), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row {
            Text(t("Audio"), Modifier.width(96.dp), color = muted, style = MaterialTheme.typography.bodyMedium)
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                if (tracks.audio.isEmpty()) Text(t("None"), color = muted, style = MaterialTheme.typography.bodyMedium)
                tracks.audio.forEach { Text(it, style = MaterialTheme.typography.bodyMedium) }
            }
        }
        Row {
            Text(t("Subtitles"), Modifier.width(96.dp), color = muted, style = MaterialTheme.typography.bodyMedium)
            Text(tracks.subtitles.joinToString(", ").ifEmpty { t("None") }, color = if (tracks.subtitles.isEmpty()) muted else Color.Unspecified,
                style = MaterialTheme.typography.bodyMedium)
        }
    }
}

/** An artist's releases by release type: Albums (and unknown), Singles & EPs, Live Albums… */
fun releaseSections(items: List<ItemSummary>): List<Pair<String, List<ItemSummary>>> = listOf(
    t("Albums") to setOf("album", ""), t("Singles & EPs") to setOf("ep", "single"), t("Live Albums") to setOf("live"),
    t("Compilations") to setOf("compilation"), t("Soundtracks") to setOf("soundtrack"), t("Remixes") to setOf("remix"),
    t("Demos") to setOf("demo"), t("Other") to setOf("other"),
).map { (title, types) -> title to items.filter { (it.releaseType?.value ?: "") in types } }.filter { it.second.isNotEmpty() }

/** An extra's kind, under its title: Trailer, Featurette, Behind the scenes… */
private fun extraLabel(type: ItemSummary.ExtraType) = when (type) {
    ItemSummary.ExtraType.TRAILER -> t("Trailer")
    ItemSummary.ExtraType.FEATURETTE -> t("Featurette")
    ItemSummary.ExtraType.BEHIND_THE_SCENES -> t("Behind the scenes")
    ItemSummary.ExtraType.DELETED_SCENE -> t("Deleted scene")
    ItemSummary.ExtraType.INTERVIEW -> t("Interview")
    ItemSummary.ExtraType.SCENE -> t("Scene")
    ItemSummary.ExtraType.SHORT -> t("Short")
    ItemSummary.ExtraType.OTHER -> t("Other")
}

/** Problems Library Health found with the title's files, each with the way to its check. */
@Composable
private fun FileProblems(problems: List<app.marquee.api.models.FileProblem>, onOpen: (String) -> Unit) {
    Column(Modifier.padding(horizontal = sidePadding, vertical = 4.dp).testTag("fileProblems"), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        problems.forEach { p ->
            val timing = p.check == app.marquee.api.models.FileProblem.Check.FRAME_TIMING
            Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp)).background(Gold.copy(alpha = 0.12f)).padding(12.dp),
                horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Icon(Icons.Filled.Warning, null, tint = Gold)
                Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(if (timing) t("Its frames are timed out of order, so it stutters unless converted: Marquee converts it while playing until it's repaired.")
                        else t("The file is damaged and may not play properly."), style = MaterialTheme.typography.bodyMedium)
                    Text(p.detail, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    TextButton({ onOpen(p.check.value) }, Modifier.focusRing()) { Text(if (timing) t("Repair in Library Health") else t("Open Library Health")) }
                }
            }
        }
    }
}
