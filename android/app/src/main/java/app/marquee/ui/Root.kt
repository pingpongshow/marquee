package app.marquee.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.key
import androidx.compose.runtime.getValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import app.marquee.i18n.I18n
import app.marquee.core.Marquee
import app.marquee.i18n.t

val LocalMarquee = staticCompositionLocalOf<Marquee> { error("no Marquee") }
val LocalMusic = staticCompositionLocalOf<app.marquee.music.MusicController> { error("no music") }
val LocalDownloads = staticCompositionLocalOf<app.marquee.core.Downloads> { error("no downloads") }

/** Server → sign-in → app. */
@Composable
fun MarqueeRoot(marquee: Marquee, music: app.marquee.music.MusicController, downloads: app.marquee.core.Downloads) {
    val state by marquee.state.collectAsState()
    val switches by marquee.profileSwitches.collectAsState()
    val offline by marquee.offline.collectAsState()
    LaunchedEffect(Unit) { if (marquee.server != null) marquee.reconnect() }
    // The signed-in person's language (USER-24); the UI is composed afresh in it.
    val me by marquee.me.collectAsState()
    val context = LocalContext.current
    LaunchedEffect(me?.id, me?.preferences?.language) { me?.let { I18n.use(context, it.preferences.language) } }
    // Signed in (even offline) and back online: resume downloads and send plays made offline.
    // Smart downloads' background runs follow its settings (phones and tablets).
    LaunchedEffect(state, offline) { if (state == Marquee.State.SignedIn) { downloads.attach(); if (!marquee.isTv) downloads.smart.schedule() } }
    CompositionLocalProvider(LocalMarquee provides marquee, LocalMusic provides music, LocalDownloads provides downloads) {
        key(I18n.language) { Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
            when (state) {
                Marquee.State.NoServer -> ConnectScreen()
                Marquee.State.Connecting -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                    Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
                        CircularProgressIndicator()
                        Text(t("Connecting to {server}…", "server" to (marquee.server?.name ?: t("your server"))), color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
                Marquee.State.SignedOut -> SignInScreen()
                // A profile switch starts the app's screens (and what they keep) afresh.
                Marquee.State.SignedIn -> key(switches) { MainScreen() }
            }
        } }
    }
}
