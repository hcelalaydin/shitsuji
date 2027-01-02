# Shitsuji

[Türkçe](README.tr.md)

> Commercial use, including internal business meetings and paid client work, requires [prior written permission from @hcelalaydin](https://github.com/hcelalaydin/shitsuji/issues/new).

Hi! I wanted proper notes from my meetings without my data leaving my computer. When Claude Fable came out, this was the first big app I tried to build with it, and it turned out to be much harder than it looks. I spent a few weeks on it, made it far too complicated and gave up. Months later I sat down with it one more time, and this is the result. Shitsuji (執事) means "butler" in Japanese.

![All recordings; every meeting is drawn as a kilim](docs/shelf.png)

## What it does

- Records your microphone and the computer's sound separately, without touching the meeting app. No bot joins the call.
- Turns the recording into text on your Mac and separates who said what.
- Writes a summary with tasks and decisions. Point at one and it shows where in the meeting it came from.
- Groups meetings into projects, with all open tasks in one place.
- Searches everything that was said.
- Draws every meeting as a kilim: each speaker is a colour, each turn is a motif.

![A task selected, with the moments behind it lit up](docs/meeting.png)

![A project page](docs/project.png)

![Searching across meetings](docs/search.png)

Everything runs on local models. You can switch models, add your own, or connect Ollama, a cloud model or AssemblyAI if you prefer. Your data only leaves the Mac if you choose one of the remote ones.

![Model settings](docs/models.png)

![Choosing where transcription and summaries run](docs/engines.png)

## Install

You need an Apple Silicon Mac with macOS 26. The app comes in English and Turkish, and it can transcribe many other languages too.

1. Download `Shitsuji.dmg` (11 MB) from [Releases](../../releases).
2. Apple hasn't approved the app, so macOS blocks the first launch. Open System Settings → Privacy & Security and click **Open Anyway**.
3. In Settings → Models, download a listening model and a language model. Together they take 3.6 GB on an 8 GB Mac and 6.6 GB on larger ones.

It makes mistakes, so check anything important. And please tell people when you record them; in many places you need their consent.

## Contributing

I've only tried it on my own Mac so far, so issues and PRs are very welcome 🙂

You need Xcode 26:

```bash
scripts/app.sh    # build/Shitsuji.app
swift test --scratch-path .build/test -Xswiftc -O
```

There are three processes, so a crashing model can't take the recording down with it: `Shitsuji` (interface and recording), `Ear` (echo removal, [whisper.cpp](https://github.com/ggml-org/whisper.cpp), [FluidAudio](https://github.com/FluidInference/FluidAudio)) and `Mind` ([llama.cpp](https://github.com/ggml-org/llama.cpp)). Shared logic is in `Sources/Kit`. Code comments are in Turkish. The meetings in the screenshots are made up and come from `scripts/demo.py`.

## License

The [Shitsuji Noncommercial License](LICENSE) allows free noncommercial use, modification and redistribution under its terms. Earlier MIT releases, including v2.1.0 and v2.1.1, retain their [MIT terms](LICENSE-MIT.txt). Third-party components and models have their own licenses.
