"""Downloads the Laya model used by 知意输入法 into models/laya/, and the word n-grams next to it into
models/ngram/: zh.ngram, zh-Hant-free.ngram for Traditional Chinese and zh-yue.ngram for Cantonese (jyutping).

  python scripts/fetch_model.py            # download the release assets and verify them
  python scripts/fetch_model.py --pack     # maintainers: zip models/laya/ and models/ngram/ for release uploads

The model (laya.feather.onnx, ~37 MB) and the n-grams (zh.ngram ~79 MB, zh-Hant.ngram ~79 MB, zh-yue.ngram ~21 MB) are too large for git. The model comes from
its Hugging Face repository (huggingface.co/zhiyi-ime/zhiyi-zhen-feather-E25M, at a fixed commit), the n-grams from
release assets of github.com/dd1000001000/zhiyi_models. The training code and data are not published.
"""
import argparse
import hashlib
import http.client
import io
import os
import sys
import tempfile
import time
import urllib.error
import urllib.request
import zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEST = os.path.join(ROOT, "models", "laya")
# laya.feather.onnx: word choice, composition and next words in one file (the context mode with its KV cache, the key
# mode, the composition encoder behind is_compose, and the decoder step behind is_step: next words, or composition
# with dec_comp), run on the CPU (engine/src/laya/reranker.h, next_words.h, decoder_composer.h);
# next_rows.json: the decoder's rows (zh / en modes); tokenizer.json: its 32k Unigram tokenizer. The repository's
# tokenizer.candidates.json is tokenizer.json with the Metaspace prepend "never" (the engine's
# BpeTokenizer::encode_no_prepend): not downloaded. No rl_agent_config.json (only the old Laya prompt format read it).
GRAPH = "laya.feather.onnx"
HF_COMMIT = "74b1a710010a4e4124a361728da1d331043d070b"
HF_URL = f"https://huggingface.co/zhiyi-ime/zhiyi-zhen-feather-E25M/resolve/{HF_COMMIT}/onnx/"
# Each file and its SHA-256.
FILES = {
    GRAPH: "7537f02420c77e34d5232c3e1f8a1004062a1ba81d4f7419b30eda44bbc66524",
    "next_rows.json": "bb0bd3c29fb60d7306e2a93e4583764e9ce5fc3385f869b9d49b80d66a450416",
    "tokenizer.json": "c15b29233af2d53707b61d999037bef16433b48a652651521f038220eb4cf814",
    "unified_vocab.json": "196812c096c7d2a54e5d1be020ca0850601ad21dca849f92dc53a766643cfb53",
}
# Removed from models/laya: the decoder graphs of the 1.5.4-1.5.8 model, ml-flash-next's one graph (1.7.0-1.7.1) and
# zhen-feather-preview-1121's three graphs (1.7.2), which the engine and the packager would otherwise take first, and
# the old rl_agent_config.json.
OLD_FILES = ["laya_decoder.int8.onnx", "laya_decoder_memory.int8.onnx", "laya_decoder_step.int8.onnx",
             "laya.one.next.slim.onnx", "laya.one.w4.onnx", "laya.next.head.w4.onnx", "laya.next.step.w4.onnx",
             "rl_agent_config.json"]
# The model: 知意 zhen-feather-1225 (= -1222 trained two more rounds as a whole on long candidates and hard long rows,
# averaged 0.7 / 0.3 with its start after each; the same inputs, outputs, tokenizer, rows and vocabulary files as
# -1222). Before: -1222 (1.9.3-1.9.4; = -1212 trained one more round as a whole, then averaged with it 0.7 / 0.3: it also
# reads Simplified pinyin with typed tones, and Array 30 / Dayi codes behind the marks "array:" / "dayi:", none of which
# the engine sends; the same files as -1212 but for the graph). Before: -1212 (1.8.2-1.9.2;
# = -1206 with its next-word decoder retrained to offer punctuation marks, next_rows.json marks_zh / marks_en). All are
# Feather in Mini's structure (pre-trained, then trained jointly): word choice and next words as before
# (next words with a Chinese word-list start vector, dec_word), composition by the decoder (one encoder run, a beam
# search over the syllables' characters, re-ranked by the same decoder as a language model); one n-gram memory
# table (PQ16) inside the graph. Before: 知意 zhen-feather-1127 (1.7.3-), Feather retrained in full (no
# pre-training) on new and old rows with Mini's 32k vocabulary and one n-gram table shared by its word choice,
# composition and next words (PQ16); the word choice / composition / context branch 8-bit, the next-word step and the
# token table 4-bit; it composed with a continuation head (one character per syllable, char_logits; HF
# zhiyi-zhen-feather-E28M at bdc4710).
# Before: the slim one graph of 知意 zhen-feather-preview-1121 (1.7.2), a Lite model (8 encoder layers of width
# 256, mmBERT-small's tokenizer): zh-lite-next-preview-1120 (word choice, a 4-layer next-word decoder with a memory
# table, single characters among its next words) trained further with whole-sentence composition; token table pruned
# to the 116,118 rows its data uses, 4-bit. Before: the slim one graph of 知意 ml-flash-next-preview-1114 (1.7.0-1.7.1): ML-Flash-1103 trained further with a
# 4-layer next-word decoder (all six languages) next to its word choice and composition, the decoder sharing the token
# table (4-bit) as one graph (is_step / need_cross); word choice end to end as ML-Flash-1103's. Before: the slim one
# graph of 知意 ML-Flash-1103 (1.6.6-1.6.7; 53 MB instead of 78 MB, the same model
# without retraining: the token table 4-bit in blocks of 32, the head's attention in-projections 8-bit, float16 block
# scales, an int32 vocabulary remap; 1.6.4-1.6.5 shipped the int8g zip's 78 MB graph, after 1.6.3; 1.6.0-1.6.3 shipped ML-pumpkin-1026 from
# model-ml-pumpkin-1026, 1.5.12-1.5.18 1.4V2-Long-L12, 1.5.9-1.5.11 1.4V2-Long-L18). ML-pumpkin-1026 (12 encoder
# layers of mmBERT-small, width 384; Simplified / Traditional Chinese, English, Japanese, Korean, Vietnamese) cut to 8
# layers with a prefix mask (the leading block, the context, attends only to itself, so its keys and values are
# cached per context) and one head shared by word choice and composition, distilled from Qwen3.5-9B LoRA teachers;
# trained further on rows typed without context. The engine reads its zh / en side only: the other tables of
# unified_vocab.json are under "ml". int8, 126963 embedding rows, the tokenizer of 1.4V2-Long-L18.

