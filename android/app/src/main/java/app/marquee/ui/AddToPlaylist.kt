package app.marquee.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.PlaylistAdd
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.ThumbDown
import androidx.compose.material.icons.filled.ThumbDownOffAlt
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import app.marquee.api.models.AddPlaylistItemsRequest
import app.marquee.api.models.ItemSummary
import app.marquee.api.models.Playlist
import app.marquee.api.models.PlaylistCreate
import app.marquee.api.models.PlaylistKind
import app.marquee.i18n.t
import app.marquee.i18n.tn
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** "Add to playlist" (USER-7) for a track, album or artist. */
@Composable
fun AddToPlaylistButton(itemId: Long) {
    var open by remember { mutableStateOf(false) }
    OutlinedButton(modifier = Modifier.focusRing(), onClick = { open = true }) {
        Icon(Icons.AutoMirrored.Filled.PlaylistAdd, null)
        Text(t("Add to playlist"))
    }
    if (open) AddToPlaylistDialog(itemId) { open = false }
}

/**
 * "Add to my collection…" (USER-23) for a film, show, season, episode or video: into one of the
 * person's collections of the item's library. Nothing while that library doesn't allow them.
 */
@Composable
fun AddToCollectionButton(itemId: Long, libraryId: Long) {
    if (personalCollectionsOn(libraryId) != true) return
    var open by remember { mutableStateOf(false) }
    OutlinedButton(modifier = Modifier.focusRing(), onClick = { open = true }) {
        Icon(Icons.AutoMirrored.Filled.PlaylistAdd, null)
        Text(t("Add to my collection…"))
    }
    if (open) AddToPlaylistDialog(itemId, collectionsOf = libraryId) { open = false }
}

/**
 * Picks one of the person's music playlists, or makes a new one with the item in it. With
 * [collectionsOf] (a video library) it's their collections of that library instead (USER-23):
 * the item goes in as it is, a show staying a show.
 */
@Composable
fun AddToPlaylistDialog(itemId: Long, collectionsOf: Long? = null, onDone: () -> Unit) {
    val marquee = LocalMarquee.current
    val scope = rememberCoroutineScope()
    val kind = if (collectionsOf != null) PlaylistKind.VIDEO else PlaylistKind.AUDIO
    // Read here, not just inside the dialog: an answer arriving during the dialog's first composition could otherwise never show.
    val playlists = produceState<List<Playlist>?>(null) {
        // Smart playlists fill themselves, so they aren't offered; nor are ones shared by someone else, which only they can change (MUSIC-24).
        value = withContext(Dispatchers.IO) {
            runCatching { marquee.playlists.listPlaylists(kind, collectionsOf).filter { it.rules == null && it.readOnly != true } }.getOrDefault(emptyList())
        }
    }.value
    var newTitle by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var done by remember { mutableStateOf<String?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    fun act(label: String, work: suspend () -> Unit) {
        busy = true
        scope.launch {
            runCatching { withContext(Dispatchers.IO) { work() } }
                .onSuccess { done = label }
                .onFailure { error = serverMessage(it, t("That didn't work")) }
            busy = false
        }
    }
    AlertDialog(
        onDismissRequest = onDone,
        title = { Text(if (collectionsOf != null) t("Add to my collection") else t("Add to playlist")) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                when {
                    done != null -> Text(t("Added to {title}.", "title" to done))
                    playlists == null -> Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
                    else -> {
                        Column(Modifier.heightIn(max = 320.dp).verticalScroll(rememberScrollState())) {
                            playlists.forEach { p ->
                                Row(Modifier.fillMaxWidth().clickable(enabled = !busy) {
                                    act(p.title) { marquee.playlists.addPlaylistItems(p.id, AddPlaylistItemsRequest(listOf(itemId))) }
                                }.focusRing().padding(vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                                    Column(Modifier.weight(1f)) {
                                        Text(p.title)
                                        Text(if (collectionsOf != null) titlesCount(p.itemCount) else tn("{count} item", "{count} items", p.itemCount), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                    }
                                }
                            }
                        }
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            OutlinedTextField(newTitle, { newTitle = it }, Modifier.weight(1f), singleLine = true, label = { Text(if (collectionsOf != null) t("New collection") else t("New playlist")) })
                            TextButton({ act(newTitle.trim()) { marquee.playlists.createPlaylist(PlaylistCreate(newTitle.trim(), kind, listOf(itemId), libraryId = collectionsOf)) } },
                                Modifier.focusRing(), enabled = newTitle.isNotBlank() && !busy) { Text(t("Create")) }
                        }
                    }
                }
                error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
            }
        },
        confirmButton = { TextButton(onDone, Modifier.focusRing()) { Text(if (done != null) t("Done") else t("Cancel")) } },
    )
}

/** The "…" menu on a track: play next, add to the queue, add to a playlist, add to or remove from favourites, a thumbs down, a Sound Journey. */
@Composable
fun TrackMenu(track: ItemSummary, onMoved: (() -> Unit)? = null) {
    val music = LocalMusic.current
    val marquee = LocalMarquee.current
    val context = androidx.compose.ui.platform.LocalContext.current
    val me by marquee.me.collectAsState()
    var move by remember { mutableStateOf(false) }
    var open by remember { mutableStateOf(false) }
    var playlist by remember { mutableStateOf(false) }
    var journey by remember { mutableStateOf(false) }
    val favorite = favoriteAction(track)
    val marks by marquee.dislikes.marks.collectAsState()
    val disliked = marks.disliked(track.id, track.disliked)
    Box {
        IconButton({ open = true }, Modifier.focusRing()) { Icon(Icons.Filled.MoreVert, t("More actions for {title}", "title" to track.title)) }
        DropdownMenu(open, { open = false }) {
            DropdownMenuItem({ Text(t("Play next")) }, { music.enqueue(listOf(track), next = true); open = false })
            DropdownMenuItem({ Text(t("Add to queue")) }, { music.enqueue(listOf(track), next = false); open = false })
            DropdownMenuItem({ Text(t("Add to playlist…")) }, { playlist = true; open = false })
            favorite?.let { f -> DropdownMenuItem({ Text(f.label) }, { f.run(); open = false }) }
            if (track.type == app.marquee.api.models.ItemType.TRACK) DropdownMenuItem({ Text(app.marquee.music.dislikeLabel(disliked)) },
                { music.setDisliked(track.id, track.title, !disliked); open = false },
                leadingIcon = { Icon(if (disliked) Icons.Filled.ThumbDown else Icons.Filled.ThumbDownOffAlt, null) })
            DropdownMenuItem({ Text(t("Sound Journey…")) }, { journey = true; open = false })
            // Admins (META-3): put the track on another album without editing its file.
            if (onMoved != null && me?.isAdmin == true) DropdownMenuItem({ Text(t("Move to album…")) }, { move = true; open = false })
        }
    }
    if (move) MoveTrackDialog(track.id, track.title) { moved ->
        move = false
        if (moved != null) { toast(context, t("Moved “{title}”", "title" to moved.title)); onMoved?.invoke() }
    }
    if (playlist) AddToPlaylistDialog(track.id) { playlist = false }
    if (journey) app.marquee.music.SoundJourneyDialog(track.id, track.title) { journey = false }
}
