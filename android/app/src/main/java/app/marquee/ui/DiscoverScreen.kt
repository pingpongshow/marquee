package app.marquee.ui

import app.marquee.i18n.appLocale
import app.marquee.i18n.tk
import app.marquee.i18n.tn
import app.marquee.i18n.t
import androidx.compose.material3.Icon
import androidx.compose.material.icons.filled.ArrowDropDown
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.Icons
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.DropdownMenu
import androidx.compose.foundation.lazy.grid.itemsIndexed
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilterChip
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.navigation.NavHostController
import app.marquee.api.apis.RequestsApi
import app.marquee.api.models.Availability
import app.marquee.api.models.DeclineRequestRequest
import app.marquee.api.models.DiscoverItem
import app.marquee.api.models.MediaRequest
import app.marquee.api.models.MediaRequestCreate
import app.marquee.api.models.RequestState
import app.marquee.api.models.RequestableShow
import app.marquee.api.models.RequestsStatus
import coil3.compose.AsyncImage
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

val Availability.label: String
    get() = when (this) {
        Availability.NONE -> ""
        Availability.PENDING -> t("Waiting for approval")
        Availability.REQUESTED -> t("Requested")
        Availability.PROCESSING -> t("On its way")
        Availability.PARTIAL -> t("Partly available")
        Availability.AVAILABLE -> t("In library")
    }

val RequestState.label: String
    get() = when (this) {
        RequestState.PENDING -> t("Waiting for approval")
        RequestState.APPROVED -> t("Approved")
        RequestState.DECLINED -> t("Declined")
        RequestState.FAILED -> t("Failed")
        RequestState.AVAILABLE -> t("Available")
    }

private val categories = listOf(
    RequestsApi.CategoryDiscoverRequestable.TRENDING to tk("Trending"),
    RequestsApi.CategoryDiscoverRequestable.MOVIES to tk("Movies"),
    RequestsApi.CategoryDiscoverRequestable.TV to tk("TV Shows"),
    RequestsApi.CategoryDiscoverRequestable.UPCOMING to tk("Upcoming movies"),
    RequestsApi.CategoryDiscoverRequestable.UPCOMING_TV to tk("Upcoming shows"),
)

private val sorts = listOf(
    RequestsApi.SortDiscoverRequestable.POPULAR to tk("Popular"),
    RequestsApi.SortDiscoverRequestable.RATING to tk("Top rated"),
    RequestsApi.SortDiscoverRequestable.NEWEST to tk("Newest"),
    RequestsApi.SortDiscoverRequestable.TITLE to tk("A–Z"),
)

/** A chip that opens a list to pick from (null = all). */
@Composable
private fun <T> PickChip(label: String, options: List<Pair<T, String>>, selected: T, onPick: (T) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box {
        FilterChip(false, { open = true }, { Text(options.firstOrNull { it.first == selected }?.second ?: label) },
            Modifier.focusRing(RoundedCornerShape(8.dp)), trailingIcon = { Icon(Icons.Filled.ArrowDropDown, null) })
        DropdownMenu(open, { open = false }) {
            options.forEach { (v, name) -> DropdownMenuItem({ Text(name) }, { onPick(v); open = false }) }
        }
    }
}

private fun DiscoverItem.requestable() =
    availability == Availability.NONE || (mediaType == DiscoverItem.MediaType.TV && availability == Availability.PARTIAL)

