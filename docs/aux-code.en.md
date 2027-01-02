# Auxiliary codes

After the pinyin, press the **lead key** and type a few **shape-code** letters of the character you want. Characters with that code move to the front, so you do not have to page through the list. The other characters with the same reading follow as usual; none is removed. This helps with syllables that have many characters, such as `ji`, `yi` and `zhang`.

Off by default. To turn it on: open the "Languages & input" page of Settings, click full pinyin or shuangpin, and turn on "Pick characters by auxiliary code" in the "Aux codes" group. The lead key, the shape code scheme and your own code table are in the same group. Each pinyin method has its own settings, and changes take effect at once.

Typing and the table formats are the same as on Windows. 中文：[辅助码](aux-code.md)

## Typing

With the default scheme, "Part initials":

```
zhang`gc    张: 弓 g + 长 c
zhang`lz    章: 立 l + 早 z
ma`mz       马: a single-part character, its initial m + its first stroke, turning z
shijian`mr  时间: the last character counts, 间 = 门 m + 日 r
```

- The **lead key** is the backtick `` ` `` by default; it can be the slash `/` instead.
- It works in full pinyin, abbreviated pinyin and every shuangpin scheme. In Xiaohe shuangpin 张 is `` vh`gc ``.
- For words and sentences the **last character** counts; "Which character" can be set to **any character of the word**.
- The code letters are shown after the pinyin. A matching candidate shows the letters you typed in parentheses, such as 张(gc) and 时间(mr).
- **Uppercase letters work in place of the lead key**: right after the pinyin, hold Shift and type the code letters. `shiR` gives 是(R), 时(R). Page 1 ends with the sentence that keeps the letter (是 R), for when you want the letter itself.

## Aux codes inside a sentence

After a code you can go on with the pinyin without committing first. A code belongs to the character before it, and only matching characters appear in that place:

```
zhen`jsxian        针线 (针 = js)
zhen`jzzi          镇子 (镇 = jz)
wo`sgmen`rm        我们, a code for both characters
zhen`j`zi          镇子, the code is not full, so the lead key again ends it
```

- **A code ends** when it has its full length (2 letters for part initials, 8 for strokes), when no character's code goes on with the next letter, which then starts the next syllable, or when you press the lead key again. With Wubi, your own table and imported schemes without a fixed length, a code that is not full usually needs the lead key again.
- A sentence can have several codes. Words, sentences and partial candidates that do not match are not listed, nor are such sentences from the model.
- A code inside a sentence always belongs to the one character before it, whatever "Which character" says.
- While there are codes, no English words, emoji, custom phrases or dates are listed, and mistyped pinyin is not corrected.
- Picking the first words keeps the codes after them. Only the pinyin is learned, as without codes.
- An uppercase letter in the middle of a sentence is the letter itself; only at the end is it a code.

## Correcting one character afterwards

When one character of a sentence is wrong, move the cursor into its pinyin, press the lead key and type its code:

```
tabumianzaixiang gives 他不免在想; move the cursor into ta and type `n: 她不免在想
```

- The cursor need not be at the end of the syllable; at the very front it corrects the first character. `Option + ←` and `Option + →` move one character at a time, also without aux codes.
- The correction ends when the code is full, with the lead key again, or with a letter no code goes on with. The cursor then returns to the end: go on typing or press Space. A code the character already had is replaced.
- **While you correct, only that character changes**; the rest of the sentence stays as it was highlighted when you pressed the lead key. Correct several characters one by one.
- **When you type on, corrected characters stay**, and the others are composed anew with the new letters. They also stay when you delete the letters after them; Backspace into a character's code lets it go.
- When no sentence fits the code and the other characters, the others change too. While the last syllable is unfinished, the last character is not fixed.
- Backspace right after a correction goes back into the code; once the code and the lead key are deleted, the old sentence is back.
- Characters locked with Tab ("Tab key" set to "Lock the characters so far") must be let go with Backspace first.
- You can also correct without a code: in full pinyin and shuangpin, press `↑` while the first candidate is highlighted to [change one word of the sentence](settings-guide.md#只改句子里的一个词) (in Chinese). Its word list takes no shape codes; once you have changed a word, the codes typed before are dropped and the characters already shown stay.

## Keys

| Key | What it does |
|---|---|
| Space, number keys | Commit a candidate. Left and right Shift or Control also do when set as the [keys for the 2nd and 3rd candidate](settings-guide.md#第二三候选键) (in Chinese); `;` and `'` do not here |
| Letters | After a full code, the next letter starts the next syllable |
| Backspace (Delete) | Delete the letter before the cursor; when the code letters are gone, once more deletes the lead key and you are back in plain pinyin |
| `←`, `→` | Move the cursor; codes stay. `fn + ←` goes to the front |
| `Option + ←`, `Option + →` | Move one character at a time |
| Return | Commit the letters as typed, such as `` zhang`gc `` |
| Esc | Cancel the whole input |
| The lead key again | End the code; does nothing before its first letter |
| `;`, `'` | Do nothing inside a code |

