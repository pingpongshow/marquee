package app.marquee.ui

import app.marquee.i18n.tk
import app.marquee.i18n.tn
import app.marquee.i18n.t
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.itemsIndexed
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.AutoAwesome
import androidx.compose.material.icons.automirrored.filled.PlaylistAdd
import androidx.compose.material3.AssistChip
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.dp
import androidx.navigation.NavHostController
import app.marquee.api.models.ItemSummary
import app.marquee.api.models.MuseVideoRequest
import app.marquee.api.models.VodSuggestion
import androidx.compose.foundation.selection.toggleable
import androidx.compose.material3.Checkbox
import androidx.compose.runtime.collectAsState
import app.marquee.api.models.PlaylistCreate
import app.marquee.api.models.PlaylistKind
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** Example Muse prompts for movies and shows (USER-15). */
val museVideoSuggestions = listOf(tk("90s sci-fi with time travel"), tk("feel-good comedy under 90 minutes"), tk("acclaimed war films I haven't seen"), tk("family animation"))

/** Muse for movies and shows, as its own page (from Home or a library's sparkle button). */
@Composable
fun MuseVideoScreen(nav: NavHostController, libraryId: Long?) {
    Column(Modifier.fillMaxSize()) {
        Row(Modifier.padding(horizontal = sidePadding, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.Filled.AutoAwesome, null, tint = Gold)
            Text("Muse", Modifier.padding(start = 8.dp), style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.Bold)
        }
        MuseVideoPanel(nav, libraryId, focusPrompt = true)
    }
}

/**
 * Describe what you want to watch (USER-15): a prompt with example chips; the results grid
 * with how Muse read it, a note while it's still learning the library, and Save as collection.
 */
