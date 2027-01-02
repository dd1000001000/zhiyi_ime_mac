// Copyright (c) 2026 CxxIME Contributors. Apache License 2.0.

#ifndef CXXIME_TRANSLATOR_H_
#define CXXIME_TRANSLATOR_H_

#include <memory>
#include <string>
#include <vector>

#include <cxxime/candidate.h>
#include <cxxime/dict.h>
#include <cxxime/pinyin_resource.h>
#include <cxxime/segmentor.h>
#include <cxxime/translation_result.h>

namespace cxxime {

class ShortCodeCache;
class SpanScorer;
class YueColloquial;
struct QueryTrace;
struct QueryBudget;
struct QueryDeadline;
struct QueryScratch;

// Abstract translator interface
class ITranslator {
public:
    virtual ~ITranslator() = default;
    virtual TranslationResult translate(const TranslationRequest& request) = 0;
    virtual void clear_query_cache() {}
    virtual void set_sentence_composition_enabled(bool enabled) {}
    virtual void set_candidate_learning_enabled(bool enabled) {}
};

// Pinyin translator implementation
class PinyinTranslator : public ITranslator {
public:
    void set_dict(Dict* dict);
    void bind_pinyin(std::shared_ptr<const PinyinResourceSet> resources,
                     PinyinQueryPolicy policy);
    void set_short_cache(const ShortCodeCache* cache) { short_cache_ = cache; }
    // Issue #96: the byte of `input` each character's syllable ends at, of a candidate for its first
    // `action.consumed_input_bytes`; `slots`: the codes inside the input. Empty when its syllables do not read
    // the keys one a character (English, emoji, symbols).
    std::vector<uint16_t> character_ends(const std::string& input, const TextSelectionAction& action,
                                         const Candidate& candidate, const SlotAuxConstraint& slots) const;

    // Jyutping's 粵語口語優先 (issue #62 J2): a candidate listed in YueColloquial::shared() scores `boost`
    // (ln units, jyutping.colloquial_boost) higher before the list is ordered; 0: off.
    void set_colloquial_boost(double boost) { colloquial_boost_ = boost; }
    // A word longer than the syllables typed (an extension word: 頭髮花白 for "toufa") is listed only when it
    // goes on by at most `chars` characters (zh_hant.extension_extra_chars, Traditional's pinyin methods);
    // -1: no limit. Learned and pinned words are always listed.
    void set_extension_extra_chars(int chars) {
        extension_extra_chars_ = chars;
        clear_query_cache();
    }

    void clear_query_cache() override { query_cache_.clear(); }
    void set_sentence_composition_enabled(bool enabled) override;
    void set_candidate_learning_enabled(bool enabled) override;
    TranslationResult translate(const TranslationRequest& request) override;

