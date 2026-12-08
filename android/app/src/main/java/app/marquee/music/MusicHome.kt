package app.marquee.music

import android.widget.Toast
import app.marquee.i18n.appLocale
import app.marquee.i18n.t
import app.marquee.i18n.tk
import app.marquee.i18n.tn
import app.marquee.ui.serverMessage
import app.marquee.ui.inRowFirst
import app.marquee.ui.rememberInRowFocus
import app.marquee.ui.rowFocus
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.itemsIndexed
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.QueueMusic
import androidx.compose.material.icons.filled.Album
import androidx.compose.material.icons.filled.AutoAwesome
import androidx.compose.material.icons.filled.Category
import androidx.compose.material.icons.filled.CalendarMonth
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.Waves
import androidx.compose.foundation.background
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.role
import androidx.compose.foundation.lazy.rememberLazyListState
import app.marquee.ui.Gold
import androidx.compose.material.icons.filled.ChevronRight
import androidx.compose.material.icons.filled.Favorite
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Star
import androidx.compose.material3.Button
import androidx.compose.material3.OutlinedButton
import androidx.compose.material.icons.filled.MusicNote
import androidx.compose.material.icons.filled.Person
import androidx.compose.material.icons.filled.Radio
import androidx.compose.material.icons.filled.Shuffle
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.ListItem
import androidx.compose.material3.ListItemDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.navigation.NavHostController
import app.marquee.api.apis.ItemsApi.SortListLibraryItems
import app.marquee.api.models.ItemSummary
import app.marquee.api.models.ItemType
import app.marquee.api.models.Library
import app.marquee.api.models.Playlist
import app.marquee.api.models.PlaylistKind
import app.marquee.api.models.RadioRequest
import app.marquee.ui.Artwork
import app.marquee.ui.LocalMarquee
import app.marquee.ui.rememberCached
import app.marquee.ui.rememberLastOpened
import app.marquee.ui.LocalMusic
import app.marquee.ui.PosterCard
import app.marquee.ui.Shape
import app.marquee.ui.focusCard
import app.marquee.ui.focusRing
import app.marquee.ui.initialFocus
import app.marquee.ui.openItem
import app.marquee.ui.sidePadding
import app.marquee.ui.subtitleFor
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** The music library's own pages, opened from the home's browse row. */
enum class MusicBrowse(val route: String, val title: String) {
    Artists("artists", tk("Artists")), Albums("albums", tk("Albums")), Songs("songs", tk("Songs")), Genres("genres", tk("Genres")),
    Moods("moods", tk("Moods & Styles")), Decades("decades", tk("Decades")), Favorites("favorites", tk("Favourites"));

    companion object { fun of(route: String) = entries.firstOrNull { it.route == route } ?: Artists }
}

/** A sort for a music browse page; the key goes in the route (?sort=…). */
private enum class MusicSort(val key: String, val label: String, val api: SortListLibraryItems) {
    Name("name", tk("Name"), SortListLibraryItems.TITLE),
    Added("added", tk("Recently added"), SortListLibraryItems._ADDED),
    Played("played", tk("Recently played"), SortListLibraryItems._VIEWED),
    Year("year", tk("Year"), SortListLibraryItems._YEAR),
    Random("random", tk("Random"), SortListLibraryItems.RANDOM),
    MyRating("rating", tk("My rating"), SortListLibraryItems._MY_RATING),
    Favorited("favorited", tk("Date favourited"), SortListLibraryItems._FAVORITED),
}

/** "Rated 4★+": what the person rated 4 stars or more (0–10 on the server). Favourites are the heart. */
const val FAVORITE_RATING = 8

private fun sortsFor(kind: MusicBrowse) = when (kind) {
    MusicBrowse.Albums -> listOf(MusicSort.Name, MusicSort.Added, MusicSort.Played, MusicSort.Year, MusicSort.MyRating, MusicSort.Favorited)
    else -> listOf(MusicSort.Name, MusicSort.Added, MusicSort.Played, MusicSort.MyRating, MusicSort.Favorited, MusicSort.Random)
}

private class MusicShelves(val recentlyPlayed: List<ItemSummary>, val recentlyAdded: List<ItemSummary>, val playlists: List<Playlist>, val topArtists: List<ItemSummary>,
    val favorites: Favorites = Favorites())

/** Favourite albums, artists and songs (the heart, newest first) for the home's Favourites shelf, and how many favourite songs there are. */
private class Favorites(val albums: List<ItemSummary> = emptyList(), val artists: List<ItemSummary> = emptyList(), val tracks: List<ItemSummary> = emptyList(), val trackCount: Int? = null) {
    val isEmpty get() = albums.isEmpty() && artists.isEmpty() && tracks.isEmpty()
}

/**
 * The music library's home, organised like Plexamp: compact quick actions, shelves (recently
 * played, mixes, Year in Music, recently added, playlists, top artists) and then the Library
 * list (Artists, Albums, Songs, Playlists, Genres, Moods & Styles, Decades, Muse & Stations),
 * each opening its own page. The full artist grid lives only behind Artists.
 */