/** Discover (REQ-1, REQ-2): titles from Seerr, search, and requests. */
@Composable
fun DiscoverScreen(nav: NavHostController) {
    val marquee = LocalMarquee.current
    val scope = rememberCoroutineScope()
    val status by produceState<RequestsStatus?>(null) { value = withContext(Dispatchers.IO) { runCatching { marquee.requests.requestsStatus() }.getOrNull() } }
    var category by remember { mutableStateOf(RequestsApi.CategoryDiscoverRequestable.TRENDING) }
    var query by remember { mutableStateOf("") }
    var items by remember { mutableStateOf<List<DiscoverItem>?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var picked by remember { mutableStateOf<DiscoverItem?>(null) }
    var reload by remember { mutableIntStateOf(0) }
    // Narrowing (movies and shows): network or studio, genre, order (REQ-2).
    var network by remember { mutableStateOf<Long?>(null) }
    var studio by remember { mutableStateOf<Long?>(null) }
    var genre by remember { mutableStateOf<Long?>(null) }
    var sort by remember { mutableStateOf(RequestsApi.SortDiscoverRequestable.POPULAR) }
    var page by remember { mutableIntStateOf(1) }
    var hasMore by remember { mutableStateOf(false) }
    var loadingMore by remember { mutableStateOf(false) }
    // Bumped when the search or filters change, so a next page still loading for the old ones is dropped.
    var generation by remember { mutableIntStateOf(0) }
    val filters by produceState<app.marquee.api.models.DiscoverFilters200Response?>(null) {
        value = withContext(Dispatchers.IO) { runCatching { marquee.requests.discoverFilters() }.getOrNull() }
    }
    val browsing = category == RequestsApi.CategoryDiscoverRequestable.MOVIES || category == RequestsApi.CategoryDiscoverRequestable.TV
    suspend fun fetch(p: Int) = withContext(Dispatchers.IO) {
        val q = query.trim()
        if (q.isNotEmpty()) marquee.requests.searchRequestable(q, p)
        else marquee.requests.discoverRequestable(category, p, network.takeIf { browsing }, studio.takeIf { browsing }, genre.takeIf { browsing }, sort.takeIf { browsing })
    }

    LaunchedEffect(status, category, query, reload, network, studio, genre, sort) {
        val s = status ?: return@LaunchedEffect
        if (!s.enabled || !s.canRequest) return@LaunchedEffect
        val gen = ++generation
        hasMore = false
        loadingMore = false
        if (query.isNotBlank()) delay(350)
        runCatching { fetch(1) }
            .onSuccess { if (gen == generation) { items = it.results; page = it.page; hasMore = it.page < it.totalPages; error = null } }
            .onFailure { error = serverMessage(it) }
    }
    fun loadMore() {
        if (!hasMore || loadingMore) return
        loadingMore = true
        val gen = generation
        scope.launch {
            runCatching { fetch(page + 1) }.onSuccess { p ->
                if (gen != generation) return@onSuccess
                val seen = items.orEmpty().map { "${it.mediaType}-${it.tmdbId}" }.toSet()
                items = items.orEmpty() + p.results.filter { "${it.mediaType}-${it.tmdbId}" !in seen }
                page = p.page
                hasMore = p.page < p.totalPages
            }
            if (gen == generation) loadingMore = false
        }
    }

    val s = status
    when {
        s == null -> Box(Modifier.fillMaxWidth().padding(48.dp), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
        !s.enabled -> Message(t("Requests aren't set up"), t("An admin can connect Seerr in the web app's Settings → Requests."))
        !s.canRequest -> Message(t("Ask an admin"), t("An admin can let you request movies and shows."))
        else -> LazyVerticalGrid(
            GridCells.Adaptive(if (marquee.isTv) 130.dp else 110.dp),
            contentPadding = PaddingValues(sidePadding),
            horizontalArrangement = Arrangement.spacedBy(14.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            item(span = { GridItemSpan(maxLineSpan) }) {
                Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    Text(t("Discover"), style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.Bold)
                    OutlinedTextField(query, { query = it }, Modifier.fillMaxWidth(), singleLine = true, placeholder = { Text(t("Find a movie or show to request")) })
                    if (query.isBlank()) LazyRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        items(categories) { (c, label) ->
                            FilterChip(category == c, { category = c; network = null; studio = null; genre = null; sort = RequestsApi.SortDiscoverRequestable.POPULAR },
                                { Text(t(label)) }, Modifier.focusRing(RoundedCornerShape(8.dp)).initialFocus(marquee.isTv && c == category))
                        }
                    }
                    if (query.isBlank() && browsing) LazyRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        val f = filters
                        item {
                            if (category == RequestsApi.CategoryDiscoverRequestable.TV)
                                PickChip(t("Network"), listOf<Pair<Long?, String>>(null to t("All networks")) + f?.networks.orEmpty().map { it.id to it.name }, network) { network = it }
                            else PickChip(t("Studio"), listOf<Pair<Long?, String>>(null to t("All studios")) + f?.studios.orEmpty().map { it.id to it.name }, studio) { studio = it }
                        }
                        item {
                            val g = if (category == RequestsApi.CategoryDiscoverRequestable.TV) f?.tvGenres else f?.movieGenres
                            PickChip(t("Genre"), listOf<Pair<Long?, String>>(null to t("All genres")) + g.orEmpty().map { it.id to it.name }, genre) { genre = it }
                        }
                        item { PickChip(t("Sort"), sorts.map { (v, label) -> v to t(label) }, sort) { sort = it } }
                    }
                    error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
                }
            }
            val list = items
            if (list == null) item(span = { GridItemSpan(maxLineSpan) }) { Box(Modifier.padding(32.dp), contentAlignment = Alignment.Center) { CircularProgressIndicator() } }
            else itemsIndexed(list, key = { _, it -> "${it.mediaType}-${it.tmdbId}" }) { i, it ->
                if (i == list.lastIndex) LaunchedEffect(list.size) { loadMore() } // the next page, near the end
                DiscoverCard(it, onVod = { v -> nav.navigate(vodRoute(v)) }, onRequest = { picked = it }) {
                    when {
                        it.itemId != null -> nav.navigate("item/${it.itemId}")
                        else -> picked = it // its details, with Request when it can be
                    }
                }
            }
        }
    }
    picked?.let { RequestDialog(it, onVod = { v -> picked = null; nav.navigate(vodRoute(v)) }) { done -> picked = null; if (done) reload++ } }
}

