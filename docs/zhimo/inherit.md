# Carry settings and chats from Hammerspoon Natsume to NatsumeAIRI

`scripts/natsume/inherit.py` reads the data of the old app and writes files that NatsumeAIRI imports.
It never writes to the old data. Nobody has run these steps on a Mac yet.

## What carries over

| Item | Source | Target | Result |
| --- | --- | --- | --- |
| Persona, name, "about me" | `persona.md`, `chat.name`, `chat.about` | AIRI character card | Converted |
| Chat history | monthly chat record files | chat sessions of that card, one for each month | Converted |
| Long-term memory | the memory file in the chat directory | character card text | By hand |
| Chat temperature, chat model | `chat.temperature`, `ask.model` | Consciousness page | By hand |
| Voice and speech input | `voice.*`, `listen.hold`, `listen.wake`, `listen.asr` | Speech and Hearing pages | By hand, see [voice-loop.md](voice-loop.md) |
| Shortcuts | `launcher.hotkey`, `listen.hold` | System → window shortcuts | By hand |
| Character assets and motion lists | `zhimo.assetsRoot`, `enabled.json`, `feedback-table.json` | `natsume-renderer-host-config.json` | By hand |
| Chat rules | `chat-rules.md` | character card text | By hand |
| Menu, actions, speech vocabulary, other `desktop.*`, `roam.*`, launcher settings | settings and plugin files | none | Not supported. The old app keeps them. |
| Cards and reminders in chats, Japanese text | chat record files | none | Not supported. The report counts them. |
| Faces and send states of chat lines | chat record files | none | Not supported. The report does not count them. |
| Keychain and provider keys | keychain | none | Excluded. Enter them again. |
| Machine paths, size, position, drafts, caches, logs, locks | local state | none | Excluded |

The report of a run lists each item with its status and a count. It holds no message text and no paths.

## Why the tool does not use "import from other apps"

Settings → Data has an import from other AI apps that only adds chats. It needs the Cloud feature flag `chat-migration`,
so an isolated app cannot open it. The tool uses the chat file import of the app.

That import replaces every chat on the device. So the tool starts from an export of the target and keeps each chat in it.
Make the export just before the import. A chat that you write between the export and the import is lost.

## Persona file

The `card` command reads `persona.md` from the folder that `--prefs-dir` names.
The persona is the `text` code block below `## persona`. Without this block, the command stops with an error.
This example is a complete file:

````markdown
## persona

```text
You are a helper. Answer in short sentences.
```
````

## Steps

Use a new data directory for the trial (`NATSUME_USER_DATA_PATH` of `scripts/natsume/install.sh`).
The chat records are in `~/Library/Application Support/zhimo-natsume/`, in the chat folder.
Give each command its own empty `--out` directory. Put it in a temporary folder, not below `~/Library`.
The output holds private text. Keep it on the machine and delete it after the trial.

1. Preview. Nothing is written.

   ```sh
   python3 scripts/natsume/inherit.py card --prefs-dir <prefs checkout>
   ```

2. Make the card, then import `natsume-card.zip` in Settings → AIRI Card. Activate the card. Open its chat before you go on.
   The chat export then holds the card, and the old chats cannot go to the wrong card.

   ```sh
   python3 scripts/natsume/inherit.py card --prefs-dir <prefs checkout> --out <out>/card
   ```

3. Export the chats of NatsumeAIRI in Settings → Data.
4. Add the old chats to that export. Without `--out`, the command is a preview.

   ```sh
   python3 scripts/natsume/inherit.py chats --chat-dir <chat folder> --prefs-dir <prefs checkout> \
     --base <export file> --out <out>/chats
   ```

   With more than one card, the command lists each card id with its chat count and its newest chat time.
   Run it again with `--character-id`. The card that you activated has the newest time.

5. Import `natsume-chats.json` in Settings → Data.

A second run skips each month that the target already has. It does not add new lines to such a month.
The report counts them as `messages not added`.

## Go back

- To get the chats from before the import, import `rollback-chats.json` in Settings → Data.
  It also removes each chat that you wrote after the export.
- To remove the card, delete it in Settings → AIRI Card.
- To go back to the old app, quit NatsumeAIRI. The tool did not change the old data.

The switch of the real daily data directory is not part of these steps.