@Composable
fun MusicHome(nav: NavHostController, library: Library) {
    val marquee = LocalMarquee.current
    val museOn by marquee.muse.collectAsState()
    val music = LocalMusic.current
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val lib = library.id
    val discover = rememberMusicDiscoverData(lib)
    // Kept while on the back stack, so coming back to the music home keeps its place.
    val shelves by app.marquee.ui.cachedLoad<MusicShelves>("musichome-$lib", lib) {
        withContext(Dispatchers.IO) {
            coroutineScope {
                fun albums(sort: SortListLibraryItems) = async { runCatching { marquee.items.listLibraryItems(lib, ItemType.ALBUM, sort, limit = 20).items }.getOrDefault(emptyList()) }
                val played = albums(SortListLibraryItems._VIEWED)
                val added = albums(SortListLibraryItems._ADDED)
                val lists = async { runCatching { marquee.playlists.listPlaylists(PlaylistKind.AUDIO) }.getOrDefault(emptyList()) }
                // Top artists: this year's most played, else the ones played most recently.
                val top = async {
                    runCatching { marquee.music.listeningRecap(null).topArtists.map { it.item }.filter { it.libraryId == lib } }.getOrDefault(emptyList())
                        .ifEmpty {
                            runCatching { marquee.items.listLibraryItems(lib, ItemType.ARTIST, SortListLibraryItems._VIEWED, limit = 20).items }.getOrDefault(emptyList())
                                .filter { (it.watchedLeafCount ?: 0) > 0 }
                        }
                }
                fun favs(t: ItemType, n: Int) = async { runCatching { marquee.items.listLibraryItems(lib, t, SortListLibraryItems._FAVORITED, limit = n, favorites = true) }.getOrNull() }
                val favAlbums = favs(ItemType.ALBUM, 12)
                val favArtists = favs(ItemType.ARTIST, 12)
                val favTracks = favs(ItemType.TRACK, 20)
                val ft = favTracks.await()
                MusicShelves(played.await().filter { (it.watchedLeafCount ?: 0) > 0 }, added.await(), lists.await(), top.await().take(MAX_TOP_ARTISTS),
                    Favorites(favAlbums.await()?.items.orEmpty(), favArtists.await()?.items.orEmpty(), ft?.items.orEmpty(), ft?.total))
            }
        }
    }
    // The Library list's counts, loaded after the shelves.
    val loadedCounts by app.marquee.ui.cachedLoad<Map<ItemType, Int>>("musichome-$lib-counts", lib) {
        withContext(Dispatchers.IO) {
            listOf(ItemType.ARTIST, ItemType.ALBUM, ItemType.TRACK).mapNotNull { t ->
                runCatching { t to marquee.items.listLibraryItems(lib, t, limit = 1).total }.getOrNull()
            }.toMap()
        }
    }
    val counts = loadedCounts ?: emptyMap()
    fun start(failed: String, work: suspend () -> Unit) {
        scope.launch {
            // The failure can arrive off the main thread (after withContext), where Toast.makeText throws.
            runCatching { work() }.onFailure { if (it !is kotlinx.coroutines.CancellationException) app.marquee.ui.toast(context, serverMessage(it, failed), long = true) }
        }
    }
    val card = if (marquee.isTv) 130.dp else 120.dp
    val pad = PaddingValues(horizontal = sidePadding, vertical = 6.dp)
    val state = rememberLazyListState()
    val enabled = discover?.enabled == true

    LazyColumn(Modifier.fillMaxSize().semantics { contentDescription = t("Music home") }, state = state,
        contentPadding = PaddingValues(vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(22.dp)) {
        item {
            Row(Modifier.fillMaxWidth().padding(start = sidePadding, end = sidePadding - 8.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(library.name, Modifier.weight(1f), style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.Bold)
                // Phones: a shortcut down to the Library list.
                if (!marquee.isTv) TextButton({ scope.launch { state.animateScrollToItem((state.layoutInfo.totalItemsCount - 1).coerceAtLeast(0)) } }, Modifier.focusRing()) {
                    Text(t("Library"), maxLines = 1)
                    Icon(Icons.Filled.KeyboardArrowDown, null)
                }
            }
        }

        // Quick actions: round icons with small labels.
        item {
            val actions = buildList<Triple<String, ImageVector, () -> Unit>> {
                if (enabled) add(Triple(t("Library Radio"), Icons.Filled.Radio) { start(t("Couldn't start the radio")) { music.startRadio(RadioRequest(RadioRequest.Seed.LIBRARY, libraryId = lib)) } })
                add(Triple(t("Shuffle All"), Icons.Filled.Shuffle) {
                    start(t("Couldn't start shuffle")) {
                        val tracks = withContext(Dispatchers.IO) { marquee.items.listLibraryItems(lib, ItemType.TRACK, SortListLibraryItems.RANDOM, limit = 200).items }
                        if (tracks.isEmpty()) throw IllegalStateException(t("No songs to shuffle"))
                        music.play(tracks, 0, source = t("Shuffle All"))
                    }
                })
                // Playlists are music only and open from here (USER-23), so they're up with the first things to reach.
                add(Triple(t("Playlists"), Icons.AutoMirrored.Filled.QueueMusic) { nav.navigate("playlists") })
                if (enabled && museOn) add(Triple("Muse", Icons.Filled.AutoAwesome) { nav.navigate("musicmuse/$lib") })
            }
            Row(Modifier.fillMaxWidth().padding(horizontal = sidePadding).semantics { contentDescription = t("Quick actions") },
                horizontalArrangement = Arrangement.spacedBy(if (marquee.isTv) 28.dp else 8.dp, if (marquee.isTv) Alignment.Start else Alignment.CenterHorizontally)) {
                actions.forEachIndexed { i, (label, icon, go) -> QuickAction(label, icon, go,
                    // TV: each as wide as its label needs (a weight squeezed "Shuffle All" to "huffle Al").
                    if (marquee.isTv) Modifier.widthIn(min = 96.dp) else Modifier.weight(1f), focus = marquee.isTv && i == 0) }
            }
        }

        discover?.status?.let { st -> if (st.enabled && st.analyzed < st.total) item { Box(Modifier.padding(horizontal = sidePadding)) { AnalysisNote(st) } } }

        val s = shelves
        if (s == null) item { Box(Modifier.fillMaxWidth().padding(24.dp), contentAlignment = Alignment.Center) { CircularProgressIndicator() } }
        else if (s.recentlyPlayed.isNotEmpty()) item {
            Section(t("Recently Played"), { nav.navigate("musicbrowse/$lib/albums?sort=played") }) {
                CardRow(s.recentlyPlayed, pad) { PosterCard(it, marquee.imageUrl(it.images?.poster, 300), card, { openItem(nav, it) }) }
            }
        }
        discover?.mixes?.takeIf { it.isNotEmpty() }?.let { mixes ->
            item { Section(t("Mixes for You"), null) { MixesRow(mixes, pad) } }
        }
        // Your Year in Music (MUSIC-22), when there's a year to show.
        item { YearInMusicCard(nav, Modifier.padding(horizontal = sidePadding)) }
        if (s != null) {
            if (s.recentlyAdded.isNotEmpty()) item {
                Section(t("Recently Added"), { nav.navigate("musicbrowse/$lib/albums?sort=added") }) {
                    CardRow(s.recentlyAdded, pad) { PosterCard(it, marquee.imageUrl(it.images?.poster, 300), card, { openItem(nav, it) }) }
                }
            }
            if (s.playlists.isNotEmpty()) item {
                Section(t("Your Playlists"), { nav.navigate("playlists") }) {
                    CardRow(s.playlists, pad) { PlaylistCard(it, card) { nav.navigate("playlist/${it.id}") } }
                }
            }
            if (!s.favorites.isEmpty) item {
                val f = s.favorites
                Section(t("Favourites"), { nav.navigate("musicbrowse/$lib/favorites") }) {
                    LazyRow(Modifier.semantics { contentDescription = t("Favourites shelf") }, contentPadding = pad, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                        items(f.albums + f.artists, key = { it.id }) { PosterCard(it, marquee.imageUrl(it.images?.poster, 300), card, { openItem(nav, it) }, actions = app.marquee.ui.tileActions(it)) }
                        itemsIndexed(f.tracks, key = { _, it -> it.id }) { i, track ->
                            PosterCard(track, marquee.imageUrl(track.images?.poster, 300), card, { music.play(f.tracks, i, source = t("Favourite songs")) }, actions = app.marquee.ui.tileActions(track))
                        }
                    }
                }
            }
            if (s.topArtists.isNotEmpty()) item {
                Section(t("Top Artists"), { nav.navigate("musicbrowse/$lib/artists") }) {
                    CardRow(s.topArtists, pad, Modifier.semantics { contentDescription = t("Top Artists shelf") }) {
                        PosterCard(it, marquee.imageUrl(it.images?.poster, 300), card, { openItem(nav, it) })
                    }
                }
            }
        }

        // Library: every page of the library, Plexamp style.
        item {
            Column(Modifier.fillMaxWidth().semantics { contentDescription = t("Library") }) {
                Text(t("Library"), Modifier.padding(horizontal = sidePadding).padding(bottom = 4.dp), style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
                LibraryRow(Icons.Filled.Person, t("Artists"), counts[ItemType.ARTIST]) { nav.navigate("musicbrowse/$lib/artists") }
                LibraryRow(Icons.Filled.Album, t("Albums"), counts[ItemType.ALBUM]) { nav.navigate("musicbrowse/$lib/albums") }
                LibraryRow(Icons.Filled.MusicNote, t("Songs"), counts[ItemType.TRACK]) { nav.navigate("musicbrowse/$lib/songs") }
                LibraryRow(Icons.Filled.Favorite, t("Favourites"), s?.favorites?.trackCount) { nav.navigate("musicbrowse/$lib/favorites") }
                LibraryRow(Icons.AutoMirrored.Filled.QueueMusic, t("Playlists"), s?.playlists?.size) { nav.navigate("playlists") }
                LibraryRow(Icons.Filled.Category, t("Genres"), null) { nav.navigate("musicbrowse/$lib/genres") }
                if (enabled) LibraryRow(Icons.Filled.Waves, t("Moods & Styles"), null) { nav.navigate("musicbrowse/$lib/moods") }
                if (enabled && discover?.decades?.isNotEmpty() == true) LibraryRow(Icons.Filled.CalendarMonth, t("Decades"), discover.decades.size) { nav.navigate("musicbrowse/$lib/decades") }
                if (enabled) LibraryRow(Icons.Filled.AutoAwesome, if (museOn) t("Muse & Stations") else t("Stations"), null) { nav.navigate("musicmuse/$lib") }
            }
        }
    }
}

/** At most this many artists on the home; the rest are behind Artists. */
const val MAX_TOP_ARTISTS = 20

/** A round icon with a small label under it; the whole thing is one button. */
@Composable
private fun QuickAction(label: String, icon: ImageVector, onClick: () -> Unit, modifier: Modifier = Modifier, focus: Boolean = false) {
    Column(
        modifier.initialFocus(focus).focusCard(onClick, RoundedCornerShape(12.dp)).semantics(mergeDescendants = true) { role = Role.Button }.padding(vertical = 6.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Box(Modifier.size(48.dp).clip(CircleShape).background(MaterialTheme.colorScheme.surfaceVariant), contentAlignment = Alignment.Center) {
            Icon(icon, null, tint = Gold)
        }
        Text(label, Modifier.padding(top = 6.dp), style = MaterialTheme.typography.labelMedium, maxLines = 1, softWrap = false)
    }
}

/** A Library row: icon, title, count (muted) and a chevron. */
@Composable
private fun LibraryRow(icon: ImageVector, title: String, count: Int?, onClick: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().padding(horizontal = sidePadding - 8.dp).focusCard(onClick, RoundedCornerShape(10.dp))
            .semantics(mergeDescendants = true) { role = Role.Button }.padding(horizontal = 8.dp, vertical = 14.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(icon, null, tint = Gold)
        Text(title, Modifier.weight(1f).padding(start = 16.dp), style = MaterialTheme.typography.bodyLarge, maxLines = 1)
        count?.let { Text(java.text.NumberFormat.getInstance(appLocale()).format(it), Modifier.padding(horizontal = 8.dp), color = MaterialTheme.colorScheme.onSurfaceVariant) }
        Icon(Icons.Filled.ChevronRight, null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

/** A titled shelf with "See all" when there's a full page for it. */
@Composable
private fun Section(title: String, onSeeAll: (() -> Unit)?, content: @Composable () -> Unit) {
    Column {
        Row(Modifier.fillMaxWidth().padding(start = sidePadding, end = sidePadding - 8.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(title, Modifier.weight(1f), style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
            if (onSeeAll != null) TextButton(onSeeAll, Modifier.focusRing().semantics { contentDescription = t("See all: {title}", "title" to title) }) { Text(t("See all"), maxLines = 1) }
        }
        content()
    }
}

@Composable
private fun <T> CardRow(items: List<T>, pad: PaddingValues, modifier: Modifier = Modifier, card: @Composable (T) -> Unit) {
    LazyRow(modifier, contentPadding = pad, horizontalArrangement = Arrangement.spacedBy(14.dp)) { items(items) { card(it) } }
}

@Composable
private fun PlaylistCard(p: Playlist, width: Dp, onClick: () -> Unit) {
    val marquee = LocalMarquee.current
    Column(Modifier.width(width)) {
        Artwork(marquee.playlistImageUrl(p, 300) ?: marquee.imageUrl(p.imageIds.firstOrNull(), 300), p.title, Shape.Square, Modifier.fillMaxWidth().focusCard(onClick).semantics { contentDescription = p.title })
        Text(p.title, Modifier.padding(top = 6.dp), maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.Medium)
        Text(tn("{count} track", "{count} tracks", p.itemCount), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1)
    }
}

/** Muse and the stations, opened from the music home's Muse action. */
@Composable
fun MusicMuseScreen(nav: NavHostController, libraryId: Long) {
    val d = rememberMusicDiscoverData(libraryId)
    val museOn by LocalMarquee.current.muse.collectAsState()
    LazyColumn(contentPadding = PaddingValues(sidePadding), verticalArrangement = Arrangement.spacedBy(16.dp)) {
        item { Text(if (museOn) t("Muse & Stations") else t("Stations"), style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.Bold) }
        item {
            if (d == null) Box(Modifier.fillMaxWidth().padding(24.dp), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
            else MusicDiscover(libraryId, d, onOpenPlaylist = { nav.navigate("playlist/$it") })
        }
    }
}

/** A music library's artists, albums, songs or genres in full, sortable. */
@Composable
fun MusicBrowseScreen(nav: NavHostController, libraryId: Long, kindRoute: String, sortKey: String?) {
    val kind = MusicBrowse.of(kindRoute)
    val sorts = sortsFor(kind)
    var sort by rememberSaveable { mutableStateOf(sorts.firstOrNull { it.key == sortKey }?.key ?: MusicSort.Name.key) }
    // Only what the person rated 4★ or more; only their favourites (the heart).
    var fav by rememberSaveable { mutableStateOf(false) }
    var hearts by rememberSaveable { mutableStateOf(false) }
    // Songs and Albums filter by genre and decade (the facets of that type: a song's are its album's).
    var genre by rememberSaveable { mutableStateOf<String?>(null) }
    var decade by rememberSaveable { mutableStateOf<Int?>(null) }
    val facetType = when (kind) { MusicBrowse.Songs -> ItemType.TRACK; MusicBrowse.Albums -> ItemType.ALBUM; else -> null }
    val marquee = LocalMarquee.current
    val facets by produceState<app.marquee.api.models.LibraryFilters?>(null, libraryId, facetType) {
        value = facetType?.let { t -> withContext(Dispatchers.IO) { runCatching { marquee.items.libraryFilters(libraryId, t) }.getOrNull() } }
    }
    Column {
        Text(t(kind.title), Modifier.padding(start = sidePadding, end = sidePadding, top = 12.dp), style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.Bold)
        when (kind) {
            MusicBrowse.Genres -> { GenreList(nav, libraryId); return@Column }
            MusicBrowse.Moods -> { MoodsPage(nav, libraryId); return@Column }
            MusicBrowse.Decades -> { DecadesPage(libraryId); return@Column }
            MusicBrowse.Favorites -> { FavoritesPage(nav, libraryId); return@Column }
            else -> {}
        }
        LazyRow(Modifier.semantics { contentDescription = t("Sort") }, contentPadding = PaddingValues(horizontal = sidePadding, vertical = 8.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            items(sorts) { s ->
                FilterChip(sort == s.key, { sort = s.key }, { Text(t(s.label), maxLines = 1) }, Modifier.focusRing(RoundedCornerShape(8.dp)))
            }
            item {
                FilterChip(hearts, { hearts = !hearts }, { Text(t("Favourites"), maxLines = 1) }, Modifier.focusRing(RoundedCornerShape(8.dp)),
                    leadingIcon = { Icon(Icons.Filled.Favorite, null, Modifier.size(18.dp), tint = Gold) })
            }
            item {
                FilterChip(fav, { fav = !fav }, { Text(t("Rated 4★+"), maxLines = 1) }, Modifier.focusRing(RoundedCornerShape(8.dp)),
                    leadingIcon = { Icon(Icons.Filled.Star, null, Modifier.size(18.dp), tint = Gold) })
            }
            facets?.genres?.takeIf { it.isNotEmpty() }?.let { g ->
                item { FacetChip(t("Genre"), t("Any genre"), genre, g.map { it.value to t("{genre} ({count})", "genre" to it.value, "count" to it.count) }) { genre = it } }
            }
            facets?.decades?.takeIf { it.isNotEmpty() }?.let { d ->
                item { FacetChip(t("Decade"), t("Any decade"), decade?.let { t("{decade}s", "decade" to it.toString()) }, d.map { "${it.value}s" to t("{decade}s ({count})", "decade" to it.value, "count" to it.count) }) { decade = it?.removeSuffix("s")?.toIntOrNull() } }
            }
        }
        val current = sorts.first { it.key == sort }
        androidx.compose.runtime.key(sort, fav, hearts, genre, decade) { PagedMusic(nav, libraryId, kind, current, if (fav) FAVORITE_RATING else null, genre, decade, hearts) }
    }
}

@Composable
private fun PagedMusic(nav: NavHostController, libraryId: Long, kind: MusicBrowse, sort: MusicSort, minRating: Int? = null, genre: String? = null, decade: Int? = null,
    favorites: Boolean = false) {
    val marquee = LocalMarquee.current
    val music = LocalMusic.current
    val scope = rememberCoroutineScope()
    // Kept while the page is on the back stack (per sort and filter), so coming back keeps its place.
    val cacheKey = "music-$libraryId-$kind-${sort.key}-$minRating-$genre-$decade-$favorites"
    val items = rememberCached("$cacheKey-items") { mutableStateListOf<ItemSummary>() }
    var total by rememberCached("$cacheKey-total") { mutableIntStateOf(-1) }
    var loading by remember { mutableStateOf(false) }
    var opened by rememberLastOpened(cacheKey)
    fun first(i: Int, id: Long) = marquee.isTv && (if (opened != null) id == opened else i == 0)
    val type = when (kind) { MusicBrowse.Albums -> ItemType.ALBUM; MusicBrowse.Songs -> ItemType.TRACK; else -> ItemType.ARTIST }
    fun loadMore() {
        if (loading || (total >= 0 && items.size >= total)) return
        loading = true
        scope.launch {
            withContext(Dispatchers.IO) { runCatching { marquee.items.listLibraryItems(libraryId, type, sort.api, offset = items.size, limit = 120, genre = genre, decade = decade, minMyRating = minRating,
                favorites = favorites.takeIf { it }) } }
                .onSuccess { page -> items.addAll(page.items.filter { n -> items.none { it.id == n.id } }); total = page.total }
                .onFailure { total = items.size }
            loading = false
        }
    }
    LaunchedEffect(Unit) { loadMore() }
    if (total == 0 && favorites && minRating == null && genre == null && decade == null) {
        Text(t("No favourites here yet. Tap the heart on a song, album or artist to add it."), Modifier.padding(sidePadding), color = MaterialTheme.colorScheme.onSurfaceVariant); return
    }
    if (total == 0 && (favorites || minRating != null || genre != null || decade != null)) { Text(t("Nothing matches these filters."), Modifier.padding(sidePadding), color = MaterialTheme.colorScheme.onSurfaceVariant); return }
    if (total == 0 && minRating != null) { Text(t("Nothing rated 4★ or more yet."), Modifier.padding(sidePadding), color = MaterialTheme.colorScheme.onSurfaceVariant); return }
    if (total == 0) { Text(t("Nothing here yet."), Modifier.padding(sidePadding), color = MaterialTheme.colorScheme.onSurfaceVariant); return }
    if (kind == MusicBrowse.Songs) {
        LazyColumn(contentPadding = PaddingValues(bottom = 16.dp)) {
            itemsIndexed(items, key = { _, it -> it.id }) { i, track ->
                if (i >= items.size - 30) LaunchedEffect(i) { loadMore() }
                val inRow = rememberInRowFocus()
                ListItem(
                    headlineContent = { Text(track.title, maxLines = 2, overflow = TextOverflow.Ellipsis) },
                    supportingContent = { Text(subtitleFor(track), maxLines = 1, overflow = TextOverflow.Ellipsis) },
                    leadingContent = { Artwork(marquee.imageUrl(track.images?.poster, 120), track.title, Shape.Square, Modifier.width(44.dp)) },
                    trailingContent = {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            app.marquee.ui.FavoriteButton(track, Modifier.inRowFirst(inRow), small = true)
                            TrackRating(track)
                            TrackRadioButton(track)
                        }
                    },
                    colors = ListItemDefaults.colors(containerColor = MaterialTheme.colorScheme.background),
                    modifier = Modifier.initialFocus(first(i, track.id)).rowFocus(inRow).focusCard({ opened = track.id; music.play(items.toList(), i, source = t("Songs")) }),
                )
            }
        }
    } else {
        val min = if (marquee.isTv) 130.dp else 110.dp
        LazyVerticalGrid(GridCells.Adaptive(min), contentPadding = PaddingValues(sidePadding), horizontalArrangement = Arrangement.spacedBy(14.dp),
            verticalArrangement = Arrangement.spacedBy(18.dp)) {
            itemsIndexed(items, key = { _, it -> it.id }) { i, it ->
                if (i >= items.size - 30) LaunchedEffect(i) { loadMore() }
                PosterCard(it, marquee.imageUrl(it.images?.poster, 240), min, { opened = it.id; openItem(nav, it) }, autoFocus = first(i, it.id),
                    showRating = sort == MusicSort.MyRating || minRating != null, actions = app.marquee.ui.tileActions(it))
            }
        }
    }
}

/** A filter chip ("Genre", "Decade") with a menu of the library's values; "Any" clears it. */
@Composable
private fun FacetChip(label: String, any: String, selected: String?, options: List<Pair<String, String>>, onPick: (String?) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box {
        FilterChip(selected != null, { open = true }, { Text(selected ?: label, maxLines = 1) }, Modifier.focusRing(RoundedCornerShape(8.dp)).semantics { contentDescription = t("{label} filter", "label" to label) },
            trailingIcon = { Icon(Icons.Filled.KeyboardArrowDown, null, Modifier.size(18.dp)) })
        androidx.compose.material3.DropdownMenu(open, { open = false }) {
            androidx.compose.material3.DropdownMenuItem({ Text(any) }, { onPick(null); open = false })
            options.forEach { (value, text) -> androidx.compose.material3.DropdownMenuItem({ Text(text) }, { onPick(value); open = false }) }
        }
    }
}

/**
 * Favourites: the person's favourite songs, albums and artists (the heart, USER-12), newest
 * first, or what they rated 4★ or more. Favourite songs play or shuffle as a list.
 */
@Composable
private fun FavoritesPage(nav: NavHostController, libraryId: Long) {
    var kind by rememberSaveable { mutableStateOf(ItemType.TRACK.value) }
    var rated by rememberSaveable { mutableStateOf(false) }
    val kinds = listOf(ItemType.TRACK to t("Songs"), ItemType.ALBUM to t("Albums"), ItemType.ARTIST to t("Artists"))
    LazyRow(Modifier.semantics { contentDescription = t("Favourites type") }, contentPadding = PaddingValues(horizontal = sidePadding, vertical = 8.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        item {
            FilterChip(!rated, { rated = false }, { Text(t("Favourites"), maxLines = 1) }, Modifier.focusRing(RoundedCornerShape(8.dp)),
                leadingIcon = { Icon(Icons.Filled.Favorite, null, Modifier.size(18.dp), tint = Gold) })
        }
        item {
            FilterChip(rated, { rated = true }, { Text(t("Rated 4★+"), maxLines = 1) }, Modifier.focusRing(RoundedCornerShape(8.dp)),
                leadingIcon = { Icon(Icons.Filled.Star, null, Modifier.size(18.dp), tint = Gold) })
        }
        items(kinds) { (type, label) ->
            FilterChip(kind == type.value, { kind = type.value }, { Text(label, maxLines = 1) }, Modifier.focusRing(RoundedCornerShape(8.dp)))
        }
    }
    val type = kinds.first { it.first.value == kind }.first
    androidx.compose.runtime.key(kind, rated) { FavoritesList(nav, libraryId, type, rated) }
}

@Composable
private fun FavoritesList(nav: NavHostController, libraryId: Long, type: ItemType, rated: Boolean) {
    val marquee = LocalMarquee.current
    val music = LocalMusic.current
    val list by produceState<Result<List<ItemSummary>>?>(null, libraryId, type, rated) {
        value = withContext(Dispatchers.IO) {
            runCatching {
                if (rated) marquee.items.listLibraryItems(libraryId, type, SortListLibraryItems._MY_RATING, limit = 500, minMyRating = FAVORITE_RATING).items
                else marquee.items.listLibraryItems(libraryId, type, SortListLibraryItems._FAVORITED, limit = 500, favorites = true).items
            }
        }
    }
    val source = if (rated) t("Rated 4★+") else t("Favourite songs")
    val l = list ?: return Box(Modifier.fillMaxWidth().padding(24.dp), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
    val items = l.getOrElse { Text(t("Couldn't load favourites: {error}", "error" to serverMessage(it)), Modifier.padding(sidePadding), color = MaterialTheme.colorScheme.error); return }
    if (items.isEmpty()) {
        Text(when {
            rated && type == ItemType.TRACK -> t("Nothing here yet. Songs you rate 4 stars or more show up here; rate them with the stars on their page or in Now Playing.")
            rated && type == ItemType.ALBUM -> t("Nothing here yet. Albums you rate 4 stars or more show up here; rate them with the stars on their page or in Now Playing.")
            rated -> t("Nothing here yet. Artists you rate 4 stars or more show up here; rate them with the stars on their page or in Now Playing.")
            type == ItemType.TRACK -> t("Nothing here yet. Songs you heart show up here; tap the heart on a page, a song or in Now Playing.")
            type == ItemType.ALBUM -> t("Nothing here yet. Albums you heart show up here; tap the heart on a page, a song or in Now Playing.")
            else -> t("Nothing here yet. Artists you heart show up here; tap the heart on a page, a song or in Now Playing.")
        },
            Modifier.padding(sidePadding), color = MaterialTheme.colorScheme.onSurfaceVariant)
        return
    }
    if (type == ItemType.TRACK) {
        LazyColumn(Modifier.semantics { contentDescription = t("Favourite songs") }, contentPadding = PaddingValues(bottom = 16.dp)) {
            item {
                Row(Modifier.padding(horizontal = sidePadding, vertical = 4.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    Button({ music.play(items, 0, source = source) }, Modifier.focusRing().initialFocus(marquee.isTv)) {
                        Icon(Icons.Filled.PlayArrow, null); Text(t("Play"), Modifier.padding(start = 6.dp), maxLines = 1, softWrap = false)
                    }
                    OutlinedButton({ music.play(items.shuffled(), 0, source = source) }, Modifier.focusRing()) {
                        Icon(Icons.Filled.Shuffle, null); Text(t("Shuffle"), Modifier.padding(start = 6.dp), maxLines = 1, softWrap = false)
                    }
                }
            }
            itemsIndexed(items, key = { _, it -> it.id }) { i, track ->
                val inRow = rememberInRowFocus()
                ListItem(
                    headlineContent = { Text(track.title, maxLines = 2, overflow = TextOverflow.Ellipsis) },
                    supportingContent = { Text(subtitleFor(track), maxLines = 1, overflow = TextOverflow.Ellipsis) },
                    leadingContent = { Artwork(marquee.imageUrl(track.images?.poster, 120), track.title, Shape.Square, Modifier.width(44.dp)) },
                    trailingContent = {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            // A narrow phone keeps its room for the title.
                            if (marquee.isTv || LocalConfiguration.current.screenWidthDp >= 400) app.marquee.ui.CommunityScore(track.communityRating, Modifier.padding(end = 4.dp))
                            app.marquee.ui.FavoriteButton(track, Modifier.inRowFirst(inRow), small = true)
                            TrackRating(track)
                            TrackRadioButton(track)
                        }
                    },
                    colors = ListItemDefaults.colors(containerColor = MaterialTheme.colorScheme.background),
                    modifier = Modifier.rowFocus(inRow).focusCard({ music.play(items, i, source = source) }),
                )
            }
        }
    } else {
        val min = if (marquee.isTv) 130.dp else 110.dp
        LazyVerticalGrid(GridCells.Adaptive(min), contentPadding = PaddingValues(sidePadding), horizontalArrangement = Arrangement.spacedBy(14.dp),
            verticalArrangement = Arrangement.spacedBy(18.dp)) {
            itemsIndexed(items, key = { _, it -> it.id }) { i, it ->
                PosterCard(it, marquee.imageUrl(it.images?.poster, 240), min, { openItem(nav, it) }, autoFocus = marquee.isTv && i == 0, showRating = rated,
                    actions = app.marquee.ui.tileActions(it))
            }
        }
    }
}

@Composable
private fun GenreList(nav: NavHostController, libraryId: Long) {
    val marquee = LocalMarquee.current
    var byCount by rememberSaveable { mutableStateOf(false) }
    val genres by produceState<List<app.marquee.api.models.Facet>?>(null, libraryId) {
        value = withContext(Dispatchers.IO) { runCatching { marquee.items.libraryFilters(libraryId, ItemType.ALBUM).genres }.getOrDefault(emptyList()) }
    }
    val g = genres ?: return Box(Modifier.fillMaxWidth().padding(24.dp), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
    Row(Modifier.padding(horizontal = sidePadding, vertical = 8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        FilterChip(!byCount, { byCount = false }, { Text(t("Name")) }, Modifier.focusRing(RoundedCornerShape(8.dp)))
        FilterChip(byCount, { byCount = true }, { Text(t("Most albums")) }, Modifier.focusRing(RoundedCornerShape(8.dp)))
    }
    if (g.isEmpty()) { Text(t("No genres yet."), Modifier.padding(sidePadding), color = MaterialTheme.colorScheme.onSurfaceVariant); return }
    val sorted = if (byCount) g.sortedByDescending { it.count } else g.sortedBy { it.value.lowercase() }
    LazyColumn(contentPadding = PaddingValues(bottom = 16.dp)) {
        itemsIndexed(sorted, key = { _, it -> it.value }) { i, f ->
            ListItem(
                headlineContent = { Text(f.value) },
                supportingContent = { Text(tn("{count} album", "{count} albums", f.count)) },
                trailingContent = { Icon(Icons.Filled.ChevronRight, null) },
                colors = ListItemDefaults.colors(containerColor = MaterialTheme.colorScheme.background),
                modifier = Modifier.initialFocus(marquee.isTv && i == 0).focusCard({ nav.navigate("browse/$libraryId/style/${android.net.Uri.encode(f.value)}") }),
            )
            HorizontalDivider()
        }
    }
}

/** Moods and styles (MUSIC-18), each opening its page. */
@Composable
private fun MoodsPage(nav: NavHostController, libraryId: Long) {
    val d = rememberMusicDiscoverData(libraryId) ?: return Box(Modifier.fillMaxWidth().padding(24.dp), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
    LazyColumn(contentPadding = PaddingValues(vertical = 12.dp)) {
        item { MoodStyleTiles(d.styles, PaddingValues(horizontal = sidePadding, vertical = 6.dp)) { kind, name -> nav.navigate("browse/$libraryId/$kind/${android.net.Uri.encode(name)}") } }
    }
}

/** A radio for each decade in the library. */
@Composable
private fun DecadesPage(libraryId: Long) {
    val marquee = LocalMarquee.current
    val music = LocalMusic.current
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val d = rememberMusicDiscoverData(libraryId) ?: return Box(Modifier.fillMaxWidth().padding(24.dp), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
    LazyColumn(contentPadding = PaddingValues(vertical = 8.dp)) {
        itemsIndexed(d.decades) { i, dec ->
            ListItem(
                headlineContent = { Text(t("{decade}s", "decade" to dec)) },
                supportingContent = { Text(t("Radio")) },
                leadingContent = { Icon(Icons.Filled.Radio, null, tint = Gold) },
                colors = ListItemDefaults.colors(containerColor = MaterialTheme.colorScheme.background),
                modifier = Modifier.initialFocus(marquee.isTv && i == 0).focusCard({
                    scope.launch {
                        runCatching { music.startRadio(RadioRequest(RadioRequest.Seed.DECADE, value = dec, libraryId = libraryId)) }
                            .onFailure { app.marquee.ui.toast(context, serverMessage(it, t("Couldn't start the radio")), long = true) }
                    }
                }),
            )
            HorizontalDivider()
        }
    }
}
