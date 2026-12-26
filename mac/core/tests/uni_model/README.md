# 高级模型 and its llama-server: tests

高级模型 is one 0.5B base with a LoRA for each function (`engine/include/cxxime/uni_model.h`). It runs in the application's
patched `llama-server` ([scripts/llama_server_pos](../../../../scripts/llama_server_pos/README.md)), a child process on 127.0.0.1
(`cxxime/llama_process.h`).

`ctest --test-dir <build> -R 'llama_process|uni_' --output-on-failure`. A case alone: `mac_core_uni_model_test find_installed`.

| Test | What |
|---|---|
| `mac_core_llama_process_test` | start, stop, cancel, time limits, crashes, answers that come in pieces, several threads, a parent that is killed |
| `mac_core_uni_model_test` | what is installed, the prompts, what is sent, how answers are read |
| `mac_core_uni_real_model_test` | the real model on Metal and on the processor; prints times and memory. Skipped without the two variables below |

The first two need no model: `fake_llama_server.cc` takes the server's arguments and does what `<model>.behaviour` says. It
obeys `ZHIYI_PARENT_PID` by itself, so they do not show that the patched server does.

## The real model

The files are those of the release `advanced` of the Windows repository, laid out as Settings installs them:

    <folder>/uni.json     shared/include/cxxime/uni_files.h
    <folder>/v1/          the base and the five LoRAs

```sh
ZHIYI_UNI_MODEL_DIR=<folder> ZHIYI_LLAMA_SERVER=<llama-server> \
    ctest --test-dir <build> -R mac_core_uni_real_model_test -V
```

Both can also be given when configuring (`-DZHIYI_UNI_MODEL_DIR=... -DZHIYI_LLAMA_SERVER=...`). One device alone:
`mac_core_uni_real_model_test metal`, or `cpu`.

## A file of prompts

With `ZHIYI_UNI_PROMPTS=<file>`, `mac_core_uni_model_test prompt_file` compares every prompt of the file with `build_prompt`
byte for byte. The format is at the top of `uni_model_test.cc`; the file is not in the repository.
