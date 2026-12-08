package app.marquee.ui

import app.marquee.i18n.tk
import app.marquee.i18n.tn
import app.marquee.i18n.t
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.ui.draw.clip
import androidx.compose.foundation.background
import androidx.compose.material.icons.filled.Groups
import androidx.compose.material.icons.filled.Favorite
import androidx.compose.material.icons.filled.CloudUpload
import androidx.compose.material.icons.filled.LiveTv
import androidx.compose.material.icons.filled.Movie
import androidx.compose.material.icons.filled.Tv
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.RemoveCircleOutline
import androidx.compose.material.icons.filled.Share
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.TextButton
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Animation
import androidx.compose.material.icons.filled.LibraryMusic
import androidx.compose.material.icons.filled.LocalMovies
import androidx.compose.material.icons.filled.OndemandVideo
import androidx.compose.material.icons.filled.Photo
import androidx.compose.material.icons.filled.VideoLibrary
import androidx.compose.material.icons.filled.Equalizer
import androidx.compose.material.icons.filled.Explore
import androidx.compose.material.icons.filled.DownloadDone
import androidx.compose.material.icons.filled.Download
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Shuffle
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.grid.GridCells
import app.marquee.api.models.LibraryType
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.itemsIndexed
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ChevronRight
import androidx.compose.material.icons.filled.DriveFileMove
import androidx.compose.material.icons.filled.Folder
import androidx.compose.material.icons.filled.CreateNewFolder
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.CallMerge
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.FilterChip
import androidx.compose.material.icons.filled.Star
import androidx.compose.material.icons.filled.AutoAwesome
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.foundation.layout.size
import androidx.compose.material3.ListItem
import androidx.compose.material3.ListItemDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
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
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.navigation.NavHostController
import app.marquee.api.models.HomeEntry
import app.marquee.api.models.Hub
import app.marquee.api.models.ItemSummary
import app.marquee.api.models.ItemType
import app.marquee.api.models.Library
import app.marquee.api.models.PlaylistKind
import app.marquee.api.models.SearchResults
import app.marquee.core.allPlaylistEntries
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** Opens an item: videos in progress play, everything else shows its page. */
fun openItem(nav: NavHostController, item: ItemSummary, play: Boolean = false) {
    if (play && (item.type == ItemType.MOVIE || item.type == ItemType.EPISODE || item.type == ItemType.VIDEO)) nav.navigate("player/${item.id}")
    else nav.navigate("item/${item.id}")
}

@Composable
fun HomeScreen(nav: NavHostController) {
    val marquee = LocalMarquee.current
    val connection by marquee.connection.collectAsState()
    val me by marquee.me.collectAsState()
    val offline by marquee.offline.collectAsState()
    val museOn by marquee.muse.collectAsState()
    var groups by remember { mutableStateOf(emptyList<app.marquee.api.models.WatchGroup>()) }
    LaunchedEffect(connection) {
        while (true) {
            groups = withContext(Dispatchers.IO) { runCatching { marquee.syncplay.listWatchGroups() }.getOrDefault(emptyList()) }
                .filter { g -> g.members.none { it.userId == me?.id } }
            kotlinx.coroutines.delay(15_000)
        }
    }
    // Reloads after watched marks or a removal from Continue Watching (USER-6), keeping the rows shown meanwhile.
    val changes by marquee.watch.changes.collectAsState()
    // And after a favourite changed, for the Your Favourites row (USER-12).
    val favoriteChanges by marquee.favorites.changes.collectAsState()
    // Removed from Continue Watching: gone at once, until the row reloads.
    val removed = remember { mutableStateListOf<String>() }
    // Kept while Home is on the back stack: coming back shows the same rows at once (refreshed in place), so it keeps its place.
    val hubsState = rememberCached("home-hubs") { mutableStateOf<Result<List<Hub>>?>(null) }
    val hubs by hubsState
    var opened by rememberLastOpened("home")
    // A Continue Watching tile opened last (its key: films and episodes on demand have no item id), for the D-pad's return.
    var openedKey by rememberCached("home:openedKey") { mutableStateOf<String?>(null) }
    // Films and episodes on demand report where they stopped as their player closes.
    val vodChanged by VodChanges.version.collectAsState()
    // Watch on VOD's title opens VOD Movies while it's listed.
    val vodMovies by marquee.vodMovies.collectAsState()
    LaunchedEffect(connection, changes, vodChanged, favoriteChanges) {
        val fresh = withContext(Dispatchers.IO) { runCatching { marquee.hubs.homeHubs(vod = true, mixed = true) } }
        if (fresh.isSuccess || hubsState.value?.isSuccess != true) { hubsState.value = fresh; if (fresh.isSuccess) removed.clear() }
    }
    val cardWidth = if (marquee.isTv) 130.dp else 120.dp
    when (val h = hubs) {
        null -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
        else -> LazyColumn(contentPadding = PaddingValues(vertical = 20.dp), verticalArrangement = Arrangement.spacedBy(26.dp)) {
            item {
                Column {
                    // Phones and tablets: who's watching, top left (TV has it at the top of the side menu).
                    if (!marquee.isTv) ProfileButton(nav, modifier = Modifier.padding(start = sidePadding - 4.dp, bottom = 8.dp))
                    Row(Modifier.padding(horizontal = sidePadding).fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        Text(t("Home"), Modifier.weight(1f), style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.Bold)
                        // Muse: describe what to watch (USER-15).
                        if (!offline && museOn) IconButton({ nav.navigate("muse") }, Modifier.focusRing()) { Icon(Icons.Filled.AutoAwesome, "Muse", tint = Gold) }
                        // Rows: order, hide and pinned collections and playlists (USER-12).
                        if (!offline) androidx.compose.material3.TextButton({ nav.navigate("edithome") }, Modifier.focusRing()) {
                            Icon(Icons.Filled.Edit, null)
                            Text(t("Edit Home"), Modifier.padding(start = 6.dp))
                        }
                    }
                }
            }
            // Others watching together, to join (SYNC-1).
            items(groups, key = { "g" + it.id }) { g ->
                Row(Modifier.padding(horizontal = sidePadding).fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(Gold.copy(alpha = 0.12f))
                    .focusCard({ nav.navigate("player/${g.itemId}?group=${g.id}") }, RoundedCornerShape(12.dp)).semantics { contentDescription = t("Join {title}", "title" to g.title) }
                    .padding(14.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    Icon(Icons.Filled.Groups, null, tint = Gold)
                    Column(Modifier.weight(1f)) {
                        Text(g.title, fontWeight = FontWeight.SemiBold, maxLines = 1)
                        Text(tn("{names} is watching together", "{names} are watching together", g.members.size, "names" to g.members.joinToString { it.name }), style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1)
                    }
                    Text(t("Join"), color = Gold, fontWeight = FontWeight.Bold)
                }
            }
            marquee.lastError?.let { e ->
                item {
                    Column(Modifier.padding(horizontal = sidePadding), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text(e, color = MaterialTheme.colorScheme.error)
                        Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                            // Back on the network (or Tailscale) without waiting for the app to notice.
                            var retrying by remember { mutableStateOf(false) }
                            Button({ retrying = true; marquee.scope.launch { runCatching { marquee.reconnect() }; retrying = false } },
                                Modifier.focusRing().initialFocus(marquee.isTv), enabled = !retrying) { Text(if (retrying) t("Trying…") else t("Try again")) }
                            if (!marquee.isTv) OutlinedButton({ nav.navigate("downloads") }, Modifier.focusRing()) { Text(t("Open Downloads")) }
                        }
                    }
                }
            }
            if (!offline) h.exceptionOrNull()?.let { e -> item { Text(t("Couldn't load: {error}", "error" to serverMessage(e)), Modifier.padding(horizontal = sidePadding), color = MaterialTheme.colorScheme.error) } }
            itemsIndexed(h.getOrDefault(emptyList()), key = { _, it -> it.id }) { hi, hub ->
                val first = opened == null && openedKey == null && hi == 0
                // Every row's See all (USER-12): its page; on TV the D-pad comes back to its tile.
                val seeAllKey = "seeall:${hub.id}"
                val seeAllFocus = openedKey == seeAllKey
                val seeAll = { openedKey = seeAllKey; opened = null; nav.navigate(HomeRows.seeAllRoute(hub.id)) }
                // Continue Watching: library titles and films and episodes on demand together, with See all (LIVE-6).
                if (hub.id == CONTINUE_HUB) {
                    ContinueRow(nav, hub, removed, cardWidth * 1.6f, focusFirst = first, openedKey = openedKey?.takeIf { it != seeAllKey },
                        onOpen = { k -> openedKey = k; opened = null }, onRemoved = { k -> removed.add(k) },
                        seeAllFocus = seeAllFocus, onSeeAll = { openedKey = seeAllKey; opened = null })
                    return@itemsIndexed
                }
                // Suggestion rows with films and series on demand mixed in (Recommended, holidays, Top Rated, genres…).
                hub.mixedEntries?.let { entries ->
                    MixedRow(nav, hub, entries, cardWidth, focusFirst = first, opened = opened, openedKey = openedKey,
                        onOpenItem = { id -> opened = id; openedKey = null }, onOpenVod = { k -> openedKey = "vodsug:$k"; opened = null },
                        onSeeAll = seeAll, seeAllFocus = seeAllFocus)
                    return@itemsIndexed
                }
                // Watch on VOD: films and series on demand picked for this person (LIVE-6, USER-16), hidden when empty.
                // Older servers only: asking for mixed rows leaves it out.
                hub.vodEntries?.let { vod ->
                    VodSuggestionRow(nav, hub.title, vod, autoFocusKey = openedKey?.takeIf { it.startsWith("vodsug:") }?.removePrefix("vodsug:")
                        ?: if (first) vod.firstOrNull()?.key else null,
                        onTitle = if (vodMovies) ({ nav.navigate("vod") }) else null,
                        onOpen = { k -> openedKey = "vodsug:$k"; opened = null })
                    return@itemsIndexed
                }
                val rowItems = hub.items.filter { "item:${it.id}" !in removed }
                if (rowItems.isEmpty()) return@itemsIndexed
                Shelf(hub.title, rowItems, sidePadding, onSeeAll = seeAll, seeAllTileHeight = cardWidth / shapeFor(rowItems.first()).ratio,
                    seeAllFocus = seeAllFocus) { i, it ->
                    PosterCard(it, marquee.imageUrl(it.images?.poster, 300), cardWidth, { opened = it.id; openedKey = null; openItem(nav, it) },
                        shape = shapeFor(it), autoFocus = marquee.isTv && (if (opened != null) it.id == opened else first && i == 0),
                        actions = tileActions(it, nav = nav, suggestion = HomeRows.isSuggestion(hub.id), onRemoved = { id -> removed.add("item:$id") }))
                }
            }
        }
    }
}

