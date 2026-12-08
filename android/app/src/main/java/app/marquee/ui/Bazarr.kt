package app.marquee.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Download
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import app.marquee.api.models.BazarrCandidate
import app.marquee.api.models.BazarrDownloadRequest
import app.marquee.api.models.BazarrPick
import app.marquee.api.models.BazarrStatus
import app.marquee.i18n.languageName
import app.marquee.i18n.t
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** Languages offered for "Download another language" (ISO 639-1). */
private val commonLanguages = listOf(
    "en", "es", "fr", "de", "it", "pt",
    "nl", "sv", "da", "no", "fi", "pl",
    "ru", "tr", "ar", "he", "hi", "ja",
    "ko", "zh",
)

/**
 * Bazarr subtitles for a movie or episode (META-12): the languages its profile has and still
 * wants, a download for each wanted one or any other language, and a search of every provider.
 * Downloads run in Bazarr's background; onQueued lets the caller refresh the tracks later.
 * Shows nothing unless Bazarr is set up and manages this title.
 */
@OptIn(androidx.compose.foundation.layout.ExperimentalLayoutApi::class)
@Composable
fun BazarrSection(itemId: Long, modifier: Modifier = Modifier, onQueued: () -> Unit = {}, heading: @Composable (String) -> Unit = { BazarrHeading(it) }) {
    val marquee = LocalMarquee.current
    val scope = rememberCoroutineScope()
    val status by produceState<BazarrStatus?>(null, itemId) {
        value = withContext(Dispatchers.IO) { runCatching { marquee.items.bazarrStatus(itemId) }.getOrNull() }
    }
    var message by remember { mutableStateOf<String?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    var searching by remember { mutableStateOf(false) }
    var candidates by remember { mutableStateOf<List<BazarrCandidate>?>(null) }
    var languageMenu by remember { mutableStateOf(false) }
    val s = status ?: return
    if (!s.configured || !s.managed) return

    fun queued(text: String) {
        message = text
        error = null
        onQueued()
    }
    fun download(code: String, name: String, forced: Boolean = false, hi: Boolean = false) {
        if (busy) return
        busy = true
        scope.launch {
            withContext(Dispatchers.IO) { runCatching { marquee.items.bazarrDownload(itemId, BazarrDownloadRequest(code, forced, hi)) } }
                .onSuccess {
                    queued(if (forced) t("{language} (forced) is on its way from Bazarr. It appears in the subtitle list in a moment.", "language" to name)
                    else t("{language} is on its way from Bazarr. It appears in the subtitle list in a moment.", "language" to name))
                }.onFailure { error = serverMessage(it, t("Couldn't ask Bazarr")) }
            busy = false
        }
    }

    Column(modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        heading("Bazarr")
        s.error?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.error) }
        if (s.languages.isEmpty()) Text(t("No languages in this title's Bazarr profile."), style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant)
        s.languages.forEach { l ->
            val name = if (l.name.equals(l.code2, ignoreCase = true)) languageName(l.code2).ifBlank { l.name } else l.name
            val label = when {
                l.forced && l.hi -> t("{language} (forced) (SDH)", "language" to name)
                l.forced -> t("{language} (forced)", "language" to name)
                l.hi -> t("{language} (SDH)", "language" to name)
                else -> name
            }
            Row(Modifier.fillMaxWidth().heightIn(min = 44.dp), verticalAlignment = Alignment.CenterVertically) {
                if (l.have) Icon(Icons.Filled.CheckCircle, t("Have"), Modifier.size(20.dp), tint = Gold)
                else Icon(Icons.Filled.Download, null, Modifier.size(20.dp), tint = MaterialTheme.colorScheme.onSurfaceVariant)
                Column(Modifier.weight(1f).padding(start = 10.dp)) {
                    Text(label)
                    Text(if (l.have) t("Downloaded") else t("Wanted"), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                if (!l.have) TextButton({ download(l.code2, name, l.forced, l.hi) }, Modifier.focusRing().semantics { contentDescription = t("Download {name}", "name" to label) },
                    enabled = !busy) { Text(t("Download")) }
            }
        }
        // Wraps in narrow places (a dialog, the player's side panel).
        androidx.compose.foundation.layout.FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            OutlinedButton({
                if (searching) return@OutlinedButton
                searching = true
                candidates = null
                error = null
                scope.launch {
                    // Bazarr asks every provider: this can take up to a minute.
                    withContext(Dispatchers.IO) { runCatching { marquee.items.bazarrSearch(itemId) } }
                        .onSuccess { candidates = it }.onFailure { error = serverMessage(it, t("The search failed")) }
                    searching = false
                }
            }, Modifier.focusRing(), enabled = !searching) {
                Icon(Icons.Filled.Search, null)
                Text(t("Search all providers"), Modifier.padding(start = 6.dp))
            }
            TextButton({ languageMenu = !languageMenu }, Modifier.focusRing(), enabled = !busy) { Text(t("Another language…")) }
        }
        // Any other language, inline (a menu's popup is awkward over the player and on a TV).
        if (languageMenu) androidx.compose.foundation.layout.FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            commonLanguages.forEach { code ->
                val name = languageName(code)
                androidx.compose.material3.AssistChip({ languageMenu = false; download(code, name) }, { Text(name) },
                    Modifier.focusRing(androidx.compose.foundation.shape.RoundedCornerShape(8.dp)), enabled = !busy)
            }
        }
        if (searching) Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            LinearProgressIndicator(Modifier.fillMaxWidth())
            Text(t("Searching every provider. This can take up to a minute…"), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        candidates?.let { list ->
            if (list.isEmpty()) Text(t("No providers found anything."), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            list.forEach { c ->
                Row(Modifier.fillMaxWidth().padding(vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text(c.release?.takeIf { it.isNotBlank() } ?: c.provider, maxLines = 2, fontWeight = FontWeight.Medium)
                        Text(listOfNotNull(c.provider, c.language.uppercase(), t("Score {score}", "score" to c.score), t("SDH").takeIf { c.hi == true }, t("Forced").takeIf { c.forced == true })
                            .joinToString(" · "), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                    TextButton({
                        if (busy) return@TextButton
                        busy = true
                        scope.launch {
                            withContext(Dispatchers.IO) { runCatching { marquee.items.bazarrPick(itemId, BazarrPick(c.provider, c.subtitle, c.hi, c.forced, c.originalFormat)) } }
                                .onSuccess { queued(t("The {provider} subtitle is on its way from Bazarr. It appears in the subtitle list in a moment.", "provider" to c.provider)) }.onFailure { error = serverMessage(it, t("Couldn't download it")) }
                            busy = false
                        }
                    }, Modifier.focusRing().semantics { contentDescription = t("Download from {provider}: {release}", "provider" to c.provider, "release" to (c.release ?: c.subtitle)) }, enabled = !busy) { Text(t("Download")) }
                }
            }
        }
        if (busy) CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
        message?.let { Text(it, color = Gold, style = MaterialTheme.typography.bodyMedium) }
        error?.let { Text(it, color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall) }
    }
}

@Composable
private fun BazarrHeading(text: String) = Text(text, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)

/** Bazarr for one title in a dialog (Library Health's "Download with Bazarr"). */
@Composable
fun BazarrDialog(itemId: Long, title: String, onClose: () -> Unit) {
    val marquee = LocalMarquee.current
    val status by produceState<BazarrStatus?>(null, itemId) {
        value = withContext(Dispatchers.IO) { runCatching { marquee.items.bazarrStatus(itemId) }.getOrNull() }
    }
    AlertDialog(
        onDismissRequest = onClose,
        title = { Text(title) },
        text = {
            Column(Modifier.heightIn(max = 480.dp).verticalScroll(rememberScrollState())) {
                val s = status
                when {
                    s == null -> CircularProgressIndicator()
                    !s.configured -> Text(t("Bazarr isn't set up. Add it in Server settings."))
                    !s.managed -> Text(s.error ?: t("Bazarr doesn't manage this title."))
                    else -> BazarrSection(itemId)
                }
            }
        },
        confirmButton = { TextButton(onClose, Modifier.focusRing()) { Text(t("Done")) } },
    )
}
