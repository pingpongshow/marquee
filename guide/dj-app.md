# DJm Studio (optional)

DJm Studio is a Mac app for mixing music like a DJ: two or four decks, beat-sync, stems, effects, controllers, sets, recording, and an AI that suggests what mixes next or DJs a whole set on Autopilot.

Until Marquee 1.16.1 it was part of Marquee, called **Marquee DJ**. It's now a project of its own, developed and released at **[pingpongshow/DJm-Studio](https://github.com/pingpongshow/DJm-Studio)**, and it no longer needs Marquee: it can mix music in folders on the Mac on its own, this server's music, or both.

- **Download:** from [DJm Studio's releases](https://github.com/pingpongshow/DJm-Studio/releases). Marquee's own releases up to 1.16.1 included it as `Marquee-DJ-<version>.dmg`; later ones don't.
- **How to use it:** see the [DJm Studio guide](https://github.com/pingpongshow/DJm-Studio/blob/main/GUIDE.md).
- **Coming from Marquee DJ:** DJm Studio replaces it. Your sign-in, sets, cues, stems, samples, MIDI mappings and settings carry over, and recordings move from Music → Marquee DJ Recordings to Music → DJm Studio Recordings the first time you record. You can delete Marquee DJ from Applications afterwards.

## Using it with this server

Everything the app needs from Marquee stays here:

1. **Turn on the DJ app:** **Settings → Music → DJ app** (see [Media settings](settings-media.md#dj-app)). Soundprint then analyses every track's beat grid, key, energy, sections and mix points for it.
2. **Let people use it:** admins always can. Give anyone else **Can use the DJ app** in [Users](settings-server.md). Not for kids' profiles.
3. **Sign in:** in DJm Studio, sign in to this server as you would in the Marquee app. People's cues, loops and beat grid corrections are kept on the server.
