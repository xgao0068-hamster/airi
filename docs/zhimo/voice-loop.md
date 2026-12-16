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
- **The local Natsume voice**: OpenAI Compatible with `scripts/natsume/voice-adapter.py`. See the next section.
  The original Natsume also uses Fish Audio (a paid key). The app has no Fish Audio provider.
- The app also has paid cloud speech providers. This change turns none of them on.

## Local Natsume voice

`scripts/natsume/voice-adapter.py` changes the app request into the `/tts` request of a GPT-SoVITS server on this Mac.
It listens on `127.0.0.1` and calls `127.0.0.1` only. It never starts or stops the server, and it costs nothing.
Nobody has tried it with a real server yet.

Make `~/.config/natsume-voice/config.json`. Keep it out of every repository. Then run `chmod 600` on it.

```json
{
  "api_key": "choose-any-text",
  "ref_audio_path": "/home/user/voice/reference.wav",
  "prompt_text": "The words that the reference audio says",
  "prompt_lang": "ja"
}
```

| Field | Required | Default | Value |
| --- | --- | --- | --- |
| `api_key` | yes | none | Printable ASCII. Enter the same text in the app. |
| `ref_audio_path`, `prompt_text`, `prompt_lang` | yes | none | The reference of your voice, as the GPT-SoVITS server reads it. |
| `upstream_port` | no | 9880 | The port of the GPT-SoVITS server. |
| `timeout` | no | 60 | Seconds for one call to the server. |
| `gpt_weights_path`, `sovits_weights_path` | no | none | Give both or neither. |

The server starts with the weights of its own config file. If they are not the Natsume weights, give both weight fields.
The adapter then loads them before the first sentence, and again after it finds the server down.
If you restart the server and no sentence fails, restart the adapter too.

Start the server as you usually do. Then start the adapter:

```sh
python3 scripts/natsume/voice-adapter.py
```

In the app, set the speech provider to OpenAI Compatible:

- URL `http://127.0.0.1:18766/v1/`, with the last `/`.
- Key: the `api_key` from the config.
- Model `natsume-sovits-tts`.
- Voice `natsume-ja` for Japanese replies, or `natsume-zh` for Chinese replies. The app sends no language, so the voice sets it.

The app sends one request for each part of a reply. The adapter prints one line for each, with no text:
`speech request #1: ok natsume-ja`, or `speech request #2: error upstream_down`.
Stop the adapter with Ctrl+C.

When a request fails, the chat keeps the text. The speech test on the settings page shows the error message.
A chat reply only logs a console warning, so also read the adapter terminal.

| Code | Cause |
| --- | --- |
| `no_config` | The config file is missing or wrong. The adapter prints the reason when it starts. |
| `bad_key`, `bad_voice`, `bad_host` | The app settings do not match this page. |
| `upstream_down`, `upstream_timeout` | The server does not run, or it is too slow. |
| `upstream_error`, `weights_failed`, `invalid_audio` | The server refused the request or the weights, or returned no WAV. |

### Check both languages

1. Start the server and the adapter.
2. Start the fixed reply server with a Japanese sentence: `scripts/natsume/voice-loopback.py --reply "今日はいい天気ですね。"`.
3. Follow "Isolated test run" below. For speech, use the adapter settings above with the voice `natsume-ja`.
   Expected: you hear the sentence once, and the adapter prints one new `ok natsume-ja` line.
4. Restart the fixed reply server with `--reply "今天天气很好。"`. Set the voice to `natsume-zh` and send one message.
   Expected: you hear the sentence once, and the adapter prints one new `ok natsume-zh` line.

To test the unavailable server, leave your server running. Start the adapter with `--config` and a temporary copy of the config.
Give that copy an `upstream_port` that nothing uses.
Expected: the chat shows the reply text, and the adapter prints `error upstream_down`.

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
   To get time to cancel a question, add `--delay <seconds>`.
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
