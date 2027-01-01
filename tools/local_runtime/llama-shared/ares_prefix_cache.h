// Prompt-prefix reuse shared by the Android JNI engine and its C-ABI port.
//
// The agent sends the same system prompt and tool list with every request. Keeping the evaluated
// prefix turns minutes of prompt reading on a phone CPU into seconds. Attention caches drop the
// differing tail in place; recurrent/hybrid models (LFM) cannot, so they roll back to a checkpoint.
#pragma once

#include <algorithm>
#include <cstdint>
#include <vector>

#include "common.h"
#include "llama.h"

struct AresPrefixCache {
    struct Checkpoint {
        size_t n = 0;
        bool stable = false;
        common_prompt_checkpoint data;
    };

    static constexpr size_t kMaxCheckpoints = 4;

    llama_tokens tokens;  // evaluated tokens at positions [0, size)
    bool can_trim = false;
    int32_t n_swa = 0;  // sliding attention window
    std::vector<Checkpoint> checkpoints;

    void reset_all() {
        tokens.clear();
        checkpoints.clear();
        can_trim = false;
    }

    // Call once after the contexts exist.
    void attach(const llama_model * model) {
        reset_all();
        can_trim = !llama_model_is_recurrent(model) && !llama_model_is_hybrid(model);
        n_swa = llama_model_n_swa(model);
    }

    static size_t common_len(const llama_tokens & a, const llama_tokens & b) {
        const size_t n = std::min(a.size(), b.size());
        size_t i = 0;
        while (i < n && a[i] == b[i]) {
            ++i;
        }
        return i;
    }

    void clear_memory(llama_context * ctx, llama_context * dft) {
        llama_memory_clear(llama_get_memory(ctx), true);
        if (dft != nullptr) {
            llama_memory_clear(llama_get_memory(dft), true);
        }
        tokens.clear();
        checkpoints.clear();
    }

    static bool trim(llama_context * ctx, llama_context * dft, size_t n) {
        const auto pos = static_cast<llama_pos>(n);
        return llama_memory_seq_rm(llama_get_memory(ctx), 0, pos, -1) &&
            (dft == nullptr || llama_memory_seq_rm(llama_get_memory(dft), 0, pos, -1));
    }

    // Leaves exactly the returned number of prompt tokens evaluated (always < prompt.size()).
    size_t prepare(llama_context * ctx, llama_context * dft, const llama_tokens & prompt) {
        const size_t limit = prompt.size() - 1;  // the last token must be evaluated for its logits
        return rollback(ctx, dft, std::min(common_len(tokens, prompt), limit));
    }

    size_t rollback(llama_context * ctx, llama_context * dft, size_t want) {
        if (want == 0) {
            clear_memory(ctx, dft);
            return 0;
        }
        if (want == tokens.size()) {
            return want;
        }
        if (can_trim) {
            if (trim(ctx, dft, want) &&
                llama_memory_seq_pos_min(llama_get_memory(ctx), 0) <=
                    std::max<llama_pos>(0, static_cast<llama_pos>(want) - n_swa - 1) &&
                llama_memory_seq_pos_max(llama_get_memory(ctx), 0) == static_cast<llama_pos>(want) - 1) {
                tokens.resize(want);
                return want;
            }
            clear_memory(ctx, dft);
            return 0;
        }
        while (!checkpoints.empty() && checkpoints.back().n > want) {
            checkpoints.pop_back();
        }
        if (!checkpoints.empty()) {
            const auto & c = checkpoints.back();
            if (c.data.load_tgt(ctx, 0, LLAMA_STATE_SEQ_FLAGS_PARTIAL_ONLY) &&
                c.data.load_dft(dft, 0, LLAMA_STATE_SEQ_FLAGS_PARTIAL_ONLY) && trim(ctx, dft, c.n)) {
                tokens.resize(c.n);
                return c.n;
            }
        }
        clear_memory(ctx, dft);
        return 0;
    }

    void checkpoint(llama_context * ctx, llama_context * dft, bool stable) {
        if (can_trim || tokens.empty()) {
            return;
        }
        if (!checkpoints.empty() && checkpoints.back().n == tokens.size()) {
            checkpoints.back().stable |= stable;
            return;
        }
        if (checkpoints.size() >= kMaxCheckpoints) {
            // Keep the stable prefix; drop the oldest conversation checkpoint.
            auto it = std::find_if(checkpoints.begin(), checkpoints.end(), [](const Checkpoint & c) { return !c.stable; });
            checkpoints.erase(it != checkpoints.end() ? it : checkpoints.begin());
        }
        Checkpoint c;
        c.n = tokens.size();
        c.stable = stable;
        c.data.clear();
        c.data.update_tgt(ctx, 0, LLAMA_STATE_SEQ_FLAGS_PARTIAL_ONLY);
        c.data.update_dft(dft, 0, LLAMA_STATE_SEQ_FLAGS_PARTIAL_ONLY);
        checkpoints.push_back(std::move(c));
    }

    // After a failed or aborted batch only `tokens` is known to be good.
    void recover(llama_context * ctx, llama_context * dft) {
        if (!can_trim || tokens.empty() || !trim(ctx, dft, tokens.size())) {
            // A half-evaluated batch cannot be undone in place: fall back to the last checkpoint.
            size_t best = 0;
            for (const auto & c : checkpoints) {
                if (c.n <= tokens.size()) best = std::max(best, c.n);
            }
            if (can_trim || best == 0) {
                clear_memory(ctx, dft);
            } else {
                llama_tokens good(tokens.begin(), tokens.begin() + static_cast<std::ptrdiff_t>(best));
                tokens.push_back(LLAMA_TOKEN_NULL);  // force the checkpoint path even when best == size
                if (rollback(ctx, dft, best) != 0) tokens = std::move(good);
            }
        }
    }
};