/**
 * A Home row of library titles and films and series on demand together, best first: library
 * tiles open the item, VOD ones (marked with a VOD pill) the film's or show's page, with Not
 * interested in their menu. Nothing when every entry is gone.
 */
@Composable
private fun MixedRow(nav: NavHostController, hub: Hub, entries: List<HomeEntry>, cardWidth: androidx.compose.ui.unit.Dp, focusFirst: Boolean,
    opened: Long?, openedKey: String?, onOpenItem: (Long) -> Unit, onOpenVod: (String) -> Unit, onSeeAll: () -> Unit, seeAllFocus: Boolean) {
    val marquee = LocalMarquee.current
    val context = androidx.compose.ui.platform.LocalContext.current
    val hidden = remember { mutableStateListOf<String>() }
    val shown = entries.filter { e ->
        e.key !in hidden && when (e.kind) {
            HomeEntry.Kind.ITEM -> e.item != null
            HomeEntry.Kind.VOD -> e.vod?.let(::vodRoute) != null
        }
    }
    if (shown.isEmpty()) return
    val vodOpened = openedKey?.takeIf { it.startsWith("vodsug:") }?.removePrefix("vodsug:")
    Shelf(hub.title, shown, sidePadding, onSeeAll = onSeeAll, seeAllTileHeight = cardWidth / Shape.Poster.ratio, seeAllFocus = seeAllFocus) { i, e ->
        val focus = marquee.isTv && when {
            opened != null -> e.item?.id == opened
            vodOpened != null -> e.vod?.key == vodOpened
            else -> focusFirst && i == 0
        }
        val item = e.item
        val vod = e.vod
        if (item != null) PosterCard(item, marquee.imageUrl(item.images?.poster, 300), cardWidth, { onOpenItem(item.id); openItem(nav, item) },
            shape = shapeFor(item), autoFocus = focus,
            actions = tileActions(item, nav = nav, suggestion = HomeRows.isSuggestion(hub.id), onRemoved = { hidden.add(e.key) }))
        else if (vod != null) VodSuggestionTile(nav, vod, cardWidth, autoFocus = focus, badge = true, watchlist = hub.id == "watchlist",
            onOpen = { onOpenVod(vod.key) }) {
            if (hub.id == "watchlist") removeVodFromWatchlist(marquee, context, vod, onRemoved = { hidden.add(e.key) }, onFailed = { hidden.remove(e.key) })
            else hideVodSuggestion(marquee, context, vod, onHidden = { hidden.add(e.key) }, onFailed = { hidden.remove(e.key) })
        }
    }
}

@Composable
fun LibrariesScreen(nav: NavHostController) {
    val marquee = LocalMarquee.current
    // Only while Live TV has channels this profile may watch (LIVE-1); checked again on opening.
    val liveOn by marquee.liveTv.collectAsState()
    // VOD (LIVE-6): VOD Movies and VOD Shows, listed after Live TV (or in its place).
    val vodMovies by marquee.vodMovies.collectAsState()
    val vodShows by marquee.vodShows.collectAsState()
    LaunchedEffect(Unit) { marquee.refreshLiveTv() }
    val requests by produceState<app.marquee.api.models.RequestsStatus?>(null) {
        value = withContext(Dispatchers.IO) { runCatching { marquee.requests.requestsStatus() }.getOrNull() }
    }
    val libs by produceState<List<Library>?>(null) { value = withContext(Dispatchers.IO) { runCatching { marquee.libraries.listLibraries() }.getOrDefault(emptyList()) } }
    // TV: the entry last opened has the focus on coming back (the first library before that).
    var opened by rememberCached("libraries:opened") { mutableStateOf<String?>(null) }
    @Composable fun entry(route: String, first: Boolean = false) = Modifier.initialFocus(marquee.isTv && (opened == route || (opened == null && first)))
        .focusCard({ opened = route; nav.navigate(route) })
    LazyColumn(contentPadding = PaddingValues(vertical = 16.dp)) {
        item { Text(t("Libraries"), Modifier.padding(horizontal = sidePadding, vertical = 8.dp), style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.Bold) }
        // Discover (REQ-1) when this person may request titles.
        if (requests?.enabled == true && requests?.canRequest == true) item {
            ListItem(
                headlineContent = { Text(t("Discover")) },
                supportingContent = { Text(t("Find and request movies and shows")) },
                leadingContent = { Icon(Icons.Filled.Explore, null) },
                trailingContent = { Icon(Icons.Filled.ChevronRight, null) },
                colors = ListItemDefaults.colors(containerColor = MaterialTheme.colorScheme.background),
                modifier = entry("discover"),
            )
            HorizontalDivider()
        }
        // Phones and tablets keep downloads; TVs stream.
        if (!marquee.isTv) item {
            ListItem(
                headlineContent = { Text(t("Downloads")) },
                supportingContent = { Text(t("On this device")) },
                leadingContent = { Icon(Icons.Filled.DownloadDone, null) },
                trailingContent = { Icon(Icons.Filled.ChevronRight, null) },
                colors = ListItemDefaults.colors(containerColor = MaterialTheme.colorScheme.background),
                modifier = entry("downloads"),
            )
            HorizontalDivider()
        }
        itemsIndexed(libs ?: emptyList(), key = { _, it -> it.id }) { i, lib ->
            ListItem(
                headlineContent = { Text(lib.name) },
                supportingContent = { Text(libraryCount(lib.type, lib.itemCount)) },
                leadingContent = { Icon(libraryIcon(lib.type), null) },
                trailingContent = { Icon(Icons.Filled.ChevronRight, null) },
                colors = ListItemDefaults.colors(containerColor = MaterialTheme.colorScheme.background),
                modifier = entry("library/${lib.id}", first = i == 0),
            )
            HorizontalDivider()
        }
        // Live TV sits with the libraries (not a tab of its own), once it's set up.
        if (liveOn) item(key = "livetv") {
            ListItem(
                headlineContent = { Text(t("Live TV")) },
                supportingContent = { Text(t("Guide, channels and recordings")) },
                leadingContent = { Icon(Icons.Filled.LiveTv, null) },
                trailingContent = { Icon(Icons.Filled.ChevronRight, null) },
                colors = ListItemDefaults.colors(containerColor = MaterialTheme.colorScheme.background),
                modifier = entry("livetv"),
            )
            HorizontalDivider()
        }
        // VOD (LIVE-6): VOD Movies and VOD Shows, pages of their own right after Live TV, each while it has something.
        if (vodMovies) item(key = "vod") {
            ListItem(
                headlineContent = { Text(t("VOD Movies")) },
                supportingContent = { Text(t("Movies on demand")) },
                leadingContent = { Icon(Icons.Filled.Movie, null) },
                trailingContent = { Icon(Icons.Filled.ChevronRight, null) },
                colors = ListItemDefaults.colors(containerColor = MaterialTheme.colorScheme.background),
                modifier = entry("vod"),
            )
            HorizontalDivider()
        }
        if (vodShows) item(key = "vodshows") {
            ListItem(
                headlineContent = { Text(t("VOD Shows")) },
                supportingContent = { Text(t("Shows on demand")) },
                leadingContent = { Icon(Icons.Filled.OndemandVideo, null) },
                trailingContent = { Icon(Icons.Filled.ChevronRight, null) },
                colors = ListItemDefaults.colors(containerColor = MaterialTheme.colorScheme.background),
                modifier = entry("vodshows"),
            )
            HorizontalDivider()
        }
    }
}

