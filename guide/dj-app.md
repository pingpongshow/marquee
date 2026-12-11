# Marquee DJ (optional)

Marquee DJ is a Mac app for mixing your music like a DJ. You can mix by hand on two or four decks, let the AI suggest what comes next, or switch on Autopilot and let it DJ a whole set. It plays your Marquee music library, the music in folders on your Mac, or both, so you don't need a Marquee server to use it (see [Music on this Mac](#music-on-this-mac)). It's optional: nothing in Marquee needs it. On a Marquee server it's off until an admin turns it on.

The app is in English for now.

## Contents

- [What you need](#what-you-need)
- [Turn it on on the server](#turn-it-on-on-the-server)
- [Install and sign in](#install-and-sign-in)
- [Music on this Mac](#music-on-this-mac)
- [The window](#the-window)
- [Decks](#decks)
- [Effects](#effects)
- [Stems](#stems)
- [Mashups](#mashups)
- [Sampler](#sampler)
- [The mixer](#the-mixer)
- [Pausing the whole mix](#pausing-the-whole-mix)
- [The browser](#the-browser)
- [AI: Off, Assist and Autopilot](#ai-off-assist-and-autopilot)
- [Track prep](#track-prep)
- [Performance layout](#performance-layout)
- [Sets](#sets)
- [Recording](#recording)
- [Controllers](#controllers)
- [Keyboard shortcuts](#keyboard-shortcuts)
- [Sound output](#sound-output)
- [Storage and playing offline](#storage-and-playing-offline)
- [Troubleshooting](#troubleshooting)

## What you need

- **A Mac with macOS 15 or later.**
- **Your music:** a Marquee server with Soundprint running, folders of music on the Mac, or both. On a server, Soundprint works out each track's beat grid, tempo, key, energy, sections, vocals and mix points. Music on the Mac is analysed on the Mac in the same way (see [Music on this Mac](#music-on-this-mac)).
- **Music in MP3, AAC or ALAC (M4A), FLAC, WAV or AIFF.** Other formats, such as Ogg, Opus and WMA, are listed in the app but flagged and can't be loaded. Marquee never converts your files.
- **Optional:** an audio interface with four outputs, for hearing the next track in headphones, and a DJ controller (see [Controllers](#controllers)).

## Turn it on on the server

Only needed for a Marquee server's music. An admin turns it on in **Settings → Music → DJ app → Turn on the DJ app**.

- **Who can use it:** admins always can. Anyone else needs **Can use the DJ app** turned on in **Settings → Users**, under the person's permissions. Kids' profiles can't use it.
- **The analysis:** while the DJ app is on, the server analyses every track, newest first. It runs in the maintenance window and after scans. A track someone loads in the app goes to the front of the queue, so it's ready in moments. The card shows how many tracks are done, how many couldn't be read, and how many are in formats the app can't play (**Show** lists them).
- **How long it takes:** Soundprint analyses as many tracks at once as the server has CPU threads, less two, at low priority so streaming and transcoding come first. A large library still takes some hours the first time. To leave more of the CPU free, set `SOUNDPRINT_DJ_WORKERS` on the Soundprint container to a lower number (see [Install](install.md)).
- **Long tracks are skipped:** tracks over 15 minutes, such as hour-long nature or sleep recordings, aren't analysed and count among those that couldn't be read. Analysing one takes a great deal of memory, and they aren't tracks you'd mix. `SOUNDPRINT_DJ_MAX_MINUTES` on the Soundprint container changes the limit (`0` analyses every length).
- **Smart mixes use the same analysis:** **Settings → Music → Smart mixes and crossfades** runs this analysis even with the DJ app off. With both on, it runs once.
- **Deleting data:** **Delete DJ analysis** clears every track's analysis, which is worked out again while the DJ app is on. People's cues and loops are kept. **Delete everyone's cues** removes all hot cues, loops and beat grid corrections, and can't be undone.

Your music files are never changed. The analysis lives in Marquee's database.

## Install and sign in

Download `Marquee-DJ-<version>.dmg` from the [releases page](https://github.com/pingpongshow/marquee/releases) (the newest release that includes it), open it and drag **Marquee DJ** to Applications. You can also [build it from source](../README.md#building-from-source).

The app is signed but not notarised by Apple, so the first time you open it macOS says it can't check it. Open **System Settings → Privacy & Security**, scroll down to the message about Marquee DJ, click **Open Anyway** and confirm. After that it opens normally.

When it opens:

1. **Find your server.** Servers on your network are listed. You can also type the server's address, for example `http://192.168.1.10:32500` or a Tailscale name.
2. **Sign in** with **Quick Connect**, by approving the code shown in another Marquee app under **Settings → Quick Connect**, or with your username and password (and your two-factor code, if you use one).

If the DJ app is off on the server, or you don't have permission, the app says so and who can change it. **Check again** looks once more after an admin has changed it.

**No Marquee server?** Click **Use Music on This Mac…** below the sign-in and choose the folders with your music. You can connect a server later in **Settings → Marquee**, and both libraries are then there side by side.

## Music on this Mac

The app can play the music in folders on your Mac, with or without a Marquee server. Turn it on with **Use Music on This Mac…** when you first open the app, or in **Settings → Library**, and add the folders with your music. Folders inside them are included.

- **Finding tracks:** the app finds every MP3, AAC, ALAC, FLAC, WAV and AIFF file in your folders and reads its title, artist, album, album artist, genres, year and artwork from its tags. New, changed and deleted files are picked up as they arrive, and **Scan Again** looks through everything once more. A file that's moved or renamed within your folders keeps its cues.
- **Analysis on the Mac:** each track is analysed once, on the Mac, in a second or two: its tempo and beat grid, key, energy and energy curve, sections, mix points, drops, loudness and sound (for "Sounds alike"). This is the same analysis the server does, so tempo sync, suggestions, sets, Autopilot, mashups and track prep all work the same. Where a track is sung is heard in its [stems](#stems) once they're made, and kept. Tracks over 15 minutes aren't analysed.
- **How fast:** a track takes about a second; **Settings → Library** sets how many are analysed at once (1–4). With **Analyse every track** off, only tracks you load or put in a set are analysed. A track you load goes to the front of the queue.
- **Nothing is changed or uploaded:** your files stay where they are and are never changed. The analysis, cues, artwork and play counts are kept in the app's own folder on this Mac (`~/Library/Application Support/app.marquee.DJ/Library`).

### The Library workspace

**Library** in the toolbar (or ⌘6) manages the music on this Mac:

- **Folders:** add and remove folders, show one in the Finder, and scan again.
- **Analysis:** progress, what's being analysed, **Pause** and **Resume**, and **Try Failed Again** for tracks that couldn't be analysed.
- **The track list:** every track with its tags, tempo, key, energy, loudness, format and analysis. **Show** narrows it to tracks not analysed yet, tracks that couldn't be analysed, missing files or files the app can't play. Right-click a track to load it on a deck, add it to the set, analyse it again, show it in the Finder or remove it from the library (the file stays; **Include Removed Files Again** brings removed files back).
- **Missing files:** tracks whose files have gone keep their cues in case they come back. **Remove Missing Tracks** clears them.

### With a Marquee server too

When you're signed in to a server, the browser lists both: the server's library under its name, and **This Mac**. Sets, crates, Autopilot and suggestions use both, and a smart crate picks from whichever was showing when you made it. Playlists and the server's play history come from the server; plays of tracks on this Mac are counted on this Mac. **Stop Using Music on This Mac…** in the Library workspace turns it off (only while you're signed in to a server).

## The window

The workspaces, in the toolbar on the left or with ⌘1, ⌘2, ⌘3, ⌘5 and ⌘6:

- **Mix:** the decks, the mixer, the waveforms and the browser.
- **Set:** your set documents, to build and edit (see [Sets](#sets)).
- **Autopilot:** what's playing and why, what's next, the goal, and big controls (see [Autopilot](#autopilot)).
- **Prep:** one track large, to set its beat grid and cues before you play it (see [Track prep](#track-prep)).
- **Library:** the music on this Mac, with its folders and analysis (see [Music on this Mac](#music-on-this-mac)).

The button beside the workspaces (or ⇧⌘P) opens the [performance layout](#performance-layout).

The toolbar also has:

- **The pause button and the tempo** of the deck playing. The pause button pauses everything (see [Pausing the whole mix](#pausing-the-whole-mix)).
- **AI:** Off, Assist or Autopilot.
- **Sets:** new, open, recent and save.
- **Record:** records the mix.
- **The sound output:** pick where the sound goes (see [Sound output](#sound-output)).
- **The audio load:** a green, yellow or red dot. It turns red if the Mac can't keep up and the sound drops out.

Messages and progress show in the status bar at the bottom, never over the decks.

## Decks

Drag a track from the browser onto a deck, double-click it, or right-click it and choose **Load on deck …**. A track loads at its mix-in point: where its sound starts, found by the analysis.

### The waveforms

Across the top, an overview of each whole track, and a zoomed view of the playhead (in the middle) with beats, bars, sections (intro, build, drop, breakdown, outro) and your cues. Click the overview to jump. **Settings → Decks** has the waveform colours and zoom.

A track the server hasn't finished analysing shows **Analysing**. Until then, sync uses a rough tempo. It switches to the full beat grid on its own when the analysis is ready.

### Transport

| Control | What it does |
|---|---|
| **CUE** | Stopped: sets the cue point here (on the beat, with quantise on). Playing: goes back to the cue point and stops. |
| **Play** | Plays or pauses the deck. With sync on and another deck playing, it starts in phase on the next beat (or the next bar: **Settings → Decks**). |
| **SYNC** | Matches the tempo and the beat to the other deck. With four decks, that's the loudest other deck playing. |
| **Key lock** (the padlock) | Keeps the pitch when the tempo changes. On by default. |
| **SLIP** | Loops, rolls and scratching hold the track while it carries on underneath. Let go and it drops back in where it would have been, so the mix stays in time. While slip holds the track, an orange line on the waveform shows where it is underneath. |
| **KEY − / KEY / +** | Shifts the key a semitone at a time, keeping the tempo (see [Key shifting](#key-shifting)). |
| **Pitch fader** | The tempo, ±8 % by default. The **⋯** menu changes the range to ±4, ±16 or ±50 %, and **0** goes back to the track's own tempo. |
| **Time left** | Turns red in the last 30 seconds. |
| **"Drop in 8 bars"** | The next section change, counted in bars. |

The **⋯** menu also has **Move grid earlier/later** and **Reset grid** (10 ms at a time, if the beat grid is slightly off), **Add to set**, **Build a set from this track…** and **Eject**.

### Key shifting

Each deck can play its track up to six semitones higher or lower without changing the tempo, so two tracks in clashing keys can still mix. The key shown on the deck is the key you hear, with the shift beside it (for example `4A +1`).

- **KEY** (when there's no shift) is **Match key**: it picks the smallest shift, up to two semitones, that makes this track's key mix with the other deck's. If it can't, it says so.
- **KEY** with a shift on goes back to the track's own key.
- **−** and **+** shift it a semitone at a time.
- **The key wheel** (the circle button after **+**) shows the Camelot wheel. The key you hear is ringed in gold, the track's own key dashed, and the other deck's key in white. The keys that mix with either are bright. Each key on the track's own ring shows the shift that reaches it; click one to shift there.

Keys use the Camelot wheel: the same number, one number either side, or the same number with the other letter (the relative major or minor) mix well.

### Hot cues and loops

- **Hot cues 1–8:** an empty pad sets a hot cue at the playhead (on the beat, with quantise on). A set pad jumps there. Right-click a pad to delete it. Cues are saved on the server for you, per track, and come back on any Mac. If the file has changed since you set them, a warning shows that they may be off.
- **Loops:** 1 to 32 beats from the beat the playhead is in. Click the lit size again to leave the loop. **÷** halves it and **×** doubles it. A pad set while a loop is on saves the loop.
- **Rolls:** hold **1/8, 1/4, 1/2 or 1** for a short loop while held. Let go and the track carries on from where it would have been without the loop, so the mix stays in time.
- **Beat jump:** **◀** and **▶** jump back or on by the size shown between them (1 beat to 16 bars, 16 beats by default), keeping the beat. A loop that's on moves with it.
- **PADS: CUES · STEMS · SAMPLER** (at the end of the loop row) chooses what the eight pads do. **CUES** is the hot cues above. With **STEMS**, pads 1–4 loop the vocals, melody, bass or drums on their own while the rest of the track plays on (right-click for the length, 1 to 16 beats; again, to let go), and pads 5–8 put the effects on that stem alone (see [Effects](#effects)). They need the track's [stems](#stems). With **SAMPLER**, the pads play the [sampler](#sampler)'s sounds.

### Four decks

**Settings → Decks → Decks: Four**, or **Mix → Four Decks** (⌘4), adds decks C and D under A and B. The mixer then has four channels, in the order C A | B D.

- Each channel has **A · B** buttons that put it on side A or side B of the crossfader, or on neither ("thru", the middle dot). C and D start on thru, so the crossfader doesn't touch them.
- Autopilot mixes on decks A and B only. C and D stay yours: you can play loops or acapellas over an Autopilot set.
- Going back to two decks stops and empties C and D.

## Effects

Each deck has two beat effects, in the **FX 1** and **FX 2** rows under its loops. Choose one, set its length, turn **Depth** up or down and press **ON**. The effects follow the deck's beat grid, so they stay in time as the tempo changes. FX 1 starts as an echo and FX 2 as a reverb; both slots can play at once.

| Effect | Length | Depth |
|---|---|---|
| **Echo** | The delay, ⅛ to 4 beats | How loud the repeats are and how long they go on |
| **Reverb** | — | How big and loud the room is |
| **Flanger** | One sweep, 1 to 32 beats, starting on the bar | How much of the sweep you hear |
| **Phaser** | One sweep, 1 to 32 beats | How much of the sweep you hear |
| **Gate** | How often it chops, 1/16 to 1 beat | How far it closes |
| **Crush** | — | How rough it gets (fewer bits and samples) |
| **Noise** | How long it rises, 4 to 64 beats, from when it's turned on | How loud the noise gets |

- **Noise** is a riser: filtered white noise that sweeps up and gets louder over its length, for building into a drop. Turn it off on the drop.
- **X/Y:** the **X/Y** button opens a pad. Hold and drag on it to play both slots at once, FX 1's depth across and FX 2's up. Let go and they go back to how they were.
- **On one stem:** with stems, **ON ALL** (in the FX 1 row) chooses what the effects play on: the whole track, or only its vocals, melody, bass or drums, for example an echo on the vocals alone. The STEMS pads do the same with one press. Loading a track sets it back to the whole track.

- **Tails:** the effect comes after the channel fader. Turn an echo or reverb off, or pull the fader down, and its tail rings out, which makes a clean exit from a track.
- **Changing the length** of an echo while it plays bends the repeats to the new time, like tape, instead of clicking.
- **Controllers:** each slot's on button, depth, next effect, and shorter and longer can all be learned (right-click → **Learn MIDI**), and so can slip, each stem loop and each stem's effects. Each deck keeps its effects, lengths and depths on this Mac.

## Stems

Stems split a track into its **vocals**, **melody**, **bass** and **drums**, so you can mute or bring back each one on its own. Marquee DJ makes them on your Mac, on its graphics chip, with the Demucs model: a 4-minute track takes about 8 seconds on an M2 Max. Nothing is sent to the server or added to your library.

- **Which tracks:** the tracks on the decks, then the ones Autopilot has lined up next, in the order they'll play. A deck plays the track as normal until its stems are ready, and the **STEMS** row under its transport shows how far along they are.
- **Muting:** click **VOCALS**, **MELODY**, **BASS** or **DRUMS** to mute that part, and again to bring it back. ⌥-click one to hear only that part, and ⌥-click it again for all of them. A muted part fades out over a hundredth of a second, so it doesn't click. Loading a new track brings all four back.
- **Controllers:** each stem's on/off and its level can be learned (right-click → **Learn MIDI**), so a knob can fade a part in and out.
- **Quality:** stems are new audio worked out from the track, so they're never better than the original. Hover over a stem button to see what they were made from, for example "Stems from MP3, about 320 kbps". With all four on, the deck plays the original track, untouched.
- **A whole set:** **Prepare Stems** at the top of a set makes the stems for every track in it, one after another, and keeps them on disk, so they're ready when the set plays.

**Settings → Stems** turns stems off, and sets how long they're kept:

- **Only while they're needed:** in memory while a track is on a deck or lined up next, and made again if it comes back.
- **Until Marquee DJ quits** (the default): kept on the Mac as FLAC (about 70 MB a track) so a track that comes back has them at once, and removed when the app quits.
- **In a folder:** kept in a folder you choose, such as one on an external drive, one folder per track, up to the size you set. The longest unused go first when it's full.

## Mashups

A mashup puts one track's vocals over another track's music, in time and in key. It needs both tracks' [stems](#stems) (where a track is sung is heard in its vocal stem, beat by beat), and works best when the tempos are within about 6 % (further apart, a voice sounds stretched) and the keys fit within two semitones.

- **By hand:** play a track on one deck, load another on the other deck and press its **MASHUP** button (at the end of its STEMS row). Its tempo is synced and its key shifted to fit, its vocals play alone with the playing track's vocals muted, and if it isn't playing it starts its next vocal section on the playing deck's next 4-bar phrase, a bar early for any pickup. Press **MASHUP** again to bring every stem back on both decks. It can be learned on a controller like the stem buttons.
- **In Assist:** a suggestion whose vocals would fit over the playing track shows **Its vocals fit over this track** and a **Mashup** button. It loads the track on the free deck and starts the mashup as soon as its stems are ready.
- **In Autopilot:** choose **Mashups** in the Autopilot panel, under Mix style. They're for **Club** and **Quick mix**; full tracks keep their mixes over the outro and intro.
  - **Off:** no mashups.
  - **Transitions:** when two tracks fit, the transition is a mashup. Either the incoming track's first whole vocal section (up to 32 bars, 16 in a quick mix, cut where a line ends if it's longer) comes in alone over the outgoing music, then on the next downbeat its own music takes over in one go while the outgoing music echoes out (if the outgoing track is in the middle of a fill there, the change waits for the downbeat the fill lands on, or comes on the one before it); or the incoming music takes over and the outgoing track's vocal section carries on over it, then the incoming vocals come in. The vocals land on the other track's 8-bar phrases, at the start of a section over its main part where they can, with a pickup sung before the phrase as a bar's lead-in, so a mashup may start before the usual mix-out. Otherwise Autopilot mixes as usual.
  - **Throughout:** mashup transitions, and now and then a mashup within a track. On a track when the one before had none, Autopilot puts another track's longest whole vocal section over it (up to 32 bars, 16 in a quick mix), on its phrases where the playing track doesn't sing, ending well before its transition. The vocals come from a track played earlier in the set that fits, or else one that suits the playing track and isn't played later. They play on deck C, which is hidden with two decks (with four, a free deck C or D, so leave one empty), and echo out as they end.
- **Sets:** a set can have its own **Mashups** choice (in the set's panel, beside Mix style), and a transition can be given **Mashup in** or **Mashup out** as its moves. **Drop swap** can be given to any transition: without a fill near its end, the outgoing track is cut on the transition's last downbeat. A set played as written gets mashups within tracks only when it asks for them itself.

On the waveforms a mashup is labelled **Mashup in**, **Mashup out**, or **Mashup: vocals over this**, with each stem's level as a line in its colour.

## Sampler

The sampler has eight pads for short sounds of your own to play over the mix. They start empty.

- **Your sounds:** drag an audio file onto a pad, or right-click it → **Choose a sound file…**. A copy is kept with the app, so the original can move. **Clear pad** empties it, and **Stop** stops one playing.
- **Playing:** set a deck's pads to **SAMPLER** and press one. With quantise on it plays on that deck's next beat (or the next beat of the deck playing). Press it again to start it again. A lit pad is playing.
- **Level:** the **SAMPLER** knob in the middle of the mixer. The sampler goes to the master, after the channels, so the crossfader doesn't touch it.
- **Controllers:** each pad and the level can be learned (right-click → **Learn MIDI**). The pads are kept on this Mac.

## The mixer

Each channel has:

- **Trim**, in the large window size.
- **High, mid and low EQ.** Fully left kills the band.
- **Filter:** left is a low-pass, right is a high-pass.
- **Headphone cue.**
- **The channel fader.**

In the middle are the master level, the master meter (a red dot means the limiter is working hard), the headphone cue mix (cue only to master only) and the headphone level. Below them is the crossfader: double-click it to centre it. **Settings → Audio → Sharp crossfader** gives a cut curve for scratching.

Tracks are levelled to the same loudness when they're loaded, so the faders start from a fair point. A look-ahead limiter on the master keeps the mix from clipping.

## Pausing the whole mix

The **pause button** beside the tempo in the toolbar, **Space**, or **Mix → Pause Mix** pauses everything at once. That covers both (or all four) decks, a transition halfway through, Autopilot's plan and a playing set.

- The sound fades out in a moment, and everything holds exactly where it is.
- Play (the same button, Space, or Play on any deck) carries it all on together, fading back in. A crossfade that was under way picks up mid-blend.
- A recording leaves the pause out, and its tracklist times stay right. A set's energy arc waits for you.
- Headphone cueing is paused too, since the whole mix stops.

## The browser

At the bottom of Mix: your library (the server's, **This Mac**, or both), with search (title, artist or album), sort, and columns for title, artist, tempo, key, energy and length. A mark flags tracks in formats the app can't play. Your Marquee playlists are there too, read only.

- **Mixes with the playing track** shows only tracks within 6 % of the playing tempo (or half or double) and in a compatible key.
- **Crates** on the left are your own lists for this Mac. Make one with **New crate** and drag tracks onto it. Recent sets are listed there too.
- **Tab** makes the browser bigger, and Tab again puts it back.
- Right-click a track to load it on a deck, add it to the set, build a set from it, play it next in Autopilot, or **Never suggest** it.

### Smart crates

A smart crate fills itself from rules instead of you dragging tracks onto it. **New smart crate…** under **Crates** opens its rules:

- **Tempo** from and to (BPM), **energy** from and to (1–10), any of the 24 **keys**, a **genre**, and text the title, artist or album contains.
- **At most** a number of minutes long, **only tracks with a full analysis**, and **leave out tracks played this session**.
- The editor shows how many tracks match as you change the rules.

A smart crate keeps up with your library: new tracks that match appear in it, and the browser's search and sort work on it as on everything else. Its rules show above the list, with **Edit rules…**. You can't drag tracks onto a smart crate. Smart crates are saved on this Mac with your other crates.

## AI: Off, Assist and Autopilot

Pick the AI mode in the toolbar.

- **Off:** you mix, no suggestions.
- **Assist:** a suggestions panel beside the browser shows what mixes well after the playing track, with the reasons ("In key (9A)", "+2% tempo", "Lifts the energy", "Sounds alike"). **Lower, Keep, Lift** steer the energy. Suggestions come from the server's analysis, Soundprint's sense of what sounds alike, and what's often played together. Tracks from this set and your recent sets are left out, and so are other copies of the same song: a remaster, the album and the single, or a compilation's copy.
- **Autopilot:** the AI DJs.

### Autopilot

**Start Autopilot** (in the Autopilot workspace, or AI → Autopilot) picks tracks towards the goal and mixes each one in, to the beat, on decks A and B.

- **How it plans:** it keeps four tracks planned ahead and downloads them early, so it plays on if the server drops out. Each transition is planned to land on phrase boundaries, using moves such as a long blend, a bass swap, a filter sweep, an echo out or a cut.
- **Busy endings cut on the one:** the app finds each track's drum fills and rolls (in its drum stem once that's made, otherwise in the track itself). When a transition would end with the outgoing track still busy and a fill near the end, it's a **drop swap**. The outgoing track plays through its fill and stops on the downbeat the fill lands on, and the incoming track carries the beat on from there. Only the last beat goes into a short echo, without its kick and bass. If a roll is still going as the mix ends, the outgoing track plays on until it lands, up to a bar later. A roll that runs longer is cut on the downbeat before it starts. Quiet endings, such as outros, still fade.
- **Echoes:** an echo out repeats on the beat, so it lands with the next track's kicks, and leaves out the low end, so echoed kicks and bass don't thump against it.
- **With stems:** when both tracks have their [stems](#stems), Autopilot mixes with them. In a **stem blend** the incoming track starts with its drums alone, its melody comes in by the middle, the basslines swap there, and the outgoing drums drop out by three quarters of the way. When both tracks are singing, a **vocal swap** takes the outgoing vocals out as the incoming ones come in, instead of shortening the mix. With **Mashups** on, some transitions are [mashups](#mashups).
- **The goal:** pick a preset (**Warm-up, Peak time, Cool-down, All night**), or **Tell the DJ** in your own words, for example "an hour of deep house, then build to disco classics". Requests in words use Marquee's AI service when the server has it (**Settings → AI** on the server), and otherwise Apple Intelligence on the Mac (macOS 26 with Apple Intelligence turned on). **Settings → Marquee** shows which. If nothing in your library fits the goal's tempo range from the playing track, Autopilot drops the range, then the genre limit, rather than stopping. The energy arc shows where the set is now.
- **Music:** limits or leans the picks towards genre families (Electronic, Pop, Rock, Hip-hop, R&B & soul, Disco & funk, and more) and your library's own genres.
- **Mix style:**
  - **Full tracks:** plays each track to its outro.
  - **Club:** about 3 minutes a track, mixing out after the main part or a drop.
  - **Quick mix:** about 1 to 1½ minutes a track, cutting between peaks.
- **Key shifting:** **Settings → Decks → Autopilot can shift a track's key a semitone to mix in key**, on by default. Autopilot then plays an incoming track a semitone higher or lower when that makes the keys mix, and many more tracks fit. It never shifts a set that's played as written.
- **No song twice:** a set never plays the same song twice, including another file of it.

While it plays:

| Control | What it does |
|---|---|
| **Mix now** | Mixes into the next track on the next bar (and counts as a skip). |
| **Hear it** | Plays the planned next transition in your headphones, as it will sound, from a few seconds before to a few after, before it happens. It needs an output with headphones (four channels), and the transition more than 20 seconds away. Press it again to stop. |
| **Another way** | Plans the next transition again with a different length (8 bars instead of 16 or more, or 16 instead of 8) and no mashup. To skip the track instead, use **Something else** on it in Up next. |
| **Less / More energy** | Nudges the energy of what comes next. |
| **More like this / Less like this** | Leans the rest of the set towards, or away from, the playing track's sound. Each shows as a chip above Up next. Click its × to undo it. |
| **⋯ → Never play this** | Never plays this track again and mixes out of it now. |
| **Take over** | Stops Autopilot. The decks keep playing exactly as they are, and you mix from there. |

**On the waveforms:** the transition Autopilot has planned shows in gold on both decks before it starts. A box marks where it runs on each track, labelled with what it does and how far away it is ("Bass swap · Echo out · 16 bars · in 8 bars"). Lines inside it show the moves: the fader solid, the bass dashed, the filter dotted, each stem as a thin line in its colour, and a mark where an echo catches the outgoing track. The overview shows the box on the whole track. When a set plays **as a guide**, the transition it suggests shows the same way with a dashed outline, for you to mix.

In **Up next**, each track's **⋯** menu has **Play next**, **Move up**, **Move down**, **Something else** (swaps it for another track that follows on, in its place), **More like this**, **Less like this**, **Don't play this now**, **Never play this** and **Add to set**. To play a track of your own choosing next, drag it from the browser onto Up next, or right-click it and choose **Play next in Autopilot**. What you choose stays when the plan is made again. Changes never touch a transition that's already under way.

## Track prep

**Prep** (⌘5) shows one deck's track large, to get it ready before a set. Pick the deck at the top, and double-click a track in the browser below to load it there. Your corrections are saved on the server with your cues, so they're the same on every Mac, and they're used on the decks, by sync and by Autopilot.

- **Tempo:** type one, **TAP** along with the beat (four taps or more), halve it or double it (**÷2**, **×2**) when the analysis heard half or double time, or nudge it by 0.01 or 0.1 BPM. Setting a tempo gives the track a steady grid at that tempo.
- **Downbeat here:** bar 1 starts at the playhead. Put the playhead on the first kick of a bar and press it. With your own tempo the grid runs exactly through that point; with the analysed beats, it counts the bars from the nearest beat.
- **Move:** slides the whole grid 1 or 10 ms earlier or later.
- **Metronome:** clicks on every beat of the grid, higher on the bar. If it sits on the kicks all through the track, the grid is right.
- **Back to the analysis** forgets your tempo, downbeat and nudges for this track.
- **Hot cues:** all eight as a list. Click a pad to set or go to it, name it ("Drop", "Vocal in"), **Move here** to the playhead, or delete it.
- **Moving about:** play and cue, a beat or a bar either way, **Mix-in**, and zoom (the slider on the waveform). Drag the waveform to scrub while stopped.

A deck playing out can be prepared too, but what you change is heard, and a yellow note says so.

## Performance layout

For playing out: **⇧⌘P**, **Mix → Performance Layout**, or the button beside the workspaces. The window goes full screen, the waveforms take the top half in high contrast (stronger beat and bar lines, a wider playhead, larger section names), and the decks and mixer sit below with bigger buttons, pads and readouts.

- **Tab** brings up the browser and puts it away again.
- **Esc** (or ⇧⌘P again) leaves the performance layout and full screen.

## Sets

A set is the DJ app's own document: its tracks in order, the transitions between them and your notes, saved as a `.marqueedjset` file wherever you like. Sets are not Marquee playlists and don't sync to them.

- **Making one:**
  - **New Set** (⌘N), then drag tracks in, or use **Add to set** anywhere.
  - Or **Build with AI…**: pick a length, a mix style and a shape, or type a request. To start from a particular track, right-click it and choose **Build a set from this track…**. The AI picks tracks that flow into each other, following the energy arc, and you can edit everything afterwards.
- **The set's shape:** a chart above the list shows each track as a bar as high as its energy and coloured by its key, the tempo as a dotted line, and the goal's arc dashed behind. A warning sign marks a weak transition (keys that clash, a tempo jump of more than 6 %, or a big jump or drop in energy). Hover over it for why, and click it to open that transition.
- **Editing:** reorder tracks, remove them, swap one for the selected or playing track, add notes, and set each transition's length and moves. **Keep deck A's hot cues in the set** saves a deck's cues with the set's copy of the track. ⌘Z undoes.
- **Playing it:**
  - **As written:** Autopilot performs it exactly.
  - **As a guide:** the next track is loaded for you and you mix.
  - **Adapted:** the AI may change tracks to fit how it's going.

## Recording

**Record** in the toolbar, or ⌘R, records the master output.

- **Formats:** WAV, FLAC or AAC 256 kbps (**Settings → Audio**).
- **Where:** beside the open set, or in **Music → Marquee DJ Recordings**.
- **Tracklist:** a text tracklist with times and a CUE sheet are saved beside the recording when you stop.

## Controllers

### Built in

These controllers are mapped as soon as they're plugged in, with no setup:

- Pioneer DDJ-FLX4
- Pioneer DDJ-400
- Numark Mixtrack Platinum FX (four decks, with its deck buttons)
- Numark Mixtrack Pro FX
- Hercules DJControl Inpulse 300
- Hercules DJControl Inpulse 500

**What's mapped:**

- Play, cue and sync.
- Hot cues (the pads in hot cue mode).
- Loop in, loop out and reloop, or the controller's loop buttons.
- Beat jump, and rolls on the Inpulse's roll pads.
- The tempo faders.
- The jog wheels.
- The mixer: trim, EQ, filter, channel faders, headphone cue and the crossfader, at full resolution where the controller sends it.
- The browse knob and load buttons.

The button and pad lights follow the decks.

**Jog wheels:**

- **Touch the top** to scratch. The record stops under your hand and follows it forwards and back. Let go and it plays on.
- **The side** nudges the beat into phase.

**Settings → MIDI:**

- **Built-in mapping:** turn it off.
- **Reverse tempo faders:** use this if moving the fader changes the tempo the wrong way.
- **Scratch sensitivity:** how far the record moves with the wheel.

The makers don't publish MIDI lists for these models, so the mappings follow the open-source Mixxx project's mappings for them. If a control doesn't do what it should, map it yourself (below): your own mapping always wins.

### Any other controller

Right-click any control in the window (a button, knob, fader, pad, an effect control, or the toolbar's pause button) and choose **Learn MIDI**, then move the control on your controller. **Settings → MIDI** lists your mappings and the last control moved, and the trash button removes one. Mappings are saved on this Mac.

## Keyboard shortcuts

Deck keys work wherever you are, except while typing in a text field. **Help → Keyboard Shortcuts** (⌘/) shows them too.

| Keys | What they do |
|---|---|
| Space | Pause or play the whole mix |
| Z X C | Deck A play, cue, sync |
| M N B | Deck B play, cue, sync |
| 1 2 3 4 | Deck A hot cues 1–4 |
| 7 8 9 0 | Deck B hot cues 1–4 |
| ← → | Nudge deck A (with ⇧, deck B) |
| Tab | Bigger browser (in Mix); in the performance layout, show or hide it |
| ⌘1 ⌘2 ⌘3 | Mix, Set, Autopilot |
| ⌘5 | Track prep |
| ⌘6 | Library on this Mac |
| ⌘4 | Two or four decks |
| ⇧⌘P | Performance layout (Esc leaves it) |
| ⌘N ⌘O ⌘S | New, open, save a set |
| ⌘Z ⇧⌘Z | Undo, redo (in a set) |
| ⌘R | Start or stop recording |
| ⌥⌘0 ⌥⌘1 ⌥⌘2 | AI off, Assist, Autopilot |

## Sound output

Choose any output the Mac offers in the toolbar or **Settings → Audio**: the built-in speakers, headphones, a USB audio interface, or AirPlay and Bluetooth speakers.

- **Headphone cue** needs an output with four channels, such as an audio interface. The master goes to outputs 1–2 and the headphones to 3–4.
- **AirPlay and Bluetooth add delay** (about 2 seconds for AirPlay). The output turns yellow to say so. That's fine for Autopilot and listening, but for mixing by ear use a wired output or an audio interface.

## Storage and playing offline

Tracks are downloaded whole before they play, so a playing deck never depends on the network. They're kept in a cache on the Mac, 20 GB by default. **Settings → Storage** shows how much is used, changes the limit and clears it. Autopilot keeps its next tracks downloaded, so it plays on if the server drops out. It just can't choose new tracks until the server is back.

Stems are kept as **Settings → Stems** says (see [Stems](#stems)), separately from the downloaded tracks.

Plays count in your Marquee history once a track has been heard for more than 30 seconds. Music on this Mac is played from its own files, so nothing is downloaded or cached for it.

## Troubleshooting

- **"The DJ app isn't turned on for this server"** or **"You don't have permission"**: see [Turn it on on the server](#turn-it-on-on-the-server), then click **Check again**.
- **"The DJ app can't play … files"**: the track is in a format the app doesn't play (Ogg, Opus, WMA and others). Marquee never converts files, so use another copy of the track.
- **A track on this Mac couldn't be analysed**: the Library workspace's **Show → Couldn't analyse** lists them with the reason. A damaged file, a track over 15 minutes or under 5 seconds, or one with no steady beat can't be analysed. **Try Failed Again** retries them.
- **A track shows Analysing for a long time**: check **Settings → Music → DJ app** on the server. If it says Soundprint isn't running or doesn't offer DJ analysis, update and start the Soundprint container.
- **Sync drifts or the beats look off**: fix the grid in [Track prep](#track-prep): set the tempo, put the downbeat on the first kick, and check it with the metronome. For a quick fix during a mix, the deck's **⋯** menu moves the grid 10 ms at a time. Your corrections are saved with your cues.
- **The tempo is double or half what it should be**: **÷2** or **×2** in [Track prep](#track-prep).
- **The sound drops out** (the load dot turns red): close other heavy apps, or use fewer key-shifted or key-locked decks at once.
- **A controller's tempo fader works backwards**: **Settings → MIDI → Reverse tempo faders**.