# The word n-gram scored next to the word choice (laya.ngram, engine/src/laya/ngram.h), ng1017: Youmo
# IME's pinyin language model (LGPL-2.1-or-later, on libime's) with science text mixed in (CSL
# abstracts and science pages of SkyPile, C4, FineWeb-2), pruned by relative entropy to 4M bigrams
# and 4M trigrams. LGPL-2.1-or-later as its base.
NGRAM_DEST = os.path.join(ROOT, "models", "ngram")
NGRAM_FILE = "zh.ngram"
NGRAM_ASSET = "zhiyi-ngram-zh-1017.zip"
NGRAM_URL = f"https://github.com/dd1000001000/zhiyi_models/releases/download/ngram-zh-1017/{NGRAM_ASSET}"
NGRAM_SHA256 = "0a9e5c151d7dc90665358b3f6ab10436520457a26e9cfe1fa2054d6c046f72cd"

# Traditional Chinese's word n-gram (laya.ngram_hant, issue #62), ngram-ml-1024: Apache-2.0, all Taiwan forms. The
# archive and its member are both pinned, with the SHA-256 of Windows' scripts/deps.lock.json (item ngram-hant). It is
# kept as zh-Hant-free.ngram (Windows' name for it) and goes into the app as ngram/zh-Hant.ngram with the model.
HANT_NGRAM_FILE = "zh-Hant-free.ngram"
HANT_NGRAM_MEMBER = "zh-Hant.ngram"
HANT_NGRAM_ASSET = "zhiyi-ngram-zh-Hant-1024.zip"
HANT_NGRAM_URL = f"https://github.com/dd1000001000/zhiyi_models/releases/download/ngram-ml-1024/{HANT_NGRAM_ASSET}"
HANT_NGRAM_ZIP_SHA256 = "c3e26b75450e5374accebb42162926db3b6af6b235c08ef1bb8c354a6ba3d5ca"
HANT_NGRAM_SHA256 = "d13f8840572599855cd8778fe3c7b6754a87908a22198baace25f9c35c6b1fb8"

# The Cantonese word n-gram for jyutping's candidate search (laya.ngram_yue), ngram-yue-1229: CC BY 4.0, from FineWeb-2
# yue_Hani (ODC-By 1.0), the weights of the Jyutping dictionary and the Traditional n-gram. A plain file, with the
# SHA-256 of Windows' scripts/deps.lock.json (item ngram-yue); in the app as ngram/zh-yue.ngram. Without it jyutping
# keeps its old order and says nothing, so the package checks look for it.
YUE_NGRAM_FILE = "zh-yue.ngram"
YUE_NGRAM_URL = f"https://github.com/dd1000001000/zhiyi_models/releases/download/ngram-yue-1229/{YUE_NGRAM_FILE}"
YUE_NGRAM_SHA256 = "5e48d949e1ef2c5d952bbcbc7202e0b9f78d9b4d129ec39100442e0adf9ef2f8"


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def pack():
    for f in FILES:
        print(f"{f} sha256 {sha256(os.path.join(DEST, f))}")
    out = os.path.join(ROOT, "build", NGRAM_ASSET)
    os.makedirs(os.path.dirname(out), exist_ok=True)
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
        z.write(os.path.join(NGRAM_DEST, NGRAM_FILE), NGRAM_FILE)
    print(f"{out}\n{NGRAM_FILE} sha256 {sha256(os.path.join(NGRAM_DEST, NGRAM_FILE))}")