/** A library's size in what it holds: "303 movies", "1 show", "10 artists". */
internal fun libraryCount(type: LibraryType, count: Int): String = when (type) {
    LibraryType.MOVIES -> tn("{count} movie", "{count} movies", count)
    LibraryType.SHOWS, LibraryType.ANIME -> tn("{count} show", "{count} shows", count)
    LibraryType.MUSIC -> tn("{count} artist", "{count} artists", count)
    LibraryType.VIDEOS -> tn("{count} video", "{count} videos", count)
    LibraryType.PHOTOS -> tn("{count} photo", "{count} photos", count)
}

/** A search result group's heading: "Movies", "Tracks"… */
private fun searchGroupTitle(type: ItemType) = when (type) {
    ItemType.MOVIE -> t("Movies")
    ItemType.SHOW -> t("Shows")
    ItemType.SEASON -> t("Seasons")
    ItemType.EPISODE -> t("Episodes")
    ItemType.ARTIST -> t("Artists")
    ItemType.ALBUM -> t("Albums")
    ItemType.TRACK -> t("Tracks")
    ItemType.VIDEO -> t("Videos")
    ItemType.COLLECTION -> t("Collections")
}

private fun libraryIcon(type: LibraryType) = when (type) {
    LibraryType.MOVIES -> Icons.Filled.LocalMovies
    LibraryType.SHOWS -> Icons.Filled.Tv
    LibraryType.ANIME -> Icons.Filled.Animation
    LibraryType.MUSIC -> Icons.Filled.LibraryMusic
    LibraryType.VIDEOS -> Icons.Filled.VideoLibrary
    LibraryType.PHOTOS -> Icons.Filled.Photo
}

/** A library grid's sort (the same choices as the Apple apps', less Random). */
enum class LibrarySort(val label: String, val api: app.marquee.api.apis.ItemsApi.SortListLibraryItems, val key: String) {
    Title(tk("Title"), app.marquee.api.apis.ItemsApi.SortListLibraryItems.TITLE, "title"),
    Added(tk("Recently added"), app.marquee.api.apis.ItemsApi.SortListLibraryItems._ADDED, "added"),
    Released(tk("Release date"), app.marquee.api.apis.ItemsApi.SortListLibraryItems._RELEASED, "released"),
    Rating(tk("Rating"), app.marquee.api.apis.ItemsApi.SortListLibraryItems._RATING, "rating"),
    MyRating(tk("My rating"), app.marquee.api.apis.ItemsApi.SortListLibraryItems._MY_RATING, "myRating"),
    Favorited(tk("Date favourited"), app.marquee.api.apis.ItemsApi.SortListLibraryItems._FAVORITED, "favorited"),
    Viewed(tk("Last watched"), app.marquee.api.apis.ItemsApi.SortListLibraryItems._VIEWED, "viewed");

    companion object {
        fun of(key: String?) = entries.firstOrNull { it.key == key } ?: Title
    }
}

