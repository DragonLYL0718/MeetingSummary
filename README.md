# MeetingSummary

Record or import a meeting, follow the transcript as people speak, and turn one or more recordings into a summary with decisions, timestamps, and to-dos. Each project can keep its own vocabulary, speaker names, and notes for the next meeting.

[Open the web app](https://meeting.rayleigh-lin.top) · [Releases](https://github.com/DragonLYL0718/MeetingSummary/releases) · [Developer guide](app/README.md) · [MIT license](LICENSE)

## Record your first meeting

1. Open the web app or install a build below. You can record audio without an account or API key. Leave **Default audio retention** set to **Keep on the recording device** if you want to transcribe it later.
2. For Gemini, create an API key in [Google AI Studio](https://aistudio.google.com/). Open **Settings → Models and API key**, paste the key, and choose **Save and verify**. For captions without a key, use [local language packs](#local-language-packs) or the system services on supported [iPhones and iPads](#iphone-and-ipad) and [Macs](#on-device-captions-on-mac).
3. Choose **Start recording** or **Import audio file**. On desktop, select the microphone, system audio, or both on the Home page. During a recording, you can pause, add markers, and turn on translation.
4. Save the recording to a project or leave it in **Unfiled**. Open the recording to review the transcript, jump to a sentence in the audio, or choose **Summarize**.

The [default models](app/lib/settings/settings.dart) are `gemini-transcribe-live-1` for live transcription, `gemini-transcribe-1` for refinement, `gemini-3.5-flash-lite` for translation, and `gemini-3.8-flash` for summaries.

In **Settings → Models and API key**, each step has an optional **Fallback** model. Choose **No fallback** (the default) to stop that step on a rate limit (429). With a fallback selected, the app switches once and uses it for the rest of the task. If it also reaches its limit, requests stop. Audio capture continues even if live captions or translation stop. A new task starts with the primary model. Interface translation and language lookup share the translation settings.

## Platforms and downloads

The [Releases page](https://github.com/DragonLYL0718/MeetingSummary/releases) lists public installers when available. For Android, download `MeetingSummary.apk` and follow the system prompts. For Windows x64, run `MeetingSummary-Setup-x64.exe`. It installs for your user account and may need internet access to install Microsoft Edge WebView2. Windows can show a publisher warning for unsigned installers. Check the download source and the release checksums before running an installer.

On Android and Windows, go to **Settings → Software updates → Check for updates**. Review the release notes and file size, then choose **Download and install** or **Update later**. You can cancel an active download. If recording or processing is still active, finish it before choosing **Install update**. Android may ask you to allow installs from MeetingSummary and confirm the upgrade. Windows closes the app, updates it in place and reopens it.

Automatic checks run at startup at most once a day after a successful check. You can turn them off on each device and still check manually. Checks contact GitHub without sending meeting content or account credentials. Downloads start only when you choose them.

**Moving from a development build** — Android requires a compatible signing certificate for an in-place upgrade. Save irreplaceable recordings and unsynced changes before removing an older build. Routine sync excludes audio. Switching from the Windows portable folder to the installer can require voiceprint authorization again.

### Development builds

Open a successful [Build run on main](https://github.com/DragonLYL0718/MeetingSummary/actions/workflows/build.yml?query=branch%3Amain) and download the artifact for your platform. GitHub requires sign-in for these temporary downloads.

| Platform | Artifact | Installation and audio capture |
| --- | --- | --- |
| macOS | `MeetingSummary-macos` | Extract `MeetingSummary.app` from the included ZIP. The build is not notarized. System audio requires macOS 13 or later. Grant **Screen & System Audio Recording** access and restart the app. |
| Windows | `MeetingSummary-windows-setup` or `MeetingSummary-windows` | Run the setup executable or extract the entire portable folder and run `meeting_summary.exe`. System audio follows the default playback device. |
| Android | `MeetingSummary-android` | Install `app-release.apk`. Ordinary CI builds use a debug signing key. Android captures microphone audio only and shows a notification while recording with the screen locked. |
| iPhone and iPad | [Build with Xcode](app/README.md#ios-development) | Requires iOS or iPadOS 15 or later. CI checks an unsigned build. Installation on a device requires signing. |
| Web | `MeetingSummary-web` | Use the [hosted app](https://meeting.rayleigh-lin.top) or serve the extracted files over HTTPS. The browser captures microphone audio only. |

## Local language packs

1. In **Settings → Live services**, select **Local** independently for transcription and translation. Choose one spoken language for local captions. You can override it for a project without changing the languages used for Gemini refinement.
2. Choose a translation target and enable live translation if you want bilingual captions. Download the suggested packs before recording or open **Manage language packs** to search, check sizes and delete unused packs. Downloads begin only when you request them.
3. If a pack is missing, start recording anyway. You can download it from the live page. Transcription starts with new audio once the speech pack is installed. A missing translation pack leaves the original captions visible. Earlier gaps are not filled automatically. Keep the audio if you might need to recover missing text later.

The [Vosk speech catalog](app/assets/local/speech/catalog.json) covers 29 languages. The [Mozilla translation catalog](app/assets/local/translation/catalog.json) has 114 directions between English and 57 other language codes, counting Simplified and Traditional Chinese separately. For Japanese to Chinese, download Japanese speech, Japanese to English and English to Chinese. The app reuses the English to Chinese pack and saves only the final translation alongside the original. Esperanto, Georgian, Kazakh, Kyrgyz, Tajik and Uzbek currently have local speech packs only.

Packs are shared by libraries on this device. Mobile systems and browsers may evict cached files. On the web, open the app and install packs while online, then keep the tab open for offline use. See [runtime requirements and tested combinations](app/README.md#local-caption-checks).

**Privacy.** Local services process audio or captions on this device and never fall back to Gemini. Selecting Gemini for either live service sends that service its input. Import, refinement, summaries and optional sync keep their existing settings. To keep a meeting on the device, select local services, disable automatic refinement and sync, and avoid cloud actions.

## iPhone and iPad

- **Recording.** Tap the microphone and allow access. You can lock the screen during a recording. The app uses the active microphone, including compatible Bluetooth headsets. It does not capture another app's call audio. After an interruption, check the timer and tap **Resume** if recording is still paused.
- **Siri and Shortcuts.** On iOS 16 or later, say “Start recording in MeetingSummary” or use **Start recording** in Shortcuts. Unlock the device when prompted. The app opens before recording starts.
- **Live Activities.** On supported devices running iOS 16.2 or later, the Lock Screen and Dynamic Island show the timer and recording or pause status. Meeting titles, speech and speaker names stay off these displays.
- **File import.** Choose **Import audio file** in the app or share one audio or video file to MeetingSummary. For a shared file, open **Unfiled → Shared files**, select the file and choose a destination in the current library. A shared copy stays on this device until you import or discard it. If a Gemini key is configured, importing starts transcription.
- **On-device captions.** On supported devices running iOS or iPadOS 26 or later, choose **iOS** separately for live transcription and translation in **Settings → Live services**. The first speech language is used, falling back to the device language. The first use may download a speech model. Download both translation languages in **Settings → Apps → Translate → Languages**. Turn off **Refine automatically after saving** if you want to keep an on-device recording out of Gemini.

## On-device captions on Mac

On a supported Mac running macOS 26 or later, open **Settings → Live services**. Choose **Gemini**, **Local** or **macOS** separately for transcription and translation. Both default to Gemini. Changes apply to the next recording in this library.

- **Transcription** uses the first speech language set for the project or, if the project has no preference, the first language in Settings. With neither set, it uses the Mac's language. The first use may download a speech model. The app buffers up to one minute of audio for live transcription while the model loads.
- **Translation** uses Apple's installed language models. [Download both languages](https://support.apple.com/guide/mac-help/mchldd8b3c15/mac) under **System Settings → General → Language & Region → Translation Languages**. Choose a translation target on the Home page or in project settings, then turn on live translation.
- **Recording** continues if a system service fails. The app shows a warning and keeps the selected service. Automatic refinement still uploads the saved audio to Gemini when enabled with an API key and an audio retention policy that allows refinement. To keep audio on this Mac, turn off **Settings → Transcription and audio → Refine automatically after saving** and use macOS for live transcription.

## Working with projects

- **Star projects.** Click the star that appears when you hover over a project, tap the star on its card, or choose **Star project** from its menu. New stars go at the end of the pinned group. Drag starred projects to arrange them independently of the sort menu. Their order syncs with your account. Click the star again to return a project to the regular list.
- **Sort projects.** Use the sort menu next to **Projects** to show recently updated projects first or sort by creation date in either direction. Recent activity includes saved recordings, transcripts, summaries, to-dos, and project memory. Press and hold an unstarred project, then drag it to switch to **Manual order**. Switching to a date sort keeps your manual order for later. Both preferences sync with your account.
- **Manage a project.** Right-click a project or use its **…** menu to check activity and recording totals, rename it, open its settings, or archive it. Archiving keeps the project's data. Open **Archived projects** beside the sort menu to view or restore it.
- **Add a to-do.** Open a project's **To-dos** tab and select **Add to-do** or **+**. Enter the task and optionally an owner and due date. From **Home** or the main **To-dos** page, you can choose a project or leave the task **Unfiled**. No recording or summary is required.
- **Review a transcript.** The live transcript can show the original text alongside a translation. After saving, refinement adds speaker labels and timestamps. Long recordings are processed in 14-minute chunks on native apps and 5-minute chunks on the web. Speaker numbers can change between chunks.
- **Retry refinement.** Open the recording to see the current time range, completed chunks, retry counts, and countdown. While the app is running, temporary service and network errors retry the current chunk until it succeeds or you choose **Stop refinement**. Delays grow from 2 seconds to 1 minute, or longer if Gemini requests it. Invalid credentials and requests fail immediately. An empty response gets two retries because a chunk may be silent.
- **Resume refinement.** Completed chunks stay on this device. After stopping or reopening the app, choose **Resume refinement** to continue from the unfinished chunk. Changing the primary model, transcription languages, or vocabulary starts a new pass. You can change the fallback and keep completed chunks. The previous transcript stays available until the full pass succeeds. Deleting the audio also clears saved progress.
- **Combine recordings.** Select the parts of an interrupted meeting and summarize them together. Choose a template for a meeting, interview, or lecture, or supply your own instructions.
- **Keep project context.** Set the project's languages, custom terms, speakers, and summary instructions. Review suggested changes to project memory, accept or dismiss each change, and restore earlier versions.
- **Choose a language.** English and Simplified Chinese are built in. Gemini can translate the interface into other languages and the app caches the result. You can enter speech and translation languages by name.

## Take notes during a recording

Choose **Take notes** and start typing. Each note shows the recording time of the first character. The timestamp is a label. Choose **Add note** to start another one or **Done** to keep the last entry and return to the recording. Drafts stay on this device until you confirm the recording save. If the app closes unexpectedly, open the recording to save or discard recovered notes.

In the recording details, add, edit or delete notes. During playback a new note uses the position where you start typing. Without audio, enter a time within the recording. Removing the audio keeps the notes. Deleting the recording removes its notes.

## Update, translate and share a summary

Summaries use saved notes alongside the selected transcripts. Information supported only by a note belongs under open questions with a personal-note label and timestamp. Check the wording before sharing. Saved generation prompts can retain earlier note text even after a note changes or is deleted.

Choose **Edit summary** to edit the original Markdown and **Preview** to check its appearance. Use `- [ ] Send draft @Sam 📅 05/11` for an open task and `- [x]` for a completed one. Review task changes when saving. Removing a line keeps the global to-do unless you explicitly choose to delete it. Editing a linked to-do in the global list changes its task line and leaves the surrounding meeting record intact.

After a note changes, choose **Update now** to review suggested changes against your latest saved summary. **Update later** keeps the current text and an entry point for a later review. Only applying the preview changes the summary and its original-language links.

Open the same recording or select the same set of recordings in a project. **Summarize again** lets you update a specific summary or save a separate one. Updating replaces that summary after generation succeeds. Existing to-dos keep their status. Review the new suggestions to add any you want.

Choose **Add language** to translate the summary and its current to-dos with Gemini. After saving edits, use **Sync now** to update selected languages or **Sync later** to keep the previous translations. Switching languages and reopening a link do not request a new translation. Use **Sync translations** when ready. Translating uses your Gemini quota.

**Share link** requires a [configured sharing service](sharing/README.md). Pick a language and expiration, preview the content, then create the invitation. Readers can open it without an account. They see the selected summary and its to-dos, including any note-based text and its source labels. The full note list and generation prompt stay private. An older translation link can still show deleted details until the new translation is published. Revoke the link if access must end sooner.

- **Password protection** generates an editable password. The invitation puts the password on a separate line. Clear **Include password when copying** to copy only the URL and send the password separately. Anyone with the complete invitation can read the summary.
- **Shared links** lets you copy an invitation again, change its expiration or revoke it. Each link follows updates to its own summary. An authorized device must run the app online to publish changes. If translation or publishing fails, readers see the last successful copy. Revocation takes effect when the service confirms it and cannot erase downloaded copies.
- **Settings → Account and sync → Authorize link management** lets a second device request access on the same Firebase account. Scan or paste its code on an authorized device, compare the digits and approve it. Keep at least one authorized device. Losing all local keys prevents management of existing links. Links created in a local library stay under that device's control.

## Recognize speakers across meetings

Get permission from everyone whose voiceprints you plan to save. Recognition and automatic learning both start off on each device.

1. **Try one recording.** Open a refined transcript with speaker labels and audio on this device. Select **Extract and learn voiceprints → Learn once**. This works with an empty library, runs locally without another transcription request and leaves your settings unchanged.
2. **Review one recording.** Open **Manage voiceprints → This recording** to see unassigned speakers, suggestions and automatic matches for the selected transcript. Expand a group to read its turns and play excerpts if the original audio is on this device. Choose **Assign speaker** or **Review** to confirm, correct or mark the whole group unknown. Each saved decision clears that group from the list.
3. **Name a speaker.** In **People and settings**, select the pencil next to a profile marked **Needs a name**. You can also tap a speaker in the transcript and choose **Name or merge this person**. Listen to the samples before merging profiles. A changed name applies to all turns linked to that profile.
4. **Learn from future meetings.** Open **Settings → People and voiceprints → Manage voiceprints**. Turn on **Recognize speakers on this device** and **Automatically learn voiceprints after refinement**. Learning runs before the audio retention policy removes a recording. Learning pauses while any encrypted voiceprints are locked. Turning learning off keeps saved samples.

Live names are provisional. You can revisit any decision by tapping the speaker in the transcript. Correcting an assignment removes available samples learned automatically from those turns. **Match unnamed speakers** checks existing voiceprints without adding samples.

Learning looks for clear 5–10 second excerpts, skips likely noise and overlapping voices, and avoids near duplicates. It creates unnamed profiles for new voices and adds samples to existing profiles only when the evidence agrees. Automatic learning adds up to three samples per person from one recording and stops at ten per person. Short, noisy or ambiguous speech can produce no new samples. A speaker may have more than one profile if the match is uncertain.

New profiles belong to the recording's project. Matching checks project members first, then people who allow recognition across projects in the same library. A profile created in an unfiled recording stays limited to that recording until you add it to a project or allow cross-project recognition.

For manual enrollment, tap a speaker, choose a name, preview a clear excerpt and select **Save this voiceprint**. You can also add a person in settings and record 10–30 seconds of solo speech. The app keeps the voiceprint and discards this standalone recording.

Open a person in settings to select and delete individual voiceprints. This keeps the person, recordings and existing transcript names. Deleting a recording removes access to its preview. Delete its voiceprints separately if you want to stop using them.

Names, project memberships and assigned speakers sync with your account. Voiceprints stay local unless you set up **Encrypted voiceprint sync**, which encrypts existing samples and syncs them on the same account. Unlocking also adds any new local samples to encrypted sync. Deleting a synced voiceprint also removes it on other devices when they sync.

### Encrypted voiceprint sync

1. Update your devices and publish the latest [Firestore rules](firebase/firestore.rules) in your Firebase project, including existing projects. Sign in and finish syncing. In **Settings → People and voiceprints**, choose **Set up encrypted sync**. The app generates the keys and a recovery code. Save the code in a password manager before you confirm. If you already use a passphrase, unlock your older voiceprints first and choose **Enable device authorization**. Keep the old passphrase for any older samples that arrive later.
2. On a new device, sign in to the same Firebase project and account. Choose **Use another device**. On an authorized device, choose **Authorize a device**, scan or paste the code, compare the digits and approve. Alternatively, select **Also authorize voiceprint sync** during QR sign-in and confirm **Sign in and unlock** on the receiving device. Only approve devices you trust.
3. The app remembers each account's unlock across restarts, including offline. Choose **Lock on this device** to stop automatic unlock. Replacing the macOS app bundle or Windows installation folder, reinstalling the app or clearing browser site data can require a new authorization. On a shared device, lock voiceprints before signing out.
4. Without another authorized device, choose **Recover voiceprints** and enter the generated code. You can also use a previously registered passkey or an optional local Touch ID or Face ID backup on supported devices. Losing every authorized device and recovery method makes the new encrypted samples unrecoverable, even if you reset your Firebase password.

In **Devices and recovery**, revoke a lost device or rotate keys for all remaining devices. Save the new recovery code. Rotation replaces the previous code, passkey and biometric recovery options, and re-encrypts accessible samples as devices sync. It cannot erase copies already held by another device. A revoked device can still use its old local copy while offline. Revoking voiceprint access leaves the Firebase login intact.

## Data and privacy

MeetingSummary stores your library locally. Native apps save audio as WAV files. The web app stores audio in the browser, so clearing site data removes local recordings. Budget about 115 MB per hour of audio.

- **Gemini** receives audio for transcription and the relevant text for translation and summaries. Summary requests can include project memory, instructions, and transcripts. Review your provider's data settings before processing sensitive meetings.
- **Link sharing** sends an encrypted copy in the chosen language to Cloudflare D1. The sharing service stores expiry and update metadata. It does not receive the reader key, password, source recordings, transcripts, project memory or generation prompt. The browser decrypts the copy locally. Optional Firebase sync stores your private summaries, translations and encrypted link management credentials separately.
- **Audio retention** can be set globally or per project. Keep audio, delete it after successful refinement, or keep only text. In text-only mode, saving a nonempty live transcript removes the audio. If there is no text, choose **Keep audio for retry** or **Discard**. Imports and retries keep the audio if transcription fails or returns no text. A successful retry applies the current project’s retention setting.
- **Firebase sync** is optional. It copies projects, recording metadata, transcripts, summaries, project memory, to-dos, and account settings. Routine sync excludes audio files, the Gemini API key, Firebase configuration, the audio source, on-device live service choices, and cached interface translations. Device sign-in can transfer the Gemini key separately.

## Optional sync across devices

1. Create a project in the [Firebase console](https://console.firebase.google.com/). Enable **Email/Password** or **Google** in Authentication. For Google sign-in, authorize the web app's hostname or `localhost` for native apps.
2. Create the default Firestore database in production mode. Copy the **Web API Key** and **Project ID** from your project's general settings into **Settings → Account and sync**.
3. Choose **Firestore rules → Copy all rules → Open rules editor**. In a new project, replace the starter rules with the copied [rules](firebase/firestore.rules) and choose **Publish**. Preserve any custom permissions when updating a shared project. Only a project administrator needs to publish each update, once per project. Create an account or sign in.
4. On another device, use the same account or choose **Sign in with QR code**. On the signed-in device, choose **Add a device**, verify the request, and approve it. You can paste the code if a camera is unavailable. **Also send the Gemini API key** is selected by default when a key is available.

### Checking Firestore access

After signing in, look for a warning by **Settings**. Open **Account and sync → Firestore rules** to review the included version and the result of the read checks. If ordinary sync works but voiceprint authorization is denied, ask the project administrator to update the rules. If access is too broad, review the project's permissions before sharing data. After publishing, choose **Check access again**, then retry the operation. A successful read check cannot verify the deployed rules text or all write permissions.

### Settings across devices

Once you sign in, settings sync automatically with your meetings. **Sync now** also includes settings. Devices on the same account share all four model choices, your languages for the interface, transcription, and translation, your theme, and your preferences for live translation and bilingual display.

**Automatic refinement and default audio retention also sync.** Changing these on one device can affect whether other devices send future recordings to Gemini for refinement or delete the audio after saving or refining. Projects can override the default retention policy.

On the first sync after upgrading, existing cloud settings take priority. This device fills in missing settings only where its saved preferences differ from the defaults. After that, sync compares edit times for each setting separately, so changing the theme on one device and the summary model on another keeps both edits.

### Firestore storage

After sync, **Settings → Account and sync** estimates the space used by this account's documents and [default indexes](https://firebase.google.com/docs/firestore/query-data/index-overview). It applies the [Firestore storage rules](https://firebase.google.com/docs/firestore/storage-size) to the synced local copy without extra Firestore reads. The estimate includes soft-deleted records and excludes audio, voiceprint authorization documents and QR handshakes. Custom indexes and other accounts can change the project total. If you have console access, choose **View project usage in Firebase** to check the whole project.

### Local and signed-in libraries

Each Firebase project and user ID has a separate library, including local audio, pending edits, the Gemini key, and recording preferences. Sign out to return to the local library. Sign back in to resume that account’s pending changes. Signing out leaves its files on this device. Finish recordings and wait for background jobs before switching accounts. Use one open app window or tab per library when recording.

**Upgrading from a shared library.** If the saved account matches all previous sync records, the app asks whether to connect the existing library. Choose **Connect and sync** only if all meetings belong to that account. After verification, pending edits can upload. Choose **Keep separate** to leave those meetings and their audio in the local library. The app also keeps the library local if the account or sync history is missing or ambiguous. This is a one-time choice. It does not remove copies already uploaded by earlier versions.

### Concurrent edits

Sync compares each record’s edit time. The newer version wins, and the cloud version wins a tie. Changes to different fields on the same record are not merged. Keep device clocks accurate. If another device changes the cloud version during an upload, the app rereads it before retrying.

The first sync after upgrading checks the full history. Later syncs use both edit time and server upload time to find delayed offline changes. This adds Firestore reads, including a check before uploading pending changes. Update all devices to benefit from these checks.

## Run from source

CI uses Flutter 3.50.3 with Dart 3.14.3. Start in the repository root.

```sh
cd app
flutter pub get
flutter run -d macos
```

Replace `macos` with `windows`, `chrome`, or an Android or iOS device ID from `flutter devices`.

The [developer guide](app/README.md) covers the source layout, checks, and release builds. The [original architecture proposal](docs/architecture.html) is in Chinese. The [Figma screen index](https://www.figma.com/design/La19hlUs0buRazCRTcA2qX/MeetingSummary-App-Design?node-id=75-170) links to the editable designs. Update the affected frames and shared components with each UI change. The [original mockups](docs/design/) are historical snapshots.
