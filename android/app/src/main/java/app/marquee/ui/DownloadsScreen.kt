package app.marquee.ui

import android.text.format.Formatter
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CloudOff
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.DownloadDone
import androidx.compose.material.icons.filled.Download
import androidx.compose.material.icons.filled.ErrorOutline
import androidx.compose.material.icons.filled.Movie
import androidx.compose.material.icons.filled.MusicNote
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.navigation.NavHostController
import app.marquee.api.models.ItemSummary
import app.marquee.api.models.ItemType
import app.marquee.core.DownloadQuality
import app.marquee.core.Downloads
import app.marquee.i18n.t
import app.marquee.i18n.tn
import coil3.compose.AsyncImage
import kotlinx.coroutines.launch

/** Everything downloaded to this device (M7, MUSIC-14). Works offline. */
@Composable
fun DownloadsScreen(nav: NavHostController) {
    val downloads = LocalDownloads.current
    val music = LocalMusic.current
    val marquee = LocalMarquee.current
    val context = LocalContext.current
    val offline by marquee.offline.collectAsState()
    val all = downloads.entries.collectAsState().value.values.sortedByDescending { it.addedMs }
    val busy = all.filter { it.state == Downloads.State.Preparing || it.state == Downloads.State.Downloading }
    val failed = all.filter { it.state == Downloads.State.Failed }
    val byAlbum = compareBy<Downloads.Entry>({ it.item.grandparentTitle }, { it.item.parentTitle }, { it.item.index ?: 0 })
    val allTracks = all.filter { it.state == Downloads.State.Done && it.item.type == ItemType.TRACK }.sortedWith(byAlbum)
    val videos = all.filter { it.state == Downloads.State.Done && it.item.type != ItemType.TRACK && it.smart == null }
    val tracks = allTracks.filter { it.smart == null }
    // What smart downloads holds (shown on its own, with the space it takes and Remove).
    val smartShows = all.filter { it.state == Downloads.State.Done && it.smart == Downloads.SmartKind.Shows }
        .sortedWith(compareBy({ it.item.grandparentTitle }, { it.item.parentTitle }, { it.item.index ?: 0 }))
    val smartTracks = allTracks.filter { it.smart == Downloads.SmartKind.Music }
    val smartSettings by downloads.smart.settings.collectAsState()

    fun open(e: Downloads.Entry) {
        if (e.state != Downloads.State.Done) return
        if (e.item.type == ItemType.TRACK) {
            val album = allTracks.filter { it.item.parentId == e.item.parentId }.map { it.item }
            music.play(album, album.indexOfFirst { it.id == e.item.id }.coerceAtLeast(0), source = e.item.parentTitle)
        } else nav.navigate("player/${e.item.id}")
    }

    LazyColumn(contentPadding = PaddingValues(vertical = 16.dp)) {
        item { Text(t("Downloads"), Modifier.padding(horizontal = sidePadding, vertical = 8.dp), style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.Bold) }
        if (offline) item {
            Row(Modifier.padding(horizontal = sidePadding, vertical = 6.dp), horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Filled.CloudOff, null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
                Text(t("You're offline. Downloads play without the server; what you watch syncs when you're back."),
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        if (all.isEmpty()) item {
            Column(Modifier.fillMaxWidth().padding(48.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Icon(Icons.Filled.Download, null, Modifier.size(40.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
                Text(t("No downloads"), fontWeight = FontWeight.SemiBold)
                Text(t("Download movies, episodes and music from their pages to watch and listen offline."),
                    color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodySmall)
            }
        }
        if (busy.isNotEmpty()) {
            item { Section(t("In progress")) }
            items(busy, key = { "b${it.item.id}" }) { Row(it, downloads, ::open) }
        }
        if (failed.isNotEmpty()) {
            item {
                Row(Modifier.fillMaxWidth().padding(end = sidePadding), verticalAlignment = Alignment.CenterVertically) {
                    Section(t("Couldn't download"), Modifier.weight(1f))
                    // The app's scope: leaving the page mustn't stop an album halfway.
                    if (failed.size > 1 && !offline) TextButton({ downloads.scope.launch { failed.forEach { e -> retry(context, downloads, e) } } }) { Text(t("Try all again")) }
                }
            }
            items(failed, key = { "f${it.item.id}" }) { Row(it, downloads, ::open) }
        }
        if (videos.isNotEmpty()) {
            item { Section(t("Movies and TV")) }
            items(videos, key = { "v${it.item.id}" }) { Row(it, downloads, ::open) }
        }
        if (tracks.isNotEmpty()) {
            item {
                Row(Modifier.fillMaxWidth().padding(end = sidePadding), verticalAlignment = Alignment.CenterVertically) {
                    Section(t("Music"), Modifier.weight(1f))
                    TextButton({ music.play(tracks.map { it.item }, 0, source = t("Downloads")) }) { Text(t("Play all")) }
                    TextButton({ music.play(tracks.map { it.item }.shuffled(), 0, source = t("Downloads")) }) { Text(t("Shuffle")) }
                }
            }
            items(tracks, key = { "t${it.item.id}" }) { Row(it, downloads, ::open) }
        }
        if (smartShows.isNotEmpty() || smartTracks.isNotEmpty()) {
            item {
                Column(Modifier.fillMaxWidth().padding(end = sidePadding)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Section(t("Smart downloads"), Modifier.weight(1f))
                        TextButton({ downloads.removeSmart() }, Modifier.focusRing()) { Text(t("Remove smart downloads")) }
                    }
                    Text(t("{size} · removed again once watched or no longer wanted", "size" to Formatter.formatShortFileSize(context, downloads.smartBytes())),
                        Modifier.padding(start = sidePadding), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
            if (smartShows.isNotEmpty()) items(smartShows, key = { "ss${it.item.id}" }) { Row(it, downloads, ::open) }
            if (smartTracks.isNotEmpty()) {
                item {
                    Row(Modifier.fillMaxWidth().padding(start = sidePadding, end = sidePadding), verticalAlignment = Alignment.CenterVertically) {
                        Text(t("Music"), Modifier.weight(1f), style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        TextButton({ music.play(smartTracks.map { it.item }.shuffled(), 0, source = t("Smart downloads")) }) { Text(t("Shuffle")) }
                    }
                }
                items(smartTracks, key = { "st${it.item.id}" }) { Row(it, downloads, ::open) }
            }
        }
        // Smart downloads' settings (phones and tablets).
        if (!marquee.isTv) item {
            Row(Modifier.fillMaxWidth().padding(horizontal = sidePadding, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(if (smartSettings.on) t("Smart downloads are on") else t("Smart downloads keep the next episodes and your favourite music here."),
                    Modifier.weight(1f), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                TextButton({ nav.navigate("smartdownloads") }, Modifier.focusRing()) { Text(if (smartSettings.on) t("Settings") else t("Set up")) }
            }
        }
        if (all.isNotEmpty()) item {
            Text(t("{size} on this device", "size" to Formatter.formatShortFileSize(context, downloads.totalBytes)),
                Modifier.padding(sidePadding), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

@Composable
private fun Section(title: String, modifier: Modifier = Modifier) =
    Text(title, modifier.padding(start = sidePadding, top = 16.dp, bottom = 6.dp), style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)

/** Tries a failed download again; says so if it can't even start. */
private suspend fun retry(context: android.content.Context, downloads: Downloads, e: Downloads.Entry) {
    runCatching { downloads.retry(e.item.id) }.onFailure { toast(context, serverMessage(it, t("Couldn't download “{title}”", "title" to e.item.title)), long = true) }
}

@Composable
private fun Row(e: Downloads.Entry, downloads: Downloads, open: (Downloads.Entry) -> Unit) {
    val context = LocalContext.current
    val offline by LocalMarquee.current.offline.collectAsState()
    val square = e.item.type == ItemType.TRACK
    Row(Modifier.fillMaxWidth().focusCard({ open(e) }).padding(horizontal = sidePadding, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        Box(Modifier.width(if (square) 48.dp else 64.dp).height(if (square) 48.dp else 96.dp).clip(RoundedCornerShape(6.dp)).background(Surface2), contentAlignment = Alignment.Center) {
            val poster = downloads.posterFile(e.item.id)
            if (poster != null) AsyncImage(poster, null, contentScale = ContentScale.Crop, modifier = Modifier.matchParentSize())
            else Icon(if (square) Icons.Filled.MusicNote else Icons.Filled.Movie, null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
            Text(e.item.title, fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(subtitle(e), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1)
            when (e.state) {
                Downloads.State.Preparing, Downloads.State.Downloading -> {
                    LinearProgressIndicator(progress = { e.progress.toFloat() }, Modifier.fillMaxWidth().padding(top = 2.dp))
                    Text(if (e.state == Downloads.State.Preparing) t("Preparing on the server… {percent}%", "percent" to (e.progress * 100).toInt()) else t("Downloading… {percent}%", "percent" to (e.progress * 100).toInt()), style = MaterialTheme.typography.labelSmall)
                }
                Downloads.State.Done -> Text(Formatter.formatShortFileSize(context, e.size), style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                Downloads.State.Failed -> Text(e.error ?: t("Failed"), style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.error, maxLines = 2)
            }
        }
        if (e.state == Downloads.State.Failed && !offline) IconButton({ downloads.scope.launch { retry(context, downloads, e) } }, Modifier.focusRing()) {
            Icon(Icons.Filled.Refresh, t("Try {title} again", "title" to e.item.title), tint = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        if (square && e.state == Downloads.State.Done) app.marquee.music.TrackRadioButton(e.item)
        IconButton({ downloads.remove(e.item.id) }) { Icon(Icons.Filled.Delete, t("Delete {title}", "title" to e.item.title), tint = MaterialTheme.colorScheme.onSurfaceVariant) }
    }
}

private fun subtitle(e: Downloads.Entry): String = when (e.item.type) {
    ItemType.EPISODE -> listOfNotNull(e.item.grandparentTitle, e.item.parentTitle).joinToString(" · ")
    ItemType.TRACK -> listOfNotNull(e.item.artistCredit ?: e.item.grandparentTitle, e.item.parentTitle).joinToString(" · ")
    else -> listOfNotNull(e.item.year?.toString(), DownloadQuality.label(DownloadQuality.Kind.Videos, e.quality).takeIf { e.quality != Downloads.Quality.Original }).joinToString(" · ")
}

/** The download control on item pages: one tap, at the quality set in Settings; then progress or "Downloaded". */
@Composable
fun DownloadButton(item: ItemSummary) {
    val downloads = LocalDownloads.current
    val context = LocalContext.current
    val entries by downloads.entries.collectAsState()
    var menu by remember { mutableStateOf(false) }
    val single = item.type in listOf(ItemType.MOVIE, ItemType.EPISODE, ItemType.VIDEO, ItemType.TRACK)
    fun start() {
        menu = false
        // The app's scope: leaving the page mustn't stop a season or album halfway.
        downloads.scope.launch {
            runCatching {
                if (single) downloads.download(item)
                else downloads.downloadAll(item).let { n -> toast(context, if (n > 0) tn("Downloading {count} item", "Downloading {count} items", n) else t("Already in Downloads")) }
            }.onFailure { android.widget.Toast.makeText(context.applicationContext, serverMessage(it, t("Couldn't download")), android.widget.Toast.LENGTH_LONG).show() }
        }
    }
    val e = entries[item.id]
    Box {
        if (single && e != null) {
            OutlinedButton({ menu = true }, Modifier.focusRing()) {
                Icon(when (e.state) { Downloads.State.Done -> Icons.Filled.DownloadDone; Downloads.State.Failed -> Icons.Filled.ErrorOutline; else -> Icons.Filled.Download }, null)
                Spacer(Modifier.width(6.dp))
                Text(when (e.state) {
                    Downloads.State.Done -> if (e.smart != null) t("Smart download") else t("Downloaded")
                    Downloads.State.Failed -> t("Failed")
                    else -> t("{percent}%", "percent" to (e.progress * 100).toInt())
                })
            }
            DropdownMenu(menu, { menu = false }) {
                if (e.state == Downloads.State.Failed) DropdownMenuItem({ Text(t("Try Again")) }, {
                    menu = false
                    downloads.scope.launch { retry(context, downloads, e) }
                })
                // A smart download can be kept, so smart downloads won't remove it.
                if (e.smart != null) DropdownMenuItem({ Text(t("Keep Download")) }, { menu = false; downloads.keep(item.id) })
                DropdownMenuItem({ Text(t("Delete Download")) }, { menu = false; downloads.remove(item.id) })
            }
        } else OutlinedButton(::start, Modifier.focusRing()) {
            Icon(Icons.Filled.Download, null); Spacer(Modifier.width(6.dp))
            Text(when (item.type) { ItemType.SEASON -> t("Download Season"); ItemType.SHOW -> t("Download All"); else -> t("Download") })
        }
    }
}