/** A library's grid, a page at a time as you scroll. */
@Composable
fun LibraryScreen(nav: NavHostController, libraryId: Long, initialSort: String? = null) {
    val marquee = LocalMarquee.current
    val museOn by marquee.muse.collectAsState()
    // Kept while the library is on the back stack, so coming back keeps its place in the grid.
    val items = rememberCached("library-$libraryId-items") { mutableStateListOf<ItemSummary>() }
    var total by rememberCached("library-$libraryId-total") { mutableIntStateOf(-1) }
    var loading by remember { mutableStateOf(false) }
    var library by rememberCached("library-$libraryId") { mutableStateOf<Library?>(null) }
    var opened by rememberLastOpened("library-$libraryId")
    // Movie libraries also browse by collection (META-7); so does any video library that lets people keep their own (USER-23).
    var collections by rememberSaveable { mutableStateOf(false) }
    val personal = library?.let { it.type != LibraryType.MUSIC && it.type != LibraryType.PHOTOS && it.options.personalCollections == true } == true
    val context = androidx.compose.ui.platform.LocalContext.current
    // Bumped after a collection is made or an invitation answered, to load the person's collections again.
    var mineVersion by remember { mutableIntStateOf(0) }
    // The person's own collections of this library and those shared with them; loaded again on coming back from one.
    val loadedMine by cachedLoad("library-$libraryId-mine", mineVersion, personal) {
        if (!personal) null else withContext(Dispatchers.IO) { runCatching { marquee.playlists.listPlaylists(PlaylistKind.VIDEO, libraryId) }.getOrNull() }
    }
    val mine = if (personal) loadedMine ?: emptyList() else emptyList()
    // Collections of this library that people have shared with this person, to accept or decline.
    val loadedInvites by cachedLoad("library-$libraryId-invites", mineVersion, personal) {
        if (!personal) null else withContext(Dispatchers.IO) {
            runCatching { marquee.playlists.listPlaylistInvites().filter { it.kind == PlaylistKind.VIDEO && it.libraryId == libraryId } }.getOrNull()
        }
    }
    // Answered here: gone at once, before the lists come back from the server.
    val answered = remember { mutableStateListOf<Long>() }
    val invites = if (personal) (loadedInvites ?: emptyList()).filter { it.id !in answered } else emptyList()
    fun answer(p: app.marquee.api.models.Playlist, accept: Boolean) {
        answered.add(p.id)
        marquee.scope.launch {
            withContext(Dispatchers.IO) { runCatching { if (accept) marquee.playlists.acceptPlaylistShare(p.id) else marquee.playlists.removePlaylistShare(p.id) } }
                .onSuccess { mineVersion++ }
                .onFailure { answered.remove(p.id); toast(context, t("Couldn't answer “{title}”: {error}", "title" to p.title, "error" to serverMessage(it))) }
        }
    }
    var naming by remember { mutableStateOf(false) }
    // Sort by title, the person's own rating or when they favourited it; only what they rated
    // 4★ or more; only their favourites (the heart, USER-12).
    // Home's Recently Added and Recently Played rows open their library in that order (USER-12).
    var sort by rememberSaveable { mutableStateOf(LibrarySort.of(initialSort)) }
    val byMyRating = sort == LibrarySort.MyRating
    var fav by rememberSaveable { mutableStateOf(false) }
    var hearts by rememberSaveable { mutableStateOf(false) }
    var unwatched by rememberSaveable { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    // Bumped when the sort, filter or collections view changes, so a page still loading for the old one is dropped.
    var generation by rememberCached("library-$libraryId-generation") { mutableIntStateOf(0) }
    fun loadMore() {
        if (loading || (total >= 0 && items.size >= total)) return
        loading = true
        val gen = generation
        scope.launch {
            withContext(Dispatchers.IO) { runCatching { marquee.items.listLibraryItems(libraryId, if (collections) ItemType.COLLECTION else null,
                if (collections) app.marquee.api.apis.ItemsApi.SortListLibraryItems.TITLE else sort.api,
                offset = items.size, limit = 120, minMyRating = if (fav && !collections) app.marquee.music.FAVORITE_RATING else null,
                favorites = if (hearts && !collections) true else null,
                watch = if (unwatched && !collections) app.marquee.api.apis.ItemsApi.WatchListLibraryItems.UNWATCHED else null) } }
                .onSuccess { page -> if (gen == generation) { items.addAll(page.items.filter { n -> items.none { it.id == n.id } }); total = page.total } }
            if (gen == generation) loading = false
        }
    }
    fun reload() { generation++; loading = false; items.clear(); total = -1; loadMore() }
    LaunchedEffect(libraryId) {
        library = withContext(Dispatchers.IO) { runCatching { marquee.libraries.getLibrary(libraryId) }.getOrNull() } ?: library
        if (library?.type != LibraryType.MUSIC) loadMore()
    }
    val min = if (marquee.isTv) 130.dp else 110.dp
    // Music libraries open on an organised home; the full artist grid is its Artists page.
    library?.takeIf { it.type == LibraryType.MUSIC }?.let { app.marquee.music.MusicHome(nav, it); return }
    Column {
        Row(Modifier.padding(horizontal = sidePadding, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(library?.name ?: "", Modifier.weight(1f), style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.Bold)
            // Muse for movies and shows (USER-15).
            if (museOn && library?.type in listOf(LibraryType.MOVIES, LibraryType.SHOWS, LibraryType.ANIME)) IconButton({ nav.navigate("muse?lib=$libraryId") }, Modifier.focusRing()) {
                Icon(Icons.Filled.AutoAwesome, "Muse", tint = Gold)
            }
            if (library?.type == LibraryType.MOVIES || personal) listOf(false to t("All"), true to t("Collections")).forEach { (c, label) ->
                androidx.compose.material3.FilterChip(collections == c, {
                    if (collections != c) { collections = c; reload() }
                }, { Text(label) }, Modifier.focusRing(androidx.compose.foundation.shape.RoundedCornerShape(8.dp)))
            }
        }
        if (!collections) androidx.compose.foundation.lazy.LazyRow(Modifier.semantics { contentDescription = t("Sort and filter") },
            contentPadding = PaddingValues(horizontal = sidePadding), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            items(LibrarySort.entries) { o ->
                FilterChip(sort == o, { if (sort != o) { sort = o; reload() } }, { Text(t(o.label), maxLines = 1) }, Modifier.focusRing(androidx.compose.foundation.shape.RoundedCornerShape(8.dp)))
            }
            item {
                FilterChip(hearts, { hearts = !hearts; reload() }, { Text(t("Favourites"), maxLines = 1) }, Modifier.focusRing(androidx.compose.foundation.shape.RoundedCornerShape(8.dp)),
                    leadingIcon = { Icon(Icons.Filled.Favorite, null, Modifier.size(18.dp), tint = Gold) })
            }
            item {
                FilterChip(unwatched, { unwatched = !unwatched; reload() }, { Text(t("Unwatched"), maxLines = 1) }, Modifier.focusRing(androidx.compose.foundation.shape.RoundedCornerShape(8.dp)))
            }
            item {
                FilterChip(fav, { fav = !fav; reload() }, { Text(t("Rated 4★+"), maxLines = 1) }, Modifier.focusRing(androidx.compose.foundation.shape.RoundedCornerShape(8.dp)),
                    leadingIcon = { Icon(Icons.Filled.Star, null, Modifier.size(18.dp), tint = Gold) })
            }
        }
        // The library's own collections follow the person's: "Nothing here" only when there are neither.
        if (total == 0 && !(collections && personal && (loadedMine == null || mine.isNotEmpty()))) Text(when {
                collections -> if (personal) t("No collections yet. Choose New collection to start one.") else t("Nothing here yet.")
                listOf(hearts, fav, unwatched).count { it } > 1 -> t("Nothing matches these filters.")
                unwatched -> t("You've watched everything here.")
                hearts -> t("No favourites here yet. Tap the heart on a title to add it.")
                fav -> t("Nothing rated 4★ or more yet.")
                else -> t("Nothing here yet.")
            }, Modifier.padding(sidePadding),
            color = MaterialTheme.colorScheme.onSurfaceVariant)
        LazyVerticalGrid(GridCells.Adaptive(min), Modifier.semantics { contentDescription = t("Library items") }, contentPadding = PaddingValues(sidePadding),
            horizontalArrangement = Arrangement.spacedBy(14.dp), verticalArrangement = Arrangement.spacedBy(18.dp)) {
            items(invites.size, key = { "invite${invites[it].id}" }, span = { GridItemSpan(maxLineSpan) }) { i ->
                val p = invites[i]
                PlaylistInvite(p, focusFirst = false, onAccept = { answer(p, accept = true) }, onDecline = { answer(p, accept = false) }, inset = false)
            }
            // The person's own collections first (USER-23), then the library's; the two headings only when there are both.
            val both = mine.isNotEmpty() && items.isNotEmpty()
            if (collections && personal) {
                item(key = "mine", span = { GridItemSpan(maxLineSpan) }) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        if (both) Text(t("My Collections"), Modifier.weight(1f).semantics { heading() }, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
                        OutlinedButton({ naming = true }, Modifier.focusRing().initialFocus(marquee.isTv && opened == null && mine.isEmpty() && total == 0).testTag("newCollection")) {
                            Icon(Icons.Filled.Add, null); Text(t("New collection"), Modifier.padding(start = 6.dp), maxLines = 1, softWrap = false)
                        }
                    }
                }
                items(mine.size, key = { "mine${mine[it].id}" }) { i ->
                    val p = mine[i]
                    // Negative, apart from the library collections' ids.
                    CollectionCard(p, min, autoFocus = marquee.isTv && (if (opened != null) opened == -p.id else i == 0)) { opened = -p.id; nav.navigate("playlist/${p.id}") }
                }
                if (both) item(key = "theirs", span = { GridItemSpan(maxLineSpan) }) {
                    Text(t("Library collections"), Modifier.padding(top = 8.dp).semantics { heading() }, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
                }
            }
            itemsIndexed(items, key = { _, it -> it.id }) { i, it ->
                if (i >= items.size - 30) LaunchedEffect(i) { loadMore() }
                PosterCard(it, marquee.imageUrl(it.images?.poster, 240), min, { opened = it.id; openItem(nav, it) },
                    autoFocus = marquee.isTv && (if (opened != null) it.id == opened else i == 0 && !(collections && mine.isNotEmpty())),
                    showRating = byMyRating || fav, actions = tileActions(it, nav = nav))
            }
        }
    }
    if (naming) NewCollectionDialog(libraryId) { made -> naming = false; if (made != null) mineVersion++ }
}

/** The person's music playlists (opened from the music library): folders, invitations and Combine. Collections live in their video library (USER-23). */
@Composable
fun PlaylistsScreen(nav: NavHostController, folderId: Long? = null) {
    val marquee = LocalMarquee.current
    val context = androidx.compose.ui.platform.LocalContext.current
    // Bumped after an invitation is answered or a playlist is filed, to load the lists again.
    var version by remember { mutableIntStateOf(0) }
    val page = folderId?.let { "playlists-folder-$it" } ?: "playlists"
    // Kept while on the back stack, so coming back keeps the list's place.
    val loaded by cachedLoad(page, version) { withContext(Dispatchers.IO) { runCatching { marquee.playlists.listPlaylists(PlaylistKind.AUDIO) } } }
    val lists = loaded?.getOrNull() ?: emptyList()
    // The person's folders (MUSIC-28): those at the top level, then the playlists in none.
    val loadedFolders by cachedLoad("$page-folders", version) { withContext(Dispatchers.IO) { runCatching { marquee.playlists.listPlaylistFolders() }.getOrNull() } }
    val folders = loadedFolders ?: emptyList()
    val folder = folders.firstOrNull { it.id == folderId }
    // A playlist in a folder that's gone (or not loaded yet) shows at the top level.
    fun shownIn(p: app.marquee.api.models.Playlist) = p.folderId?.takeIf { id -> folders.any { it.id == id } }
    val shown = lists.filter { shownIn(it) == folderId }
    val shownFolders = if (folderId == null) folders else emptyList()
    // Playlists people have shared with this person (MUSIC-24), to accept or decline.
    val loadedInvites by cachedLoad("playlist-invites", version) {
        // A collection's invitation shows in its library.
        if (folderId != null) emptyList() else withContext(Dispatchers.IO) { runCatching { marquee.playlists.listPlaylistInvites().filter { it.kind == PlaylistKind.AUDIO } }.getOrNull() }
    }
    // Answered here: gone at once, before the lists come back from the server.
    val answered = remember { mutableStateListOf<Long>() }
    val invites = (loadedInvites ?: emptyList()).filter { it.id !in answered }
    fun answer(p: app.marquee.api.models.Playlist, accept: Boolean) {
        answered.add(p.id)
        marquee.scope.launch {
            withContext(Dispatchers.IO) { runCatching { if (accept) marquee.playlists.acceptPlaylistShare(p.id) else marquee.playlists.removePlaylistShare(p.id) } }
                .onSuccess { version++ }
                .onFailure { answered.remove(p.id); toast(context, t("Couldn't answer “{title}”: {error}", "title" to p.title, "error" to serverMessage(it))) }
        }
    }
    var naming by remember { mutableStateOf(false) }
    var renaming by remember { mutableStateOf(false) }
    var deleting by remember { mutableStateOf(false) }
    var combining by remember { mutableStateOf(false) }
    // The playlist whose folder menu is open.
    var filing by remember { mutableStateOf<Long?>(null) }
    var opened by rememberLastOpened(page)
    val first = shownFolders.firstOrNull()?.id ?: shown.firstOrNull()?.id
    LazyColumn(contentPadding = PaddingValues(vertical = 16.dp)) {
        item {
            Row(Modifier.fillMaxWidth().padding(horizontal = sidePadding, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Text(folder?.name ?: t("Playlists"), Modifier.weight(1f), style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.Bold, maxLines = 2)
                if (folder != null) {
                    OutlinedButton({ renaming = true }, Modifier.focusRing()) {
                        Icon(Icons.Filled.Edit, null); Text(t("Rename"), Modifier.padding(start = 6.dp), maxLines = 1, softWrap = false)
                    }
                    OutlinedButton({ deleting = true }, Modifier.focusRing()) {
                        Icon(Icons.Filled.Delete, null); Text(t("Delete"), Modifier.padding(start = 6.dp), maxLines = 1, softWrap = false)
                    }
                } else if (folderId == null) {
                    OutlinedButton({ naming = true }, Modifier.focusRing()) {
                        Icon(Icons.Filled.CreateNewFolder, null); Text(t("New folder"), Modifier.padding(start = 6.dp), maxLines = 1, softWrap = false)
                    }
                }
                // Combine two or more into one (MUSIC-29).
                if (lists.size >= 2) OutlinedButton({ combining = true }, Modifier.focusRing().testTag("combinePlaylists")) {
                    Icon(Icons.Filled.CallMerge, null); Text(t("Combine"), Modifier.padding(start = 6.dp), maxLines = 1, softWrap = false)
                }
            }
        }
        items(invites, key = { "invite${it.id}" }) { p ->
            val first = marquee.isTv && opened == null && p == invites.first()
            PlaylistInvite(p, first, { answer(p, accept = true) }, { answer(p, accept = false) })
        }
        // Loading, couldn't load, or none yet (not "No playlists yet" while they're on their way).
        when {
            loaded == null -> item { Box(Modifier.fillMaxWidth().padding(24.dp), contentAlignment = Alignment.Center) { CircularProgressIndicator() } }
            loaded?.isFailure == true -> item { Text(t("Couldn't load your playlists: {error}", "error" to serverMessage(loaded!!.exceptionOrNull()!!)), Modifier.padding(sidePadding), color = MaterialTheme.colorScheme.error) }
            folderId != null && loadedFolders != null && folder == null -> item { Text(t("This folder is gone."), Modifier.padding(sidePadding), color = MaterialTheme.colorScheme.onSurfaceVariant) }
            folderId != null && shown.isEmpty() -> item {
                Text(t("Nothing in this folder yet. Choose Folder on a playlist to put it here."), Modifier.padding(sidePadding), color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            lists.isEmpty() && folders.isEmpty() -> item {
                Text(t("No playlists yet. Choose Add to playlist on an album or song to start one."), Modifier.padding(sidePadding),
                    color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        items(shownFolders, key = { "folder${it.id}" }) { f ->
            val count = lists.count { it.folderId == f.id }
            ListItem(
                headlineContent = { Text(f.name) },
                supportingContent = { Text(tn("{count} playlist", "{count} playlists", count)) },
                leadingContent = {
                    Box(Modifier.size(56.dp).clip(RoundedCornerShape(6.dp)).background(MaterialTheme.colorScheme.surfaceVariant), contentAlignment = Alignment.Center) {
                        Icon(Icons.Filled.Folder, null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                },
                trailingContent = { Icon(Icons.Filled.ChevronRight, null) },
                colors = ListItemDefaults.colors(containerColor = MaterialTheme.colorScheme.background),
                modifier = Modifier.initialFocus(marquee.isTv && invites.isEmpty() && (if (opened != null) opened == -f.id else f.id == first))
                    .focusCard({ opened = -f.id; nav.navigate("playlists/folder/${f.id}") }),
            )
        }
        items(shown, key = { it.id }) { p ->
            ListItem(
                headlineContent = { Text(p.title) },
                supportingContent = { Text(listOfNotNull(tn("{count} track", "{count} tracks", p.itemCount), playlistSharing(p)).joinToString(" · ")) },
                leadingContent = { PlaylistMosaic(p, Modifier.size(56.dp)) },
                trailingContent = {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Box {
                            // TV: the D-pad can't reach it; holding OK on the row opens the same menu.
                            if (!marquee.isTv) IconButton({ filing = p.id }, Modifier.focusRing()) { Icon(Icons.Filled.DriveFileMove, t("Folder for {title}", "title" to p.title)) }
                            PlaylistFolderMenu(p, filing == p.id, { filing = null }) { version++ }
                        }
                        Icon(Icons.Filled.ChevronRight, null)
                    }
                },
                colors = ListItemDefaults.colors(containerColor = MaterialTheme.colorScheme.background),
                modifier = Modifier.initialFocus(marquee.isTv && invites.isEmpty() && (if (opened != null) opened == p.id else p.id == first))
                    .focusCard({ opened = p.id; nav.navigate("playlist/${p.id}") }, onLongClick = { filing = p.id }),
            )
        }
    }
    if (combining) CombinePlaylistsDialog(lists) { made ->
        combining = false
        if (made != null) { version++; toast(context, tn("“{title}” now has {count} song", "“{title}” now has {count} songs", made.itemCount, "title" to made.title)) }
    }
    if (naming) FolderNameDialog(t("New folder"), "", t("Create"), { naming = false }) { name ->
        withContext(Dispatchers.IO) { runCatching { marquee.playlists.createPlaylistFolder(app.marquee.api.models.PlaylistFolderUpdate(name)) } }.onSuccess { version++ }
    }
    if (renaming && folder != null) FolderNameDialog(t("Rename folder"), folder.name, t("Rename"), { renaming = false }) { name ->
        withContext(Dispatchers.IO) { runCatching { marquee.playlists.renamePlaylistFolder(folder.id, app.marquee.api.models.PlaylistFolderUpdate(name)) } }.onSuccess { version++ }
    }
    if (deleting && folder != null) AlertDialog(onDismissRequest = { deleting = false },
        title = { Text(t("Delete “{title}”?", "title" to folder.name)) },
        text = { Text(t("Its playlists aren't deleted: they go back to Playlists.")) },
        confirmButton = {
            TextButton({
                deleting = false
                marquee.scope.launch {
                    withContext(Dispatchers.IO) { runCatching { marquee.playlists.deletePlaylistFolder(folder.id) } }
                        .onSuccess { withContext(Dispatchers.Main) { nav.popBackStack() } }
                        .onFailure { toast(context, t("Couldn't delete the folder: {error}", "error" to serverMessage(it))) }
                }
            }, Modifier.focusRing()) { Text(t("Delete folder"), color = MaterialTheme.colorScheme.error) }
        },
        dismissButton = { TextButton({ deleting = false }, Modifier.focusRing()) { Text(t("Cancel")) } })
}

/** "Shared by Sam" on a playlist someone shared, "Shared with 2" on your own that you did; else nothing. */
internal fun playlistSharing(p: app.marquee.api.models.Playlist): String? = when {
    p.readOnly == true -> p.ownerName?.let { t("Shared by {name}", "name" to it) } ?: t("Shared with you")
    p.sharedWithAll == true -> t("Shared with everyone")
    (p.shareCount ?: 0) > 0 -> t("Shared with {count}", "count" to p.shareCount)
    else -> null
}

/**
 * An invitation at the top of Playlists, or of a video library for one of its collections: whose
 * it is, with Accept and Decline. [inset] off where the list around it already keeps to the sides.
 */
@OptIn(androidx.compose.foundation.layout.ExperimentalLayoutApi::class)
@Composable
private fun PlaylistInvite(p: app.marquee.api.models.Playlist, focusFirst: Boolean, onAccept: () -> Unit, onDecline: () -> Unit, inset: Boolean = true) {
    Row(Modifier.padding(horizontal = if (inset) sidePadding else 0.dp, vertical = 6.dp).fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(Gold.copy(alpha = 0.12f))
        .testTag("invite-${p.id}").padding(12.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        PlaylistMosaic(p, Modifier.size(56.dp))
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(p.title, fontWeight = FontWeight.SemiBold, maxLines = 2)
            Text(if (p.kind == PlaylistKind.AUDIO) tn("{name} shared this playlist with you · {count} track", "{name} shared this playlist with you · {count} tracks", p.itemCount, "name" to (p.ownerName ?: t("Someone")))
                else t("{name} shared this collection with you · {titles}", "name" to (p.ownerName ?: t("Someone")), "titles" to titlesCount(p.itemCount)),
                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            FlowRow(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Button(onAccept, Modifier.focusRing().initialFocus(focusFirst)) { Text(t("Accept"), maxLines = 1, softWrap = false) }
                OutlinedButton(onDecline, Modifier.focusRing()) { Text(t("Decline"), maxLines = 1, softWrap = false) }
            }
        }
    }
}

@OptIn(androidx.compose.foundation.layout.ExperimentalLayoutApi::class)
@Composable
fun PlaylistScreen(nav: NavHostController, playlistId: Long) {
    val marquee = LocalMarquee.current
    val music = LocalMusic.current
    // Kept while on the back stack, so coming back keeps the list's place.
    // Bumped after a rename or a removal, to load the playlist again.
    var version by remember { mutableIntStateOf(0) }
    val loadedEntries by cachedLoad("playlist-$playlistId-items", version) { withContext(Dispatchers.IO) { runCatching { marquee.allPlaylistEntries(playlistId) }.getOrNull() } }
    // Removed here: gone at once, before the playlist comes back from the server.
    val removed = remember { mutableStateListOf<Long>() }
    val entries = (loadedEntries ?: emptyList()).filter { it.entryId !in removed }
    val playlist by cachedLoad("playlist-$playlistId", version) { withContext(Dispatchers.IO) { runCatching { marquee.playlists.getPlaylist(playlistId) }.getOrNull() } }
    val title = playlist?.title ?: ""
    // The folder it's in (MUSIC-28), named on its Folder button.
    val folderName by cachedLoad("playlist-$playlistId-folder", version, playlist?.folderId) {
        val id = playlist?.folderId ?: return@cachedLoad ""
        withContext(Dispatchers.IO) { runCatching { marquee.playlists.listPlaylistFolders().firstOrNull { it.id == id }?.name ?: "" }.getOrNull() }
    }
    val context = androidx.compose.ui.platform.LocalContext.current
    // A smart playlist fills itself from its rules: nothing to remove by hand. Nor from one shared with this person (MUSIC-24).
    val editable = playlist != null && playlist?.rules == null && playlist?.readOnly != true
    fun removeEntry(entryId: Long, what: String) {
        removed.add(entryId)
        marquee.scope.launch {
            withContext(Dispatchers.IO) { runCatching { marquee.playlists.removePlaylistItem(playlistId, entryId) } }
                .onSuccess { version++ }
                .onFailure { removed.remove(entryId); toast(context, t("Couldn't remove “{title}”: {error}", "title" to what, "error" to serverMessage(it))) }
        }
    }
    val tracks = entries.map { it.item }
    var opened by rememberLastOpened("playlist-$playlistId")
    // A video playlist is a collection (USER-23): a grid of titles that open their pages, with nothing to play.
    playlist?.takeIf { it.kind == PlaylistKind.VIDEO }?.let { p ->
        CollectionPage(nav, p, loadedEntries?.let { entries }, editable, { id -> opened = id }, opened, ::removeEntry) { version++ }
        return
    }
    LazyColumn(contentPadding = PaddingValues(vertical = 16.dp)) {
        item {
            Column(Modifier.padding(horizontal = sidePadding)) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                    playlist?.let { PlaylistMosaic(it, Modifier.size(if (marquee.isTv) 120.dp else 88.dp)) }
                    Column {
                        Text(title, style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.Bold)
                        playlist?.let(::playlistSharing)?.let { Text(it, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant) }
                    }
                }
                // Full width, wrapping onto another line rather than squeezing a button's label.
                FlowRow(Modifier.fillMaxWidth().padding(vertical = 12.dp), horizontalArrangement = Arrangement.spacedBy(10.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    if (tracks.any { it.type == ItemType.TRACK }) {
                        Button(onClick = { music.play(tracks, 0, source = title) }, modifier = Modifier.focusRing().initialFocus(marquee.isTv && opened == null)) {
                            Icon(Icons.Filled.PlayArrow, null); Text(t("Play"), Modifier.padding(start = 6.dp), maxLines = 1, softWrap = false)
                        }
                        OutlinedButton(onClick = { music.play(tracks.shuffled(), 0, source = title) }, modifier = Modifier.focusRing()) {
                            Icon(Icons.Filled.Shuffle, null); Text(t("Shuffle"), Modifier.padding(start = 6.dp), maxLines = 1, softWrap = false)
                        }
                        if (!marquee.isTv) PlaylistDownloadButton(playlistId)
                    }
                    // Edit (MUSIC-29): select, remove, reorder, sort and take out duplicates, saved at once.
                    if (editable && entries.size > 0) OutlinedButton({ nav.navigate("playlist/$playlistId/edit") }, Modifier.focusRing().testTag("editPlaylist")) {
                        Icon(Icons.Filled.Edit, null); Text(t("Edit"), Modifier.padding(start = 6.dp), maxLines = 1, softWrap = false)
                    }
                    PinToHomeButton("playlist-$playlistId")
                    playlist?.let { p -> PlaylistFolderButton(p, folderName?.takeIf { p.folderId != null && it.isNotEmpty() }) { version++ } }
                    playlist?.let { p ->
                        if (p.readOnly == true) RemoveSharedPlaylistButton(p, nav)
                        else PlaylistMenu(p, nav, onChanged = { version++ })
                    }
                }
            }
        }
        // Not before the playlist is known: a collection's titles would show as rows for a moment.
        items(if (playlist == null) 0 else entries.size) { i ->
            val it = entries[i].item
            var menu by remember { mutableStateOf(false) }
            // TV: Right from the row reaches its heart (and stars), which sit inside it.
            val hearted = it.type in app.marquee.core.FavoriteState.types
            val inRow = rememberInRowFocus()
            ListItem(
                headlineContent = { Text(it.title) },
                supportingContent = { Text(subtitleFor(it)) },
                leadingContent = if (it.type == ItemType.TRACK) null else { { Artwork(marquee.imageUrl(it.images?.thumb ?: it.images?.poster, 160), it.title, Shape.Wide, Modifier.width(96.dp)) } },
                trailingContent = {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        if (hearted) FavoriteButton(it, Modifier.inRowFirst(inRow), small = true)
                        if (it.type == ItemType.TRACK) {
                            app.marquee.music.TrackRating(it)
                            app.marquee.music.TrackRadioButton(it)
                        }
                        if (editable) {
                            Box {
                                // TV: the D-pad can't reach it; holding OK (or Menu) on the row opens the same menu.
                                if (!marquee.isTv) IconButton({ menu = true }, Modifier.focusRing()) { Icon(Icons.Filled.MoreVert, t("More for {title}", "title" to it.title)) }
                                DropdownMenu(menu, { menu = false }) {
                                    DropdownMenuItem({ Text(t("Remove from playlist")) }, { menu = false; removeEntry(entries[i].entryId, it.title) },
                                        leadingIcon = { Icon(Icons.Filled.RemoveCircleOutline, null) })
                                }
                            }
                        }
                    }
                },
                colors = ListItemDefaults.colors(containerColor = MaterialTheme.colorScheme.background),
                modifier = Modifier.initialFocus(marquee.isTv && opened == it.id).then(if (hearted) Modifier.rowFocus(inRow) else Modifier)
                    .focusCard({ opened = it.id; if (it.type == ItemType.TRACK) music.play(tracks, i, source = title) else openItem(nav, it) },
                        onLongClick = if (editable) ({ menu = true }) else null),
            )
        }
    }
}

/** A playlist or collection someone shared with this person: it can only leave their own (with a confirmation). */
@Composable
internal fun RemoveSharedPlaylistButton(p: app.marquee.api.models.Playlist, nav: NavHostController) {
    val marquee = LocalMarquee.current
    val downloads = LocalDownloads.current
    val context = androidx.compose.ui.platform.LocalContext.current
    var removing by remember { mutableStateOf(false) }
    OutlinedButton({ removing = true }, Modifier.focusRing()) {
        Icon(Icons.Filled.RemoveCircleOutline, null); Text(t("Remove"), Modifier.padding(start = 6.dp), maxLines = 1, softWrap = false)
    }
    if (removing) AlertDialog(onDismissRequest = { removing = false },
        title = { Text(t("Remove “{title}”?", "title" to p.title)) },
        text = { Text(when {
            p.kind == PlaylistKind.VIDEO && p.ownerName != null -> t("It leaves your collections. To get it back, {name} would have to share it with you again.", "name" to p.ownerName)
            p.kind == PlaylistKind.VIDEO -> t("It leaves your collections. To get it back, its owner would have to share it with you again.")
            p.ownerName != null -> t("It leaves your playlists. To get it back, {name} would have to share it with you again.", "name" to p.ownerName)
            else -> t("It leaves your playlists. To get it back, its owner would have to share it with you again.")
        }) },
        confirmButton = {
            TextButton({
                removing = false
                marquee.scope.launch {
                    withContext(Dispatchers.IO) { runCatching { marquee.playlists.removePlaylistShare(p.id) } }
                        .onSuccess { downloads.unsyncPlaylist(p.id); withContext(Dispatchers.Main) { nav.popBackStack() } }
                        .onFailure { toast(context, t("Couldn't remove it: {error}", "error" to serverMessage(it))) }
                }
            }, Modifier.focusRing()) { Text(t("Remove"), color = MaterialTheme.colorScheme.error) }
        },
        dismissButton = { TextButton({ removing = false }, Modifier.focusRing()) { Text(t("Cancel")) } })
}

/** A playlist's or collection's "…": Share (phones and tablets), Rename, Change picture and Delete (with a confirmation), for its owner's own. */
@Composable
internal fun PlaylistMenu(p: app.marquee.api.models.Playlist, nav: NavHostController, onChanged: () -> Unit) {
    val marquee = LocalMarquee.current
    val video = p.kind == PlaylistKind.VIDEO
    val context = androidx.compose.ui.platform.LocalContext.current
    var open by remember { mutableStateOf(false) }
    var renaming by remember { mutableStateOf(false) }
    var deleting by remember { mutableStateOf(false) }
    var sharing by remember { mutableStateOf(false) }
    var picture by remember { mutableStateOf(false) }
    Box {
        IconButton({ open = true }, Modifier.focusRing()) { Icon(Icons.Filled.MoreVert, if (p.kind == PlaylistKind.VIDEO) t("Collection actions") else t("Playlist actions")) }
        DropdownMenu(open, { open = false }) {
            if (!marquee.isTv) DropdownMenuItem({ Text(t("Share…")) }, { open = false; sharing = true }, leadingIcon = { Icon(Icons.Filled.Share, null) })
            DropdownMenuItem({ Text(t("Rename…")) }, { open = false; renaming = true }, leadingIcon = { Icon(Icons.Filled.Edit, null) })
            // A picture of its own (MUSIC-30), in place of the mosaic.
            DropdownMenuItem({ Text(t("Change picture…")) }, { open = false; picture = true }, leadingIcon = { Icon(Icons.Filled.Photo, null) })
            DropdownMenuItem({ Text(if (video) t("Delete collection…") else t("Delete playlist…")) }, { open = false; deleting = true }, leadingIcon = { Icon(Icons.Filled.Delete, null) })
        }
    }
    if (sharing) PlaylistShareDialog(p) { changed -> sharing = false; if (changed) onChanged() }
    if (picture) PlaylistPictureDialog(p) { changed -> picture = false; if (changed) onChanged() }
    if (renaming) {
        var name by remember { mutableStateOf(p.title) }
        var busy by remember { mutableStateOf(false) }
        AlertDialog(onDismissRequest = { renaming = false },
            title = { Text(if (video) t("Rename collection") else t("Rename playlist")) },
            text = { OutlinedTextField(name, { name = it }, label = { Text(t("Name")) }, singleLine = true) },
            confirmButton = {
                TextButton({
                    busy = true
                    marquee.scope.launch {
                        withContext(Dispatchers.IO) { runCatching { marquee.playlists.updatePlaylist(p.id, app.marquee.api.models.UpdatePlaylistRequest(title = name.trim())) } }
                            .onSuccess { renaming = false; onChanged() }
                            .onFailure { toast(context, t("Couldn't rename it: {error}", "error" to serverMessage(it))) }
                        busy = false
                    }
                }, Modifier.focusRing(), enabled = !busy && name.isNotBlank() && name.trim() != p.title) { Text(t("Rename")) }
            },
            dismissButton = { TextButton({ renaming = false }, Modifier.focusRing()) { Text(t("Cancel")) } })
    }
    if (deleting) AlertDialog(onDismissRequest = { deleting = false },
        title = { Text(t("Delete “{title}”?", "title" to p.title)) },
        text = { Text(if (video) t("The collection goes for good. What's in it stays in your library.") else t("The playlist goes for good. What's in it stays in your library.")) },
        confirmButton = {
            TextButton({
                deleting = false
                marquee.scope.launch {
                    withContext(Dispatchers.IO) { runCatching { marquee.playlists.deletePlaylist(p.id) } }
                        .onSuccess { withContext(Dispatchers.Main) { nav.popBackStack() } }
                        .onFailure { toast(context, t("Couldn't delete it: {error}", "error" to serverMessage(it))) }
                }
            }, Modifier.focusRing()) { Text(t("Delete"), color = MaterialTheme.colorScheme.error) }
        },
        dismissButton = { TextButton({ deleting = false }, Modifier.focusRing()) { Text(t("Cancel")) } })
}

@Composable
fun SearchScreen(nav: NavHostController) {
    val marquee = LocalMarquee.current
    val museOn by marquee.muse.collectAsState()
    // Saved, so coming back from a result (or another tab) keeps the search and runs it again.
    var q by rememberSaveable { mutableStateOf("") }
    var results by remember { mutableStateOf<SearchResults?>(null) }
    // The query the results (or the failure) are for, so "No results" never shows for one still loading.
    var answered by remember { mutableStateOf<String?>(null) }
    var failed by remember { mutableStateOf(false) }
    LaunchedEffect(q) {
        if (q.trim().length < 2) { results = null; answered = null; return@LaunchedEffect }
        delay(250)
        val r = withContext(Dispatchers.IO) { runCatching { marquee.search.search(q.trim(), 20) } }
        results = r.getOrNull()
        failed = r.isFailure
        answered = q.trim()
    }
    val keyboard = androidx.compose.ui.platform.LocalSoftwareKeyboardController.current
    // Muse (USER-15): describe what you want to watch instead of searching by name.
    var muse by rememberSaveable { mutableStateOf(false) }
    Column {
        if (museOn) Row(Modifier.padding(start = sidePadding, end = sidePadding, top = sidePadding), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            FilterChip(!muse, { muse = false }, { Text(t("Search")) }, Modifier.focusRing(RoundedCornerShape(8.dp)))
            FilterChip(muse, { muse = true }, { Text("Muse") }, Modifier.focusRing(RoundedCornerShape(8.dp)),
                leadingIcon = { Icon(Icons.Filled.AutoAwesome, null, Modifier.size(18.dp)) })
        }
        if (muse && museOn) { MuseVideoPanel(nav, null); return@Column }
        OutlinedTextField(q, { q = it }, label = { Text(t("Search movies, shows, music…")) }, singleLine = true, modifier = Modifier.fillMaxWidth().padding(sidePadding),
            leadingIcon = { Icon(Icons.Filled.Search, null) },
            trailingIcon = if (q.isEmpty()) null else { { IconButton({ q = "" }, Modifier.focusRing()) { Icon(Icons.Filled.Close, t("Clear search")) } } },
            keyboardOptions = androidx.compose.foundation.text.KeyboardOptions(imeAction = androidx.compose.ui.text.input.ImeAction.Search),
            keyboardActions = androidx.compose.foundation.text.KeyboardActions(onSearch = { keyboard?.hide() }))
        val term = q.trim()
        if (term.length >= 2 && answered == term && results?.groups?.all { it.items.isEmpty() } != false) {
            Text(if (failed) t("Couldn't search just now. Check the connection and try again.") else t("No results for “{query}”.", "query" to term),
                Modifier.padding(horizontal = sidePadding), color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        LazyColumn(contentPadding = PaddingValues(bottom = 24.dp), verticalArrangement = Arrangement.spacedBy(22.dp)) {
            items(results?.groups ?: emptyList()) { g ->
                Shelf(searchGroupTitle(g.type), g.items, sidePadding) { _, it ->
                    PosterCard(it, marquee.imageUrl(it.images?.poster ?: it.images?.thumb, 240), if (marquee.isTv) 130.dp else 110.dp, { openItem(nav, it) },
                        actions = tileActions(it, nav = nav))
                }
            }
        }
    }
}

@OptIn(androidx.compose.foundation.layout.ExperimentalLayoutApi::class)
@Composable
fun SettingsScreen(nav: NavHostController) {
    val marquee = LocalMarquee.current
    val me by marquee.me.collectAsState()
    val offline by marquee.offline.collectAsState()
    val scope = rememberCoroutineScope()
    // The rating switch below shows only while the server asks for ratings (USER-19).
    LaunchedEffect(Unit) { marquee.refreshInfo() }
    var switching by remember { mutableStateOf(false) }
    if (switching) ProfileSwitcher(nav, onDismiss = { switching = false })
    var signingOut by remember { mutableStateOf(false) }
    if (signingOut) SignOutDialog(onDismiss = { signingOut = false })
    var opened by rememberCached("settings:opened") { mutableStateOf<String?>(null) }
    @Composable fun page(route: String) = Modifier.focusRing().initialFocus(marquee.isTv && opened == route)
    fun open(route: String) { opened = route; nav.navigate(route) }
    Column(Modifier.verticalScroll(androidx.compose.foundation.rememberScrollState()).padding(sidePadding), verticalArrangement = Arrangement.spacedBy(16.dp)) {
        Text(t("Settings"), style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.Bold)
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
            Avatar(me?.displayName ?: "?", marquee.absolute(me?.avatarUrl), 56)
            Column {
                Text(me?.displayName ?: "", fontWeight = FontWeight.SemiBold)
                Text("@${me?.username ?: ""}", color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        Text(t("Server: {name} · {network}", "name" to (marquee.server?.name ?: ""), "network" to (if (offline) t("offline") else if (marquee.isRemote) t("Tailscale (away)") else t("home network"))), color = MaterialTheme.colorScheme.onSurfaceVariant)
        Text(t("Version {number}", "number" to (marquee.info?.version ?: "")), color = MaterialTheme.colorScheme.onSurfaceVariant)
        PendingSyncRow()
        // TV: the page starts on its first setting (not left on the side menu), and coming back from
        // one of its pages focuses that page's button again.
        // Offline, only what's kept on this device: these are saved on the server.
        if (!offline) {
            LanguagePreference(focusFirst = marquee.isTv && opened == null)
            TrailersPreference()
            NightModePreference()
            RatingPromptPreference()
        }
        ShowAudioQualityPreference()
        EqualiserSetting()
        // Downloads: phones and tablets (a TV doesn't download).
        if (!marquee.isTv) DownloadsSettings(nav)
        // Approve a TV's Quick Connect code (the TV's sign-in sends people here); TVs show the code, not this.
        if (!marquee.isTv && !offline) LinkTvSetting()
        // Buttons wrap onto more lines rather than running off a phone's edge.
        androidx.compose.foundation.layout.FlowRow(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            if (!offline) {
                OutlinedButton(onClick = { open("stats") }, page("stats")) { Text(t("Your Stats")) }
                OutlinedButton(onClick = { open("subtitles") }, page("subtitles")) { Text(t("Subtitle appearance")) }
                if (me?.isAdmin == true && !marquee.isTv) OutlinedButton(onClick = { open("health") }, page("health")) { Text(t("Library Health")) }
                if (me?.isAdmin == true) OutlinedButton(onClick = { open("approvals") }, page("approvals")) { Text(t("Requests")) }
                if (me?.isAdmin == true) OutlinedButton(onClick = { open("users") }, page("users")) { Text(t("Users & sharing")) }
                if (me?.isAdmin == true) OutlinedButton(onClick = { open("serversettings") }, page("serversettings")) { Text(t("Server settings")) }
                // Friends have no household profiles to switch to (USER-13).
                if (me?.restrictions?.friend != true) OutlinedButton(onClick = { switching = true }, Modifier.focusRing()) { Text(t("Switch profile")) }
            }
            OutlinedButton(onClick = { signingOut = true }, Modifier.focusRing()) { Text(t("Sign out")) }
            OutlinedButton(onClick = { marquee.forgetServer() }, Modifier.focusRing()) { Text(t("Use a different server")) }
        }
        Box(Modifier.width(1.dp))
    }
}

/** Link a TV: enter the six characters a TV shows under Quick Connect, and it signs in as you. */
@Composable
private fun LinkTvSetting() {
    val marquee = LocalMarquee.current
    val scope = rememberCoroutineScope()
    var code by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var result by remember { mutableStateOf<String?>(null) }
    val clean = code.filter { it.isLetterOrDigit() }.uppercase()
    fun link() {
        if (clean.length != 6 || busy) return
        busy = true
        result = null
        scope.launch {
            withContext(Dispatchers.IO) { runCatching { marquee.auth.authorizeQuickConnect(app.marquee.api.models.AuthorizeQuickConnectRequest(clean)) } }
                .onSuccess { result = t("{name} is signed in.", "name" to it.deviceName); code = "" }
                .onFailure { result = if ((it as? app.marquee.api.infrastructure.ClientException)?.statusCode == 404) t("That code didn't match a TV. Check it, or start Quick Connect again on the TV.")
                    else serverMessage(it, t("Couldn't link the TV")) }
            busy = false
        }
    }
    Column(Modifier.semantics { contentDescription = t("Link a TV") }, verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Text(t("Link a TV"), style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.Bold)
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            OutlinedTextField(code, { code = it.take(8) }, Modifier.weight(1f), label = { Text(t("Code shown on the TV")) }, singleLine = true,
                keyboardOptions = androidx.compose.foundation.text.KeyboardOptions(capitalization = androidx.compose.ui.text.input.KeyboardCapitalization.Characters,
                    autoCorrectEnabled = false, imeAction = androidx.compose.ui.text.input.ImeAction.Done),
                keyboardActions = androidx.compose.foundation.text.KeyboardActions(onDone = { link() }))
            Button(::link, Modifier.focusRing(), enabled = clean.length == 6 && !busy) { Text(if (busy) t("Linking…") else t("Link")) }
        }
        Text(result ?: t("On the TV, choose Use Quick Connect and enter its code here."), style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

/** Changes made offline that haven't reached the server yet (USER-18), with Sync now. Only while there are some. */
@Composable
private fun PendingSyncRow() {
    val marquee = LocalMarquee.current
    val sync = marquee.sync
    val changes by sync.queue.changes.collectAsState()
    val last by sync.lastSync.collectAsState()
    val scope = rememberCoroutineScope()
    var busy by remember { mutableStateOf(false) }
    val n = sync.count(changes)
    if (n == 0) return
    Row(Modifier.semantics(mergeDescendants = true) {}, verticalAlignment = Alignment.CenterVertically) {
        Icon(Icons.Filled.CloudUpload, null, Modifier.padding(end = 12.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
        Column(Modifier.weight(1f).padding(end = 12.dp)) {
            Text(tn("Changes waiting to sync: {count}", "Changes waiting to sync: {count}", n))
            Text(last?.let { t("Last synced {time}", "time" to app.marquee.i18n.relativeTime(it)) } ?: t("Sent when the server can be reached"),
                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        OutlinedButton({
            busy = true
            scope.launch { runCatching { sync.syncNow() }; busy = false }
        }, Modifier.focusRing(), enabled = !busy) { Text(if (busy) t("Syncing…") else t("Sync now")) }
    }
}

/** Keep a music playlist on the device, in step with its changes (MUSIC-19). */
@Composable
private fun PlaylistDownloadButton(id: Long) {
    val downloads = LocalDownloads.current
    val synced by downloads.playlists.collectAsState()
    val entries by downloads.entries.collectAsState()
    val ids = synced[id]
    if (ids == null) {
        OutlinedButton({ downloads.scope.launch { runCatching { downloads.syncPlaylist(id) } } }, Modifier.focusRing()) {
            Icon(Icons.Filled.Download, null); Text(t("Download"), Modifier.padding(start = 6.dp), maxLines = 1, softWrap = false)
        }
    } else {
        val done = ids.count { entries[it]?.state == app.marquee.core.Downloads.State.Done }
        OutlinedButton({ downloads.unsyncPlaylist(id) }, Modifier.focusRing().semantics { stateDescription = if (done == ids.size) t("Downloaded") else t("{done} of {count}", "done" to done, "count" to ids.size) }) {
            Text(if (done == ids.size) t("Downloaded · Remove") else t("{done}/{count} · Remove", "done" to done, "count" to ids.size), maxLines = 1, softWrap = false)
        }
    }
}

/** Music: the equaliser (moved here from Now Playing), on this device only. */
@Composable
private fun EqualiserSetting() {
    val music = LocalMusic.current
    val eq by music.eq.collectAsState()
    var open by remember { mutableStateOf(false) }
    Row(Modifier.focusCard({ open = true }).semantics(mergeDescendants = true) { contentDescription = t("Equaliser") }, verticalAlignment = Alignment.CenterVertically) {
        Icon(Icons.Filled.Equalizer, null, Modifier.padding(end = 12.dp), tint = if (eq.on) Gold else MaterialTheme.colorScheme.onSurfaceVariant)
        Column(Modifier.weight(1f).padding(end = 12.dp)) {
            Text(t("Equaliser"))
            Text(if (eq.on) t("Music: {preset}, on this device", "preset" to t(eq.preset)) else t("Music: off, on this device"), style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        Icon(Icons.Filled.ChevronRight, null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
    }
    if (open) app.marquee.music.EqSheet { open = false }
}

/** Music: Show audio quality (MUSIC-23), on this device only. */
@Composable
private fun ShowAudioQualityPreference() {
    val music = LocalMusic.current
    val on by music.showQuality.collectAsState()
    Row(verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f).padding(end = 12.dp)) {
            Text(t("Show audio quality"))
            Text(t("Music: the format in Now Playing and album track lists, on this device"), style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        androidx.compose.material3.Switch(on, music::setShowQuality, Modifier.focusRing().semantics { contentDescription = t("Show audio quality") })
    }
}