**When nothing matches**, the candidates turn grey and Space, number keys and punctuation commit nothing, so a mistyped code never commits a wrong character. Press Backspace and fix it. Return still commits the letters as typed, and you can still click a candidate. When a code inside a sentence matches nothing, only the part before it is listed, also grey. When the mistyped letters make no syllable, there may be no candidates at all; Backspace helps here too.

With "Increase contrast" on in System Settings the candidates do not turn grey; they only lose the highlight. Some apps draw a red dotted line under the mistyped part.

While aux codes are on, the lead key no longer commits `·` or `/` in the middle of typing. When nothing is being typed it works as before.

## Shuangpin direct aux codes

Shuangpin only, off by default. With "Direct aux codes" on, you can type codes without the lead key. A direct code applies only to the syllable it follows, even if "Which character" is set to "Any character of the word". The examples use Xiaohe shuangpin with "Part initials":

```
vfj        vf = zhen, the extra j is a code: the first candidate stays, 镇(j) and 针(j) come 2nd and 3rd
vfjz/      two letters, then the gather key: 镇 comes first
wovfjz/    after a sentence too: 我镇
vfjs/xm    inside a sentence too: 针线
```

- **One letter**: with an odd number of keys, the last letter is also read as a code. At most two such candidates go in 2nd and 3rd place. The first candidate does not change, so ordinary typing is not affected.
- **Two letters and the gather key**: the gather key needs two code letters before it, and at least one full shuangpin syllable before those. It then works like a code typed with the lead key: matches come first, and when nothing matches the list turns grey and nothing is committed. More letters start the next syllable, Backspace puts the two letters back, and Return commits the letters as typed (`vfjz/`).
- The **gather key** is `/` by default; it can be `` ` `` or `,`, and never the same as the lead key. Where it cannot gather, it types its punctuation as usual.
- **With the comma as the gather key**, a comma after four ordinary keys (two syllables) also gathers. If nothing matches, the list turns grey and you need Backspace. After a successful gather, a second comma commits the candidate and types a comma.
- `;` is never a code letter: it is a final in Microsoft and Sogou shuangpin.
- Two-letter schemes work best, such as part initials or imported Xiaohe and Ziranma tables. Wubi and strokes have no fixed length and are not recommended.
- The code of a custom phrase may end in the gather key: `jmzz/` offers the phrase when you press the gather key after `jmzz`. The phrase file always writes `/`. See [custom phrases](custom-phrases.md#以聚拢键结尾的编码) (in Chinese).

### Direct aux codes in sentences

Below "Direct aux codes", off by default; it needs direct aux codes on. One code letter may then follow a syllable in the middle of a sentence:

```
vfjxm      vf + code j, xm: 针线(j)
wosmf      wo + code s, mf: 我们(s)
wosmfr     one letter for each of two characters: 我们(sr)
```

You can mix a one-letter code with a two-letter code followed by the gather key. With Xiaohe shuangpin and the Xiaohe shape table (事 = al, 实 = bd), and "Words with an aux code first" on, 事实 can be typed like this:

| Keys | First character | Second character |
|---|---|---|
| `uiauibd/` | `uia`: one code letter for 事 | `uibd/`: two code letters for 实, gathered |
| `uial/uib` | `uial/`: two code letters for 事, gathered | `uib`: one code letter for 实 |

Space commits the whole word. Backspace undoes the gather key at the end or deletes the last code letter. Return commits all the keys as typed, the gather key included. After an odd number of keys `/` is the gather key only when direct codes in the sentence fit the syllables before it.

- **The whole sentence decides** which letter is a shape code and which keys are a syllable, however long the sentence is and however many characters have a letter. A letter counts only if it really is in the code of that character.
- **The first candidate does not change.** Readings with codes only take 2nd and 3rd place, with the code letters in parentheses. Only when the plain reading needs one key corrected does the reading with codes come first. To have it in front always, see [the next section](#words-with-an-aux-code-first).
- In short sentences such a reading may show up in 2nd or 3rd place when you did not mean one.
- **One letter is a hint, not a lock**: among characters with the same sound and the same letter the sentence still chooses. To fix a character, type two code letters and the gather key, or use the lead key; the model does not change it either when it writes the sentence.
- Input that already has a code from the lead key or the gather key, or an uppercase letter, is not read this way.

### Words with an aux code first

A switch below "Direct aux codes", off by default, for people who are used to typing shape codes: an extra letter is read as a shape code first, and the words with a code come in front. It also allows letters inside a sentence; "Direct aux codes in sentences" need not be on. The examples are Xiaohe shuangpin with the Xiaohe shape table (事 = al, 实 = bd, 针 = ju, 线 = sj):

```
uia        事(a)
vfxms      阵线(s), 针线(s)   one letter, after any character
vfjxm      针线(j)
uiauib     事实(ab)      one after each character
```

- **A letter can follow any character, and any number of them**, in a sentence of any length. The best plain reading comes second.
- **A single letter inside the sentence is no longer an initial**, and one left over at the end is a shape code first. So this is not for you if you often type only initials.
- **The whole sentence decides which reading is in front.** Readings with codes stand only slightly behind plain full syllables. When the keys also spell a very common word or sentence in full syllables, that one stays first and the one with codes is second.
- **English words keep their place**: one that came first anyway, such as `forward` or `publish`, stays first, and the words with a code follow it, also after you picked one of them. The exception is a picked word that self-learning puts before the English word anyway, with this switch off too.
- **Two code letters for one character are not read directly**: `uial` and `vfju` are read as plain pinyin. Add the gather key to use both letters: `uial/` gives 事, `vfju/` gives 针. The lead key works too.
- **It follows your choice**, except for those English words: pick the reading that was not first, and it comes first the next time you type the same keys; pick the other one and it changes back. Delete right after the pick undoes this. Nothing is remembered with "Self-learning" off.
- Without shape codes, once both keys of every syllable are typed, the first candidate hardly ever changes.
- Space and punctuation commit the word shown first. When the model finishes its sentence, only another one that fits the same codes can take its place.
- A word you fixed in first place yourself, and a custom phrase whose code is exactly these keys, still come before it.
- `↑` on such a word does not let you [change one word of the sentence](settings-guide.md#只改句子里的一个词) (in Chinese).

## Shape codes

Choose one under "Shape code":

| Scheme | Code | Examples |
|---|---|---|
| Part initials (Sogou style), the default | The initials of the first and the last part's reading | 张 = 弓 + 长 = `gc` or `gz`; 名 = 夕 + 口 = `xk` |
| Wubi 86 (the first two keys are enough) | The Wubi code; its first keys work too | 张 = `xtay`; 章 = `ujj` |
| Strokes (hspnz) | The first 8 strokes: h horizontal, s vertical, p left-falling, n dot or right-falling, z turning | 张 = `zhzphzn` |
| My code table | Your own `aux_user.tsv`, see [My code table](#my-code-table) | |
| Imported schemes | See [Importing a code table](#importing-a-code-table) and [scheme packs](schemes.md) (in Chinese) | |

Rules of part initials:

- A part with several readings takes the initial of any of them: 长 is `c` or `z`.
- A single-part character uses its initial and its first stroke: 马 = `mz`, 门 = `mn`, 一 = `yh`, 口 = `ks`.
- A character has at most 4 codes.

Full pinyin and shuangpin, in Simplified and in Traditional, can each have a scheme of their own; it changes with the input method.

The three built-in schemes come with the app, work offline and cannot be deleted. The line below the scheme shows its state. When the built-in data is missing or damaged, reinstall Zhiyi.

Click "Manage…" and choose "Aux codes" to view a code table, export or check a scheme, or delete an imported one.

When a scheme cannot be read (an imported one was deleted or its file is damaged), aux codes stop working for the time being, the setting stays, and the candidate window says so once.

## Importing a code table

"Import..." beside "Shape code" takes a scheme pack (`.zip`) or a plain code table file, such as the public Ziranma, Xiaohe and Moqi tables. The format is detected:

| Format | Example |
|---|---|
| `char=code` | `张=gi` |
| `char<Tab>code`; a column with the split may follow | `张	gi	弓长` |
| `char code` | `张 gi gc` |
| Code first; several separate characters may follow | `gi	张	弡` |
| Rime `.dict.yaml`; the code may also be `pinyin;aux` or `shuangpin[aux` | `张	zhāng;gi`, `张	vh[gi` |
| CSV, one scheme a column, cells `[split ]code`; the header row may be missing | `#,万象,墨奇` / `张,弓长 gi,弓长 gi` |

- When a file has several schemes, you are asked which one to import.
- Several codes of a character may be split by commas, spaces, `/` or `｜`, or stand in columns or lines of their own.
- Text encodings: UTF-8, UTF-16, GBK / GB18030 and Big5. Lines starting with `#` and blank lines are skipped.
- A code has 1 to 24 letters; uppercase is read as lowercase. A character has at most 16 codes. When one code is the start of another code of the same character, only the longer one is kept; typing its first letters still finds it.
- Lines that are not about a single Chinese character, or have no code, are skipped. After the import you see how many characters were read and how many lines were skipped, with an example. When more than 5% of the lines are skipped, nothing is imported.
- When the codes start with the character's reading (Xiaohe's `张	vhgi`, where vh is the reading), the reading is taken off, `gi` is kept, and the message says so. A table with readings only is not imported, nor is one where it is unclear which part is the reading.
- Sogou-style phrase tables (`weiehh,1=隈`) are not aux-code tables and are not imported.

The result is an ordinary scheme in `schemes/aux_code/<id>/` of the data folder, named after the file. If the name is taken, you are asked whether to replace the old one or keep both. To change codes, click "Open folder" in "Manage schemes", edit `chars.tsv`, then click "Check again".

Zhiyi does not ship these tables. Import only tables you have the right to use.

## My code table

Put your own tables into the `auxcode` folder of the data folder, by default `~/Library/Application Support/ZhiyiIME/auxcode/`. "Open folder" in the "My code table" row opens it. Changes take effect within a few seconds.

| File | Use |
|---|---|
| `aux_user.tsv` | A scheme of its own, used when "Shape code" is "My code table" |
| `aux_user.components.tsv`, `aux_user.wubi.tsv`, `aux_user.strokes.tsv` | Adds codes to that built-in scheme. `-code` takes away one built-in code of the character |
| `aux_user.custom_<id>.tsv` | Adds codes to an imported scheme, written the same way |

Format: UTF-8, one character a line, `char<Tab>code1,code2`; `char=code` and `char code` work too. A code is 1 to 6 letters a-z. Lines starting with `#` are comments.

```
# my table
张	gc,zh
章	-wz,lz
```

Lines with mistakes are skipped; the "My code table" row shows how many characters were read, how many lines were skipped, and why. A file that is not UTF-8 cannot be read at all, and the row says so. Use only tables you have the right to use.

## Settings

The settings are in `default.json`, in each pinyin method's own section, such as `methods.zh_hans.full`, `methods.zh_hans.shuangpin` and `methods.zh_hant.full`. A file from 1.8 without `methods` has them under `advanced`.

| Setting | Key | Default |
|---|---|---|
| Pick characters by auxiliary code | `aux_code` | off |
| Shape code | `aux_code_scheme`: `components`, `wubi`, `strokes`, `user` or `custom:<id>` | `components` |
| Lead key | `aux_code_key`: `` ` `` or `/` | `` ` `` |
| Which character | `aux_code_match`: `last` or `any` | `last` |
| Show the code after single-character candidates (needs aux codes on) | `aux_code_show` | off |
| Direct aux codes (shuangpin) | `aux_direct` | off |
| Words with an aux code first (shuangpin, needs direct aux codes) | `aux_direct_first` | off |
| Direct aux codes in sentences (shuangpin, needs direct aux codes; included, and no longer shown, with "Words with an aux code first" on) | `aux_direct_sentence` | off |
| Gather key (shuangpin) | `aux_gather_key`: `/`, `` ` `` or `,` | `/` |

These are only in the file, not in Settings, and all methods share them:

| Key | What it does | Default |
|---|---|---|
| `advanced.aux_direct_slots` | Most candidates with an unmarked code, 0-3 | 2 |
| `lattice.aux_letter` / `aux_letter_first` | What a word with direct codes costs, once however many of its characters have a letter; the second is used with "Words with an aux code first" on | 3.0 / 1.0 |
| `laya.compose_in_aux` | Let the model write sentences when there are codes | on |

The lead key and the gather key go by their **position** on the keyboard. On German, French, Japanese and other keyboards they are the keys where a US keyboard has the backtick, slash or comma; Settings shows the character that key types on your keyboard.

## Uppercase letters

While you type pinyin, shuangpin or Wubi, a letter typed with Shift stays uppercase and is a segment of its own:

- **Aux codes off**: an uppercase letter is the letter itself. The first candidate for `nihaoW` is 你好 W, and `nihaoWshijie` gives 你好 W 世界. "Space between Chinese and English" decides the spaces. After picking 你好 you can go on with the `W`.
- **Aux codes on**: uppercase letters at the end are first read as a code, see [Typing](#typing); in the middle of a sentence they are still the letters themselves.

Return commits the letters as typed, case kept.

## Reference

The rules for shuangpin (the whole sentence splits three-key syllables, four keys and a gather key fix a character) follow [Wanxiang Pinyin](https://github.com/amzxyz/rime-wanxiang), Shuishan and Qingjian; the code is Zhiyi's own.

## Sources

The shape data is generated by `data/tools/build_aux_data.py`: part splits from 漢語拆字字典 (kfcd/chaizi, CC BY 3.0), strokes from rime-stroke (LGPL-3.0), part readings from mozillazg/pinyin-data (MIT), Wubi from rime-wubi86-jidian (Apache-2.0), and characters, frequencies and common readings from rime-ice (GPL-3.0). See `THIRD_PARTY_NOTICES.txt`.