@Composable
fun MuseVideoPanel(nav: NavHostController, libraryId: Long?, focusPrompt: Boolean = false) {
    val marquee = LocalMarquee.current
    val scope = rememberCoroutineScope()
    val keyboard = androidx.compose.ui.platform.LocalSoftwareKeyboardController.current
    var prompt by rememberSaveable { mutableStateOf("") }
    var asked by rememberSaveable { mutableStateOf("") }
    var busy by androidx.compose.runtime.remember { mutableStateOf(false) }
    var error by rememberSaveable { mutableStateOf<String?>(null) }
    var understood by rememberSaveable { mutableStateOf<String?>(null) }
    var analysed by rememberSaveable { mutableStateOf<Double?>(null) }
    // Kept while the page is on the back stack, so coming back from a title shows the same answer.
    var results by rememberCached("muse-$libraryId:results") { mutableStateOf<List<ItemSummary>?>(null) }
    // Include VOD (LIVE-6): films and series on demand that fit, beside the libraries' (not within one library); remembered on this device.
    val context = androidx.compose.ui.platform.LocalContext.current
    val prefs = androidx.compose.runtime.remember { context.getSharedPreferences("marquee.muse", android.content.Context.MODE_PRIVATE) }
    val vodOn by marquee.vod.collectAsState()
    val canVod = vodOn && libraryId == null
    var includeVod by androidx.compose.runtime.remember { mutableStateOf(prefs.getBoolean("includeVod", false)) }
    var vodResults by rememberCached("muse-$libraryId:vod") { mutableStateOf<List<VodSuggestion>>(emptyList()) }
    val vodHidden = androidx.compose.runtime.remember { androidx.compose.runtime.mutableStateListOf<String>() }
    var saved by rememberSaveable { mutableStateOf<Pair<Long, String>?>(null) }
    var saving by androidx.compose.runtime.remember { mutableStateOf(false) }

    fun ask(text: String) {
        val p = text.trim()
        if (p.length < 2 || busy) return
        keyboard?.hide()
        busy = true
        error = null
        saved = null
        scope.launch {
            withContext(Dispatchers.IO) { runCatching { marquee.items.museVideo(MuseVideoRequest(p, libraryId = libraryId, includeVod = canVod && includeVod)) } }
                .onSuccess { r -> results = r.items; vodResults = r.vod.orEmpty(); vodHidden.clear(); understood = r.understood; analysed = r.analysed; asked = p }
                .onFailure { error = serverMessage(it, t("Muse couldn't answer that")) }
            busy = false
        }
    }
    // A collection belongs to one library (USER-23): the answer can be saved as one when it's all from the same library, and that library allows them.
    val saveInto = results?.map { it.libraryId }?.distinct()?.singleOrNull()
    val canSave = saveInto?.let { personalCollectionsOn(it) } == true
    fun save() {
        val list = results ?: return
        val into = saveInto ?: return
        if (saving || list.isEmpty()) return
        saving = true
        scope.launch {
            withContext(Dispatchers.IO) {
                runCatching { marquee.playlists.createPlaylist(PlaylistCreate(t("Muse: {prompt}", "prompt" to asked.take(60)), PlaylistKind.VIDEO, itemIds = list.map { it.id }, libraryId = into)) }
            }.onSuccess { saved = it.id to it.title }.onFailure { error = t("Couldn't save the collection: {error}", "error" to serverMessage(it)) }
            saving = false
        }
    }

    val min = if (marquee.isTv) 130.dp else 110.dp
    LazyVerticalGrid(GridCells.Adaptive(min), Modifier.fillMaxSize(), contentPadding = PaddingValues(sidePadding),
        horizontalArrangement = Arrangement.spacedBy(14.dp), verticalArrangement = Arrangement.spacedBy(18.dp)) {
        item(span = { GridItemSpan(maxLineSpan) }) {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    OutlinedTextField(
                        prompt, { prompt = it }, Modifier.weight(1f).initialFocus(focusPrompt && marquee.isTv).semantics { testTag = "musePrompt" }, singleLine = true,
                        placeholder = { Text(t("Describe what you want to watch…")) },
                        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Go),
                        keyboardActions = KeyboardActions(onGo = { ask(prompt) }),
                    )
                    Button({ ask(prompt) }, Modifier.focusRing(), enabled = prompt.trim().length >= 2 && !busy) {
                        if (busy) CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp) else Text(t("Ask Muse"))
                    }
                }
                LazyRow(horizontalArrangement = Arrangement.spacedBy(8.dp), contentPadding = PaddingValues(vertical = 4.dp)) {
                    items(museVideoSuggestions) { k ->
                        val s = t(k)
                        AssistChip({ prompt = s; ask(s) }, { Text(s) }, Modifier.focusRing(RoundedCornerShape(8.dp)))
                    }
                }
                if (canVod) Row(Modifier.focusRing(RoundedCornerShape(8.dp)).toggleable(includeVod, role = androidx.compose.ui.semantics.Role.Checkbox) { on ->
                    includeVod = on; prefs.edit().putBoolean("includeVod", on).apply()
                }, verticalAlignment = Alignment.CenterVertically) {
                    Checkbox(includeVod, null)
                    Text(t("Include VOD"), color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
                understood?.let { u ->
                    Text(u, Modifier.semantics { contentDescription = t("Muse understood: {text}", "text" to u) }, style = MaterialTheme.typography.titleSmall, color = Gold)
                }
                analysed?.takeIf { it < 1 }?.let { a ->
                    Text(t("Muse is still learning your library ({percent}%)", "percent" to (a * 100).toInt()), style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                val list = results
                if (list != null && list.isEmpty()) Text(if (vodResults.isEmpty()) t("Nothing in your library fits that. Try saying it another way.") else t("Nothing in your library fits that."), color = MaterialTheme.colorScheme.onSurfaceVariant)
                if (!list.isNullOrEmpty()) Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    Text(tn("{count} title", "{count} titles", list.size), Modifier.weight(1f), fontWeight = FontWeight.SemiBold)
                    val sv = saved
                    if (sv == null) {
                        if (canSave) OutlinedButton(::save, Modifier.focusRing(), enabled = !saving) {
                            Icon(Icons.AutoMirrored.Filled.PlaylistAdd, null)
                            Text(t("Save as collection"), Modifier.padding(start = 6.dp))
                        }
                    } else TextButton({ nav.navigate("playlist/${sv.first}") }, Modifier.focusRing()) { Text(t("Saved · Open “{title}”", "title" to sv.second)) }
                }
            }
        }
        itemsIndexed(results.orEmpty(), key = { _, it -> it.id }) { _, it ->
            PosterCard(it, marquee.imageUrl(it.images?.poster ?: it.images?.thumb, 240), min, { openItem(nav, it) })
        }
        // On VOD: films and series on demand that fit (with Include VOD).
        val vodShown = vodResults.filter { it.key !in vodHidden && vodRoute(it) != null }
        if (vodShown.isNotEmpty()) {
            item(span = { GridItemSpan(maxLineSpan) }, key = "onVod") {
                Text(t("On VOD"), Modifier.padding(top = 12.dp), style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
            }
            itemsIndexed(vodShown, key = { _, it -> "vod:" + it.key }) { _, s ->
                VodSuggestionTile(nav, s, null) {
                    hideVodSuggestion(marquee, context, s, onHidden = { vodHidden.add(s.key) }, onFailed = { vodHidden.remove(s.key) })
                }
            }
        }
    }
}