    // What one translate_page call is for beyond the input and the page; the defaults: an ordinary page.
    struct PageOptions {
        SpanScorer* span_scorer = nullptr;  // the composer's model (pinyin_composer.h); not owned
        bool paging = false;                 // the paging pool's (translate_paging)
    };
    CandidatePage translate_page(const std::string& pinyin, int page_index = 0,
                                 int page_size = 9, QueryTrace* trace = nullptr,
                                 const QueryBudget* budget = nullptr,
                                 QueryScratch* scratch = nullptr,
                                 int candidate_offset = -1,
                                 bool require_runtime_paths = false);
    // The same with options. (Not one function with `options = {}`: clang does not take a nested
    // class with default member initializers as a default argument inside the enclosing class.)
    CandidatePage translate_page(const std::string& pinyin, int page_index, int page_size,
                                 QueryTrace* trace, const QueryBudget* budget, QueryScratch* scratch,
                                 int candidate_offset, bool require_runtime_paths,
                                 const PageOptions& options);

private:
    static bool is_indexable_key(const std::string& pinyin);
    struct IndexedFastResult {
        bool hit = false;
        bool complete_index_hit = false;
        std::vector<Candidate> candidates;
    };
    struct QueryCacheVersions {
        uint64_t user_dict = 0;
        uint64_t candidate_preference = 0;
        uint64_t manual_candidate_order = 0;
        uint64_t disabled_system_entry = 0;
        uint64_t fuzzy_picks = 0;  // Dict::fuzzy_picks(): the fuzzy pinyin costs
        bool operator==(const QueryCacheVersions& other) const {
            return user_dict == other.user_dict && candidate_preference == other.candidate_preference &&
                   manual_candidate_order == other.manual_candidate_order &&
                   disabled_system_entry == other.disabled_system_entry && fuzzy_picks == other.fuzzy_picks;
        }
    };
    struct QueryCacheEntry {
        std::string input;
        int page_index = 0;
        int candidate_offset = 0;
        int page_size = 0;
        QueryCacheVersions versions;
        uint64_t sequence = 0;
        CandidatePage page;
    };
    IndexedFastResult lookup_indexed_fast(const std::string& key, int limit,
                                          QueryTrace* trace) const;
    // Sentences for an input typed partly by initials ("rangwolaibsmoxing"): the Top-N index
    // looked up span by span over the typed letters. See compose_typed_spans in the source.
    // With `scorer` (prepared on the typed syllables) and `slot_offsets` (the letter offset of
    // each typed syllable, then the input's length), the context model scores every word as
    // in PinyinComposer::compose, and sees every word of a span, not the few most common.
    std::vector<Candidate> compose_typed_spans(const std::string& input, size_t max_results,
                                               const QueryBudget* budget,
                                               SpanScorer* scorer = nullptr,
                                               const std::vector<size_t>* slot_offsets = nullptr) const;
    QueryCacheVersions query_cache_versions() const;
    bool lookup_query_cache(const std::string& input, int page_index, int candidate_offset,
                            int page_size, const QueryCacheVersions& versions,
                            CandidatePage& page, QueryTrace* trace);
    void store_query_cache(const std::string& input, int page_index, int candidate_offset,
                           int page_size, const QueryCacheVersions& versions,
                           const CandidatePage& page);
    PinyinSchemeKind pinyin_scheme() const;
    // Segmentations the dictionary is looked up with keep letter units only inside letter words
    // (keep_letter_word_readings); jyutping has none.
    // False: stopped at `deadline` (keep_letter_word_readings).
    bool keep_letter_readings(std::vector<SegmentedPath>& paths, const QueryDeadline* deadline = nullptr) const;
    // set_extension_extra_chars: drops the extension words of `pinyin` that go on too far.
    void limit_extension_words(const std::string& pinyin, std::vector<Candidate>& candidates) const;
    void keep_separated_words(const std::string& pinyin, std::vector<Candidate>& candidates) const;
    // Adds the colloquial boost to the listed candidates' scores (`take_back`: takes it off again); the
    // table when one was boosted.
    std::shared_ptr<const YueColloquial> boost_colloquial(std::vector<Candidate>& candidates,
                                                          bool take_back = false) const;
    // Issue #57 §3.2b: the paging pool (request.paging, engine/src/later_pages.h). Every candidate the
    // scans find (translate_page with PageOptions::paging: no cap, the exact scans whole, always composed, the
    // learned and manual orders over kPagingPoolMax), then all the parts (32 a reading, none cut over
    // all), shaped as translate() shapes its list; then cut to request.paging whole-input entries.
    // Complete (extent) when no deadline cut it and fewer whole-input entries than request.paging were
    // found. request.paging_effort is not read: full-pinyin consonant abbreviations use the
    // maximum prefix scan effort, other queries use the first page's budget.
    TranslationResult translate_paging(const TranslationRequest& request);
    static constexpr int kPagingPoolMax = 1 << 20;
    // translate(): a long input whose last syllable is still being typed: the sentence of the
    // syllables typed so far, first of all. For a list without whole-input candidates.
    bool insert_unfinished_sentence(const TranslationRequest& request, std::vector<CandidateEntry>& merged);
    // How many whole-input entries lead before the parts (group_parts_after_leading_wholes): in the
    // later pages' pool (request.paging > 0) all of them for one syllable typed in full (jie: 节 杰 街
    // before the ji of ji'e; user, 2026-12-20), kLeadingFullSpanCandidateCount otherwise.
    std::size_t leading_wholes(const TranslationRequest& request) const;
    Dict* dict_ = nullptr;
    std::shared_ptr<const PinyinResourceSet> pinyin_resources_;
    PinyinQueryPolicy pinyin_query_policy_;
    // Syllabifier options for the enabled fuzzy pinyin groups.
    SyllabifierOptions fuzzy_options() const;
    // Fuzzy pinyin: sets the correct pinyin as the comment of entries [begin, end) that the
    // input reaches only through fuzzy spellings.
    void annotate_fuzzy_matches(const std::string& input, std::vector<CandidateEntry>& entries,
                                int begin, int end) const;
    // Moves the longer words that spell the whole input (西安 for "xian") up to the first page.
    void promote_long_words(const std::string& pinyin, std::vector<Candidate>& sorted,
                            const QueryBudget* budget) const;
    const ShortCodeCache* short_cache_ = nullptr;
    PinyinSegmentor segmentor_;

    std::vector<QueryCacheEntry> query_cache_;
    uint64_t query_cache_sequence_ = 0;
    bool sentence_composition_enabled_ = true;
    bool candidate_learning_enabled_ = false;
    static constexpr size_t kMaxQueryCacheEntries = 64;

    TranslationResult translate_scheme(const TranslationRequest& request);  // translate() before the tones
    double colloquial_boost_ = 0.0;
    int extension_extra_chars_ = -1;
};

inline CandidatePage PinyinTranslator::translate_page(const std::string& pinyin, int page_index,
                                                     int page_size, QueryTrace* trace,
                                                     const QueryBudget* budget, QueryScratch* scratch,
                                                     int candidate_offset, bool require_runtime_paths) {
    return translate_page(pinyin, page_index, page_size, trace, budget, scratch, candidate_offset,
                          require_runtime_paths, PageOptions{});
}

} // namespace cxxime

#endif // CXXIME_TRANSLATOR_H_