def matches(f):
    path = os.path.join(DEST, f)
    return os.path.exists(path) and sha256(path) == FILES[f]


def download(url):
    """The bytes of url. A dropped connection, a timeout or a server error (5xx) is tried again, three
    attempts in all (5 s and 15 s apart); a client error (4xx), a missing file or a wrong checksum is not."""
    delays = (5, 15)
    for attempt in range(len(delays) + 1):
        try:
            with urllib.request.urlopen(url, timeout=600) as r:
                return r.read()
        except urllib.error.HTTPError as e:
            if e.code < 500 or attempt == len(delays):
                raise
            why = f"HTTP {e.code}"
        except (urllib.error.URLError, http.client.IncompleteRead, TimeoutError, ConnectionError) as e:
            if attempt == len(delays):
                raise
            why = str(e) or type(e).__name__
        print(f"download failed ({why}); trying again in {delays[attempt]} s", file=sys.stderr)
        time.sleep(delays[attempt])


def put_checked(path, data, sha):
    """Writes data to path only when its SHA-256 is sha: into a temporary file beside path first, then
    moved into place, so that nothing unchecked is ever under the name a build reads."""
    if hashlib.sha256(data).hexdigest() != sha:
        return False
    fd, temp = tempfile.mkstemp(prefix=".fetch-", dir=os.path.dirname(path))
    try:
        with os.fdopen(fd, "wb") as dst:
            dst.write(data)
        os.chmod(temp, 0o644)
        os.replace(temp, path)
    except BaseException:
        if os.path.exists(temp):
            os.remove(temp)
        raise
    return True


def fetch_ngram():
    path = os.path.join(NGRAM_DEST, NGRAM_FILE)
    if os.path.exists(path) and sha256(path) == NGRAM_SHA256:
        print(f"n-gram already in {NGRAM_DEST}")
        return 0
    print(f"downloading {NGRAM_URL}")
    data = download(NGRAM_URL)
    os.makedirs(NGRAM_DEST, exist_ok=True)
    with zipfile.ZipFile(io.BytesIO(data)) as z:
        member = z.read(NGRAM_FILE)
    if not put_checked(path, member, NGRAM_SHA256):
        print("checksum mismatch for the n-gram", file=sys.stderr)
        return 1
    print(f"n-gram -> {NGRAM_DEST}")
    return 0


def fetch_hant_ngram():
    path = os.path.join(NGRAM_DEST, HANT_NGRAM_FILE)
    if os.path.exists(path) and sha256(path) == HANT_NGRAM_SHA256:
        print(f"Traditional n-gram already in {NGRAM_DEST}")
        return 0
    print(f"downloading {HANT_NGRAM_URL}")
    data = download(HANT_NGRAM_URL)
    if hashlib.sha256(data).hexdigest() != HANT_NGRAM_ZIP_SHA256:
        print(f"checksum mismatch for {HANT_NGRAM_ASSET}", file=sys.stderr)
        return 1
    os.makedirs(NGRAM_DEST, exist_ok=True)
    with zipfile.ZipFile(io.BytesIO(data)) as z:
        member = z.read(HANT_NGRAM_MEMBER)
    if not put_checked(path, member, HANT_NGRAM_SHA256):
        print("checksum mismatch for the Traditional n-gram", file=sys.stderr)
        return 1
    print(f"Traditional n-gram -> {NGRAM_DEST}")
    return 0


def fetch_yue_ngram():
    path = os.path.join(NGRAM_DEST, YUE_NGRAM_FILE)
    if os.path.exists(path) and sha256(path) == YUE_NGRAM_SHA256:
        print(f"Cantonese n-gram already in {NGRAM_DEST}")
        return 0
    print(f"downloading {YUE_NGRAM_URL}")
    data = download(YUE_NGRAM_URL)
    os.makedirs(NGRAM_DEST, exist_ok=True)
    if not put_checked(path, data, YUE_NGRAM_SHA256):
        print("checksum mismatch for the Cantonese n-gram", file=sys.stderr)
        return 1
    print(f"Cantonese n-gram -> {NGRAM_DEST}")
    return 0


def fetch():
    for f in OLD_FILES:
        if os.path.exists(os.path.join(DEST, f)):
            os.remove(os.path.join(DEST, f))
    os.makedirs(DEST, exist_ok=True)
    for f in FILES:
        if matches(f):
            continue
        print(f"downloading {HF_URL}{f}")
        data = download(HF_URL + f)
        with open(os.path.join(DEST, f), "wb") as dst:
            dst.write(data)
        if not matches(f):
            print(f"checksum mismatch for {f}", file=sys.stderr)
            return 1
    print(f"model in {DEST}")
    return fetch_ngram() or fetch_hant_ngram() or fetch_yue_ngram()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--pack", action="store_true")
    a = ap.parse_args()
    if a.pack:
        pack()
        return 0
    return fetch()


if __name__ == "__main__":
    sys.exit(main())
