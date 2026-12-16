<img src="docs/images/icon.png" width="128" alt="Song Stitcher icon: a white tape dispenser over two colored panels with a waveform">

# Song Stitcher

Song Stitcher is a Mac app that joins songs that run into each other, such as the opening tracks of a continuous album, into a single `.m4a` file. The music isn't re-encoded, apart from about a tenth of a second at each join.

The result is an ordinary AAC file that plays in Music and other players, with the segue intact even when the songs around it are shuffled.

It also has features for [Radiologik](https://macinmind.com/Radiologik) stations. Radiologik Scheduler treats every file as a separate song, so it can split up two tracks that belong together; once they're one file, they always play together. Song Stitcher also carries over Radiologik's own track settings, such as overlap and fades. See [Radiologik](#radiologik).

**[Download Song Stitcher 1.0](../../releases/latest)** (macOS 26 or later, Apple silicon or Intel)

## Contents

- [Install](#install)
- [Join two songs](#join-two-songs)
- [The window](#the-window)
- [Fine-tune a join](#fine-tune-a-join)
- [Radiologik](#radiologik)
- [Tags, artwork and file names](#tags-artwork-and-file-names)
- [Drag songs from Music](#drag-songs-from-music)
- [Limits](#limits)
- [Command line](#command-line)
- [Build from source](#build-from-source)
- [License](#license)

## Install

1. Download `Song-Stitcher-1.0.zip` from the [latest release](../../releases/latest) and open it.
2. Drag Song Stitcher to your Applications folder and open it.

The app is signed and notarized by Apple. macOS may ask for permission the first time you open songs from an external or network drive.

## Join two songs

1. Drag two or more `.m4a` tracks, or a folder of them, into the window. You can also drag songs [straight from Music](#drag-songs-from-music). Files dropped together are sorted by disc and track number. To change the order, drag one track onto another.
2. Click **Loop** to hear the join repeat. What you hear is the audio that will be exported.
3. If you hear a gap at the join, turn on **Trim silence**.
4. Click **Export…**. The save panel opens in the first track's folder.

Your original files aren't changed.

## The window

![The Song Stitcher window with two tracks loaded and its controls numbered 1 to 13](docs/images/overview.png)

1. **Tracks**, in playing order. Point at one to show its remove button.
2. **Join.** With three or more tracks there are several; click one to edit it.
3. **Trims** for the end of the first track and the start of the next.
4. **Waveform** around the join. Drag across it to hear any spot.
5. **Loop** (⌘L) plays the join over and over. The slider sets how much you hear, from 1 to 10 seconds. **Original** plays the untouched tracks back to back for comparison.
6. **Trim silence** removes near-silence on either side of the join.
7. **Notes** about the join, such as a jump in level or silence at the start of the next track.
8. **Artwork and tags** for the new file. Click a value to change it.
9. **Cue sheet and chapters.** The cue sheet lists each song's start time in the Lyrics tag, and you can edit it. Chapter markers let you skip between songs in players that support them.
10. **Radiologik track properties** that the new file will have. [More below.](#track-properties)
11. **Sound Check** value for the new file. [More below.](#sound-check)
12. **Join mode.** Leave this on Bridge for Radiologik. [More below.](#why-bridge-is-the-default)
13. **Export** (⌘E). The new file's name is at the left.

## Fine-tune a join

Each join has its own settings, and changes are heard on the next pass of the loop.

![The join controls with Trim silence on, above two close-ups of the waveform: before, with 120 ms of silence after the join, and after, with the silence gone](docs/images/join.png)

**Trim silence** suits tracks that were ripped with a short gap. **Below** sets how quiet the audio has to be to count as silence, and **keep** sets how much of it to leave beside the music.

**The trims** above the waveform cut into the music itself, which helps when the beat doesn't land quite right. An arrow moves that edge of the join 1 millisecond in the direction it points. Shift-click moves it 10, and dragging sideways on an arrow moves it continuously.

**Reset Join** puts everything back for that join.

## Radiologik

### Track properties

Radiologik keeps its own settings for each track, such as overlap and fades, inside the audio file. Song Stitcher reads them from your originals and writes the right ones to the joined file, so it comes in like the first song and goes out like the last.

![The Radiologik section of the window, above a diagram: the joined file takes ramp, start trim and fade in from track 1, and overlap, end trim, fade out and hint from the last track](docs/images/radiologik.png)

If neither the first nor the last track has any Radiologik properties, the switch is unavailable and nothing is written.

### Track Prep

Track Prep's loudness results aren't copied, because they were measured on one song and would be wrong for the joined file. If you use Track Prep for loudness, run it on the exported file. Song Stitcher reminds you when one of your tracks has Track Prep results.

### Sound Check

If every track has a Sound Check value, from iVolume for example, Song Stitcher measures the songs and writes a new value for the joined file. In tests on eight joins, it came within 0.1 dB of the value iVolume gave the same file.

One value has to cover the whole file, so a quiet song joined to a loud one plays quieter than it would on its own. The app shows how far each song shifts, and a yellow warning appears when their values are 6 dB or more apart. Song Stitcher never changes the level of the audio itself.

If any track has no Sound Check value, none is written. Run iVolume on the exported file instead.

### Why Bridge is the default

AAC files have a little padding at the start and end. Players are supposed to skip it, but when two files are simply put end to end, the padding is in the middle and you hear a hiccup.

| Join mode | What it does | In Radiologik |
|---|---|---|
| **Bridge** | Re-encodes about a tenth of a second across the join and copies everything else unchanged | Seamless |
| **Exact** | Copies everything unchanged and marks the padding to be skipped | Hiccups, because Radiologik DJ ignores the marks |

Use Exact only for files you'll play in Music or Quick Look and want to keep completely lossless.

### Put the joined song into rotation

1. Add the exported file to your Music library.
2. Add it to the playlists that Radiologik Scheduler uses.
3. Take the separate tracks out of those playlists, so the same song can't come up twice.

## Tags, artwork and file names

Song Stitcher fills in the tags for you:

- **Title** is both titles with a slash, such as "Slack Water / Slow Tide".
- **Artist** and **Composer** list everyone once, joined with "&".
- **Album, year, genre, artwork** and other album details come from the first track.
- **Track number** is one more than the album's track count, so the joined file sorts after the album's own songs.
- **BPM** is kept when the songs are within 1 BPM of each other. Otherwise it's left blank.
- **Comments** and other tags about a single song are kept only when every track has the same one.

The file name follows Music's style, such as `10 Slack Water _ Slow Tide.m4a`.

To replace the artwork, drop an image on it. After you edit a tag or the artwork, an arrow beside it puts the original back.

Choose which tags appear, and in what order, in **Settings → Tags**. Drag tags between the columns, or double-click one to move it. Tags with the orange symbol are always written to the file, even when they aren't in your list. The others are written only when they are.

<img src="docs/images/settings-tags.png" width="520" alt="The Tags settings, with Your Tags on the left and Available Tags on the right">

## Drag songs from Music

You can drag songs from the Music app into Song Stitcher. Songs that are downloaded to your Mac open from Music's own files.

If your library is in iCloud but you keep the original files on another drive, turn on **Settings → Library → Use alternate Music Library files** and choose the folder that holds them. Song Stitcher then looks there first for each song you drag in, and exports next to the original by default. The folder needs to be organized the way Music does it, as Artist › Album › Song.

<img src="docs/images/settings-library.png" width="520" alt="The Library settings, with the alternate files switch, the music folder and the drive's status">

If the drive isn't connected, Song Stitcher connects to it when you drag songs in. While you work with songs on a network drive, the drive's name appears beside the waveform controls.

## Limits

- Only AAC files (`.m4a`) can be joined. MP3, Apple Lossless and protected Apple Music downloads can't.
- All the tracks in a join need the same sample rate and number of channels.
- Song Stitcher doesn't add crossfades between songs or match their volume. Both would mean re-encoding the music.

## Command line

The source includes `stitch`, a command-line tool that uses the same join engine:

```sh
stitch --trim-silence "03 Slack Water.m4a" "04 Slow Tide.m4a"
```

`stitch --report` shows what each join would do without writing a file, and `stitch --help` lists the other options. It isn't part of the app download. To build it, run `swift build -c release --product stitch` in the repository folder; the tool is then at `.build/release/stitch`.

## Build from source

You need Xcode 27 on macOS 26 or later.

- Open `App/SongStitcher.xcodeproj` and run the SongStitcher scheme.
- `swift test` in the repository folder runs the tests. They generate their own audio.

| Folder | Contents |
|---|---|
| `Sources/SongStitcherCore` | The join engine, tags, Sound Check and Radiologik properties |
| `Sources/stitch` | The command-line tool |
| `App` | The Mac app. The Xcode project is generated from `project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen), so make project changes there. |
| `Icon` | The app icon, for Icon Composer |

`release.sh` makes a signed and notarized build, and needs a Developer ID certificate.

## License

Song Stitcher is available under the [MIT License](LICENSE).

It's an independent app and isn't affiliated with Radiologik or MacinMind Software.
