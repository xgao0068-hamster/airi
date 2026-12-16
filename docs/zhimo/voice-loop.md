# Push to Talk, transcription, and spoken replies in NatsumeAIRI

This page gives the settings, the failure feedback, and an isolated test run.
It comes from a reading of the code. Nobody has tried these steps on a Mac yet.

## Version

The voice, hearing, and speech stores did not change between `7e6c9443` (0.16.1) and `1f963758` (0.16.2). The speech providers did not change either.
The settings below apply to both builds.

## Chain and settings

Push to Talk records, Apple Speech transcribes, the text goes to the current chat, and the stage window speaks the reply.
The app already has the whole chain. With the default settings it does not run to the end.

| Setting | Default | Set to | If you do not change it |
| --- | --- | --- | --- |
| Hearing → input mode | Always on | Push to Talk | The microphone stays open. The app does not register the key. |
| Hearing → transcription provider | None | Apple Speech (macOS 26 or later) | A press only asks you to set up a provider. |
| Apple Speech locale | `en-US` | The language that you speak, for example `zh-CN` | The app reads your speech as English. |
| Hearing → transcribed text → auto send | Off | On | The release makes a draft. You get no reply until you send it. |
| Chat model | None | A provider and a model that work | You get no reply. |
| Speech provider | None | See the next section | You get a text reply only. |

Other conditions:

- Turn on the main microphone switch.
- The default Push to Talk keys are Ctrl+Shift+Space. Change them in Settings → System → window shortcuts. Keep your existing Hammerspoon bindings.
- The global key needs the Accessibility grant. Recording needs the Microphone grant.
- A hold shorter than 0.3 seconds cancels the input.
- If the character card selects its own voice, the reply uses that voice.
- Only the stage window speaks. The app also speaks the reply to a typed message.

## Reply voice

- **Kokoro TTS**: runs inside the app and needs no key. The first use downloads a model. `kokoro-js` 1.2.1 has English voices only.
- **OpenAI Compatible**: any server that has `/v1/audio/speech`.
- **The original Natsume voice**: you cannot connect it by settings. It uses Fish Audio (a paid key) and a local GPT-SoVITS server (`/tts`).
  The app has no Fish Audio provider. The GPT-SoVITS API does not have the OpenAI shape. An adapter is a separate task.
- The app also has paid cloud speech providers. This change turns none of them on.

## Failure feedback

| Situation | What you see |
| --- | --- |
| Recording | A small voice capsule (inlay) opens when capture starts. |
| No transcription provider | A press shows a message that asks you to set one up. |
| Recognition or capture error | The stage window shows an error message. |
| The key did not register | Settings → System → window shortcuts shows the reason. |
| No Accessibility grant | macOS asks for the grant. Settings → System → window shortcuts shows that AIRI cannot read global keys. |
| No Microphone grant | A press shows an error message from the capture. Not tested. Write down the text. |
| Speech is not set up | A text reply only. The console logs `Speech output is unavailable`. |

## Isolated test run

`scripts/natsume/voice-loopback.py` listens on `127.0.0.1` and gives a fixed reply and fixed audio. It needs no key and prints no request text.
It prints one line for each request: `chat request #N` or `speech request #N`.

1. Make the input audio:

   ```sh
   say -o /tmp/natsume-voice.wav --data-format=LEI16@48000 "Today is a good day."
   ```

2. Start the server with `scripts/natsume/voice-loopback.py`. The reply audio is a 1 second tone.
   To hear words, make a second file with `say` and add `--speech-file <file>`.
3. Quit every other AIRI and NatsumeAIRI, because one global key reaches all of them.
   Start one instance with a new data directory and a fake microphone. `%noloop` plays the file once.

   ```sh
   dir=$(mktemp -d)
   open -n --env "APP_USER_DATA_PATH=$dir" --env SERVER_CHANNEL_PORT=6132 /Applications/NatsumeAIRI.app \
     --args --use-fake-device-for-media-stream "--use-file-for-fake-audio-capture=/tmp/natsume-voice.wav%noloop"
   ```

4. A new data directory opens the first-run setup. Skip it or finish it. Make sure that a character and an open chat exist. Without a character, the reply has no voice.
5. Set up this instance:
   - Chat: provider OpenAI Compatible, URL `http://127.0.0.1:18765/v1/`, key `loopback`, model `natsume-loopback`.
   - Speech: provider OpenAI Compatible, same URL and key, model `natsume-loopback-tts`, voice `loopback`.
   - Turn off transcript rephrasing and the end-of-speech judge. Both are on by default and call the chat model. The fixed reply then replaces your transcript.
   - Keep the Apple Speech locale at `en-US`, because the input audio is English. Set the other rows as in the table.
6. Write down the current request numbers, because the setup checks also count.
   Hold the keys for about 3 seconds, then release them.
   Expected: the chat shows the spoken sentence and the fixed reply. You hear the reply audio once. The `speech request` number goes up by exactly 1.

The two fake microphone switches belong to Chromium. Nobody has tried them in this app.
If the app reads no audio, add `--no-sandbox` to this temporary instance only. If that also fails, record the step as not covered. Do not install a virtual sound card.

After the test, quit this instance. Delete `$dir` and the audio files.

## Reply bubble

The reply bubble (PRO-841) sends the reply text to the original Natsume bubble and hushes that line, so only the mouth moves.
NatsumeAIRI is then the only speaker. This comes from the code. Listen for a second voice when the bubble is on.
