# Let AI change settings (MCP)

**English** | [中文](settings-mcp.md)

Zhiyi comes with a standard [MCP](https://modelcontextprotocol.io/) server of type stdio, `zhiyi-mcp`. Once an
AI app that takes MCP servers is connected to it, the AI can see and change Zhiyi's settings for you: "make the text
larger and the list horizontal", "I mix up n and l", "switch to Xiaohe Shuangpin", "make right Option the voice key". It is off by
default and opens no network port. The methods and the protocol are the same as on Windows; this page is about macOS.

## Turn it on and connect

1. In Settings > Advanced, turn on "Let AI change settings (MCP)"; it takes effect at once.
2. In the AI app, add an MCP server of type stdio. Its command is the full path of `zhiyi-mcp`, without
   arguments; "Copy command" on the card copies it. In a released version it is
   `/Library/Input Methods/ZhiyiIME.app/Contents/Helpers/zhiyi-mcp` (`ZhiyiDev.app` in a developer build of your own). There is no version in the path, so it stays right after an update.

On a command line, put the path in quotes, because it has a space in it:

```
"/Library/Input Methods/ZhiyiIME.app/Contents/Helpers/zhiyi-mcp"
```

In a JSON configuration the space stays as it is, without an escape. "Copy JSON" on the card copies such a block with the
path on your Mac:

```json
{
  "mcpServers": {
    "zhiyi": {
      "type": "stdio",
      "command": "/Library/Input Methods/ZhiyiIME.app/Contents/Helpers/zhiyi-mcp",
      "args": []
    }
  }
}
```

If the file already has `mcpServers`, add only the `"zhiyi": {…}` entry to it.

## Methods

Each method has a switch on the page; the AI neither sees nor can use one that is off. With the main switch on, the first
six are on by default; turn on the other six yourself when you want them.

| Method | Name on the page | Default | What it covers |
|---|---|---|---|
| `list_settings` | See settings | on | the settings, what they mean, their possible and current values, and whether they can be changed now |
| `list_skins` | See skins | on | the installed skins and the one in use |
| `list_changes` | See its changes | on | what the AI changed and what it was before |
| `change_appearance` | Change the look | on | font size, layout, pinyin in candidates, the expanded list (↓), candidates per page, showing the language below the caret after you switch it; theme and language of the Settings window |
| `use_skin` | Switch skins | on | only to an installed skin; it cannot import or delete any |
| `change_typing` | Change typing options | on | the input method in use, the options of each input method, emoji, symbols, built-in phrases, U/V modes, and the switches for word choice, sentences, next words and self-learning |
| `change_keys` | Change keys | off | the keys that switch language, input method, punctuation and width, the page keys, the keys for the 2nd and 3rd candidate, what a tap of Shift does with the letters typed so far (not what Caps Lock does) |
| `change_languages` | Change languages and input methods | off | the languages in rotation and their order, the input methods of each language, input state shared or per application, Traditional character forms |
| `change_voice` | Change voice input | off | on or off, the voice key and how it is pressed, showing the text in the input box while you speak, the language spoken, number formatting |
| `change_translation` | Change learning translations | off | on or off, the target language, whether to do without language packs, typing translations with number keys, running on the graphics processor (Metal) or the CPU |
| `change_models` | Change models and plugins | off | the built-in model or a plugin for word choice, sentences, next words, translation and voice, how much text before the caret a plugin gets, and whether plugins are used in password boxes and incognito windows |
| `change_system` | Change updates | off | checking for updates when Settings opens |

Think before you turn on "Change models and plugins":

- A plugin receives what you type, the text before the caret or your recordings, and may go online. While
  this method is off, the AI cannot use another method to switch on something a plugin does: if you chose a next-words
  plugin but keep next words off, the AI cannot turn next words on.
- When the function is already on, whether
  the plugin gets what you type also depends on the input method, which the AI can change: for example, a word-choice
  plugin gets nothing in Jyutping, but does in full pinyin.
- The AI cannot choose the plugins of the advanced model. If you
  chose one for advanced word choice or next words, turning on word choice or next words counts as switching on something a
  plugin does, too.
- The AI can turn on "Use plugins in password fields and private browsing too". What you type and say there then goes to the
  plugin, and a plugin that uses an online service sends it out.

Zhiyi tells the AI to choose a plugin, give it more of the text before the caret or turn on this switch only when you ask for
it, and to say first what the plugin receives. It is also told to turn on self-learning only when you ask. Zhiyi cannot make
an AI follow this; if you are not sure, leave "Change models and plugins" off.

What the AI cannot do, and you do yourself in Settings:

- Open methods for it; run a plugin for the first time or confirm it again after its files changed; download, delete,
  import and export. When a setting belongs to a method that is off, the AI tells you which one to turn on.
- Change the options of a table you imported.
- Change any setting on the Playground page, including the advanced model and Mixed typing, or see or change your notes. It cannot
  give the shortcuts of Mixed typing and Correct text to something else either, also while these are off.
- Clear the saved input states of applications; see or change the contents of phrases, word lists and word alternatives.
- Change any setting on the Privacy page: typing statistics, the improvement program, collecting input and the diagnostic
  log. It can see whether they are on.
- Set a key to Command or F12. Control, Option, Shift and F1 to F11 can be used.
- Switch the punctuation preset of Traditional Chinese when its quote and bracket keys were changed to something else
  (Settings shows "Custom punctuation"): that would replace your keys, and the record could not bring them back.

## Changes and their record

- A change takes effect at once, without asking you. Of several changes in one call, either all are made or none.
- One call can change at most 20 settings. There can be 120 calls a minute, of which 60 may change settings.
- "Recent changes" on the card shows what was changed, with the old and new values; the last 200 calls that changed something are kept. There is no undo: change it back
  yourself, or let the AI do it from the record. Some old values only you can bring back, for example when the built-in
  translation or voice model used before a plugin is not downloaded, a plugin has to be confirmed again,
  or a key now belongs to another setting.
- Turning off the main switch or a method takes effect at once.
- If you change the same setting at the very moment an AI's change is being saved, the one saved last stays, although
  "Recent changes" lists the AI's.

## What the AI sees

The settings the AI looks at and the names of skins and plugins are sent to its provider. Imported schemes and
tables appear only as an id (`imported_…`), not under the names you gave them. It also sees
the current values of settings whose method is off; it only cannot change them. Through MCP, Zhiyi never gives it
what you type, your lexicon, phrases, learning records, statistics, notes or logs; see
[Privacy](privacy.en.md#let-ai-change-settings-off-by-default-not-part-of-this-program).

The switches are for an AI that uses MCP. They are not a security boundary: an AI that can run commands or edit files
on your Mac can change Zhiyi's configuration file directly.

## When it does not work

| What you see | What to do |
|---|---|
| The AI says there is no such method, or asks you to turn one on | Check the main switch and the method's switch in Settings > Advanced. After turning one on, some apps have to reconnect the server |
| The AI says Zhiyi is not running | Switch to Zhiyi and try again; `zhiyi-mcp` does not start Zhiyi |
| It still says so right after an update | Switch to another input method and back to Zhiyi; if that does not help, log out and in |
| After an update of Zhiyi the app says the server is disconnected | An update or uninstall ends a running `zhiyi-mcp`. Reconnect the server in the app, or open the app again; the path stays the same |
| The app cannot connect | Check the path: the quotes on a command line, and that the application is in `/Library/Input Methods` |

## Protocol

For developers:

- MCP 2025-06-18 and 2025-11-25 (the versions with the `initialize` handshake); asked for another version, it answers
  2025-11-25. It handles `initialize`, `ping`, `tools/list` and `tools/call`, and sends
  `notifications/tools/list_changed` when the list has changed.
- One JSON message per line, at most 1 MB; one `tools/call` at most 64 KB. It ends when standard input is closed.
- A result is one text item with JSON; an error has `isError: true` and the text `{"code": …, "message": …}`.
- The program only passes messages on. The input method process checks, changes and records, over the local
  socket Settings uses too (the messages are in `ipc/include/cxxime/mcp_control.h`). The source is in `tools/zhiyi_mcp/`.