@Composable
private fun Message(title: String, body: String) {
    Column(Modifier.fillMaxWidth().padding(48.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(title, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
        Text(body, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

/**
 * A Discover tile: the poster (it opens the title), the title, the year and kind on their own
 * line, then small full-width buttons: Watch on VOD when it's on demand (also for a show the
 * library has only part of) and Request when it can be requested (secondary beside VOD).
 */
@Composable
private fun DiscoverCard(it: DiscoverItem, onVod: (app.marquee.api.models.VodRef) -> Unit, onRequest: () -> Unit, onClick: () -> Unit) {
    Column {
        Box(
            Modifier.fillMaxWidth().aspectRatio(2f / 3f).focusCard(onClick)
                .semantics {
                    val name = if (it.requestable()) t("Request {title}", "title" to it.title) else listOf(it.title, it.availability.label).filter { s -> s.isNotBlank() }.joinToString(", ")
                    contentDescription = if (it.vod != null) t("{title}, on VOD", "title" to name) else name
                },
        ) {
            Box(Modifier.matchParentSize().background(Surface2)) {
                Text(it.title, Modifier.align(Alignment.BottomStart).padding(8.dp), style = MaterialTheme.typography.labelMedium)
            }
            it.posterUrl?.let { u -> AsyncImage(u, null, contentScale = ContentScale.Crop, modifier = Modifier.matchParentSize()) }
            if (it.availability != Availability.NONE) Text(
                it.availability.label,
                Modifier.padding(6.dp).background(if (it.availability == Availability.AVAILABLE) Color(0xFF2E7D32) else Color.Black.copy(alpha = 0.7f), RoundedCornerShape(4.dp))
                    .padding(horizontal = 6.dp, vertical = 2.dp),
                color = Color.White, style = MaterialTheme.typography.labelSmall,
            )
        }
        Text(it.title, Modifier.padding(top = 6.dp), maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.Medium)
        Text(listOfNotNull(it.year?.toString(), if (it.mediaType == DiscoverItem.MediaType.TV) t("Series") else t("Movie")).joinToString(" · "),
            maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        val vod = it.vod
        val request = it.requestable()
        if (vod != null || request) Column(Modifier.padding(top = 6.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            if (vod != null) TileButton(t("Watch {title} on VOD", "title" to it.title), filled = true, onClick = { onVod(vod) }) {
                Icon(Icons.Filled.PlayArrow, null, Modifier.size(14.dp))
                Text("VOD", Modifier.padding(start = 2.dp), style = MaterialTheme.typography.labelSmall, fontWeight = FontWeight.Bold)
            }
            if (request) TileButton(t("Request {title}", "title" to it.title), filled = vod == null, onClick = onRequest) {
                Text(t("Request"), style = MaterialTheme.typography.labelSmall, fontWeight = FontWeight.SemiBold)
            }
        }
    }
}

/** A Discover tile's small full-width button: gold when [filled], else outlined (secondary). */
@Composable
private fun TileButton(description: String, filled: Boolean, onClick: () -> Unit, content: @Composable androidx.compose.foundation.layout.RowScope.() -> Unit) {
    val shape = RoundedCornerShape(6.dp)
    val m = Modifier.fillMaxWidth().height(28.dp).focusRing(shape).semantics { contentDescription = description }
    val padding = PaddingValues(horizontal = 8.dp, vertical = 0.dp)
    if (filled) Button(onClick, m, shape = shape, contentPadding = padding,
        colors = androidx.compose.material3.ButtonDefaults.buttonColors(containerColor = Gold, contentColor = Color.Black), content = content)
    else OutlinedButton(onClick, m, shape = shape, contentPadding = padding, content = content)
}

@Composable
private fun RequestRow(r: MediaRequest, action: String?, secondary: String? = null, onSecondary: () -> Unit = {}, onAction: () -> Unit) {
    Row(Modifier.fillMaxWidth().padding(vertical = 6.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        AsyncImage(r.posterUrl, null, contentScale = ContentScale.Crop, modifier = Modifier.width(40.dp).aspectRatio(2f / 3f).clip(RoundedCornerShape(4.dp)).background(Surface2))
        Column(Modifier.weight(1f)) {
            Text(r.year?.let { "${r.title} ($it)" } ?: r.title, maxLines = 1, overflow = TextOverflow.Ellipsis, fontWeight = FontWeight.Medium)
            Text(listOfNotNull(r.userName.takeIf { secondary != null }, r.status.label, r.reason).joinToString(" · "),
                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        if (action != null) Button(onAction, Modifier.focusRing()) { Text(action) }
        if (secondary != null) OutlinedButton(onSecondary, Modifier.focusRing()) { Text(secondary) }
    }
}

/** A title's details, and asking for a movie or chosen seasons of a show. */
@Composable
private fun RequestDialog(item: DiscoverItem, onVod: (app.marquee.api.models.VodRef) -> Unit, onDone: (Boolean) -> Unit) {
    val marquee = LocalMarquee.current
    val can = item.requestable()
    val scope = rememberCoroutineScope()
    val isShow = item.mediaType == DiscoverItem.MediaType.TV
    val ratings by produceState<app.marquee.api.models.TitleRatings?>(null) {
        val mt = if (isShow) app.marquee.api.apis.RequestsApi.MediaTypeTitleRatings.TV else app.marquee.api.apis.RequestsApi.MediaTypeTitleRatings.MOVIE
        value = withContext(Dispatchers.IO) { runCatching { marquee.requests.titleRatings(mt, item.tmdbId) }.getOrNull() }
    }
    val show by produceState<RequestableShow?>(null) { if (isShow) value = withContext(Dispatchers.IO) { runCatching { marquee.requests.requestableShow(item.tmdbId) }.getOrNull() } }
    var chosen by remember { mutableStateOf<Set<Int>?>(null) }
    val open = show?.seasons?.filter { it.availability == Availability.NONE }?.map { it.number }?.toSet() ?: emptySet()
    val seasons = chosen ?: open
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    AlertDialog(
        onDismissRequest = { onDone(false) },
        title = { Text(if (can) t("Request {title}", "title" to item.title) else item.title) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    AsyncImage(item.posterUrl, null, contentScale = ContentScale.Crop, modifier = Modifier.width(80.dp).aspectRatio(2f / 3f).clip(RoundedCornerShape(6.dp)))
                    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        Text(listOfNotNull(item.year?.toString(), if (isShow) t("Series") else t("Movie"), item.availability.label.takeIf { it.isNotBlank() }).joinToString(" · "),
                            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        // Critic and audience ratings, where known.
                        val chips = listOfNotNull(
                            ratings?.rottenTomatoes?.criticsScore?.let { t("Critics {percent}%", "percent" to it) },
                            ratings?.rottenTomatoes?.audienceScore?.let { t("Audience {percent}%", "percent" to it) },
                            ratings?.imdb?.rating?.let { String.format(appLocale(), "IMDb %.1f", it) },
                            item.tmdbRating?.let { String.format(appLocale(), "TMDB %.1f", it) },
                        )
                        if (chips.isNotEmpty()) Text(chips.joinToString("  ·  "), style = MaterialTheme.typography.labelMedium, fontWeight = FontWeight.SemiBold)
                        Text(item.overview ?: t("No description available."), maxLines = 14, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodySmall)
                    }
                }
                // Watch now on VOD: the same title on demand (LIVE-6), beside Request.
                item.vod?.let { v ->
                    Button({ onVod(v) }, Modifier.focusRing().initialFocus(marquee.isTv && !can)) {
                        Icon(Icons.Filled.PlayArrow, null, Modifier.size(18.dp))
                        Text(t("Watch now on VOD"), Modifier.padding(start = 6.dp))
                    }
                }
                if (can) Text(t("An admin approves requests before they're downloaded."), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                if (isShow && can) {
                    val sh = show
                    if (sh == null) CircularProgressIndicator(Modifier.size(24.dp))
                    else sh.seasons.forEach { s ->
                        val can = s.availability == Availability.NONE
                        Row(Modifier.fillMaxWidth().clickable(enabled = can) { chosen = if (s.number in seasons) seasons - s.number else seasons + s.number },
                            verticalAlignment = Alignment.CenterVertically) {
                            Checkbox(can && s.number in seasons, { on -> chosen = if (on) seasons + s.number else seasons - s.number }, enabled = can)
                            Text(s.name ?: t("Season {number}", "number" to s.number), Modifier.weight(1f))
                            Text(if (can) s.episodeCount?.let { n -> tn("{count} episode", "{count} episodes", n) } ?: t("? episodes") else s.availability.label, style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                }
                error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
            }
        },
        confirmButton = {
            if (can) Button(
                {
                    busy = true
                    scope.launch {
                        val mt = if (isShow) MediaRequestCreate.MediaType.TV else MediaRequestCreate.MediaType.MOVIE
                        withContext(Dispatchers.IO) { runCatching { marquee.requests.createRequest(MediaRequestCreate(item.tmdbId, mt, if (isShow) seasons.sorted() else null)) } }
                            .onSuccess { onDone(true) }
                            .onFailure { error = serverMessage(it) }
                        busy = false
                    }
                },
                Modifier.focusRing().initialFocus(marquee.isTv),
                enabled = !busy && (!isShow || seasons.isNotEmpty()),
            ) { Text(t("Request")) }
        },
        dismissButton = { TextButton({ onDone(false) }, Modifier.focusRing()) { Text(if (can) t("Cancel") else t("Close")) } },
    )
}

/** Admins: approve or decline requests. */
@Composable
fun ApprovalsScreen() {
    val marquee = LocalMarquee.current
    val scope = rememberCoroutineScope()
    var list by remember { mutableStateOf<List<MediaRequest>?>(null) }
    var reload by remember { mutableIntStateOf(0) }
    var error by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(reload) {
        list = withContext(Dispatchers.IO) { runCatching { marquee.requests.listRequests(RequestsApi.ScopeListRequests.ALL) }.onFailure { error = serverMessage(it) }.getOrNull() }
    }
    fun act(work: suspend () -> Unit) = scope.launch {
        withContext(Dispatchers.IO) { runCatching { work() }.onFailure { error = serverMessage(it) } }
        reload++
    }
    androidx.compose.foundation.lazy.LazyColumn(contentPadding = PaddingValues(sidePadding), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        item { Text(t("Requests"), style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.Bold) }
        error?.let { e -> item { Text(e, color = MaterialTheme.colorScheme.error) } }
        val all = list ?: emptyList()
        val pending = all.filter { it.status == RequestState.PENDING }
        item { Text(t("Waiting for approval"), Modifier.padding(top = 12.dp), style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold) }
        if (list != null && pending.isEmpty()) item { Text(t("Nothing to approve."), color = MaterialTheme.colorScheme.onSurfaceVariant) }
        items(pending, key = { it.id }) { r ->
            RequestRow(r, action = t("Approve"), secondary = t("Decline"),
                onSecondary = { act { marquee.requests.declineRequest(r.id, DeclineRequestRequest()) } },
                onAction = { act { marquee.requests.approveRequest(r.id) } })
        }
        val done = all.filter { it.status != RequestState.PENDING }.take(30)
        if (done.isNotEmpty()) {
            item { Text(t("Recent"), Modifier.padding(top = 12.dp), style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold) }
            items(done, key = { it.id }) { r -> RequestRow(r, action = null) {} }
        }
    }
}
