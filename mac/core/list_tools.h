// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the settings program asks the running input method about a word list to import and about a phrase
// template (kListToolsRequest, macOS only). On Windows the settings program links the engine's readers and
// does this itself (settings/web_api_lists.cc, whose steps these are); the Mac's is Swift, and these files
// must be read by the same code that types them.
//
// Both ways the payload is a JSON object. The request has "operation":
//
//   {"operation":"open","path":P,"name":N,"replace_id":ID}
//       A .txt, .tsv or .csv file the user chose (P: the staged copy; N: its own name, else P's; ID: the kept
//       list it takes the place of, else absent). {"ok":true,"mixed":false}: an ordinary list, import it with
//       kWordListRequest as before. {"ok":true,"mixed":true,"token":T,"total":n,"automatic":b,"ambiguous":n,
//       "inherited":n,"rows":[...],"next":n}: it has words with alternatives; `rows` are the ones the user must
//       decide on (total 0: none, go on with "preview").
//   {"operation":"rows","token":T,"offset":n}  -> {"ok":true,"rows":[...],"next":n}
//       A row: {"line":n,"kind":"choose"|"self","text":S}, and for "self" also "word" and "inherited" (the place
//       it has in the replaced list, 0: none). `next`: the offset of the rows after these; total: no more.
//   {"operation":"preview","token":T,"choices":{"<line>":"word"|"follower"|"skip"},"default_choice":C,
//    "positions":{"<line>":0-10}}
//       -> {"ok":true,"token":T2,"skipped":n,"result":R}, R the answer of kWordListRequest's preview (its
//       "list" has the counts, "lists" the kept ones: absent when the answer would be too long). T2 replaces T.
//   {"operation":"import","token":T2}  -> {"ok":true,"result":R}, R the answer of its import.
//   {"operation":"cancel","token":T}   -> {"ok":true}: the file is forgotten.
//   {"operation":"template","text":S,"outputs":[S...],"date":"YYYY-MM-DD"}
//       -> {"ok":true,"texts":[S...]}, with "error":{"key":K,"output":n,"line":n,"column":n} when a part is wrong
//       (output 0: `text`, the shared part). No date: today. A long text is cut and "cut":true.
//   {"operation":"expand","texts":[S...]}  -> {"ok":true,"texts":[S|null...]}: ordinary phrases with their dates
//       filled in; null: there is none in it.
//
// A refusal: {"ok":false,"error":K}, K a key of data/ui.<language>.json, or "bad_request"; or {"ok":false,
// "result":R}, R kWordListRequest's answer with its error_code.
//
// Only one file is kept at a time, in memory; drop_idle forgets one nobody came back for. The parts go to
// WordListService as files of a private folder that is removed before the answer. Nothing of a file is logged.
#ifndef ZHIYI_MAC_CORE_LIST_TOOLS_H_
#define ZHIYI_MAC_CORE_LIST_TOOLS_H_

#include <chrono>
#include <functional>
#include <memory>
#include <mutex>
#include <string>

namespace zhiyi {
namespace mac {

class ListTools {
public:
    // WordListService::handle_request.
    using WordLists = std::function<bool(const std::string& payload, std::string* response)>;
    // `staging_root`: the folder for the private folders; empty: the user's temporary folder.
    explicit ListTools(WordLists word_lists, std::string staging_root = {});
    ~ListTools();
    ListTools(const ListTools&) = delete;
    ListTools& operator=(const ListTools&) = delete;

    // Any thread but the input method's main one: it reads files and asks the dictionaries. One at a time.
    std::string handle(const std::string& payload);
    // From the periodic save. Does not wait for a request that runs.
    void drop_idle(std::chrono::steady_clock::time_point now = std::chrono::steady_clock::now());

    static constexpr std::chrono::minutes kIdle{15};

private:
    struct File;
    struct Plan;
    struct Answers;

    WordLists word_lists_;
    std::string staging_root_;
    std::mutex mutex_;  // the rest
    std::string token_;
    int next_token_ = 1;
    std::unique_ptr<File> file_;
    std::unique_ptr<Plan> plan_;
    std::chrono::steady_clock::time_point used_{};
};

} // namespace mac
} // namespace zhiyi

#endif // ZHIYI_MAC_CORE_LIST_TOOLS_H_
