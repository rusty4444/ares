// CPU placement for phones with several core types.
//
// Writing one token is a long chain of tiny parallel steps. Spread over different core types every
// step waits for the slowest core and the clocks drop: on a Tensor G4 four mixed cores write about
// 5 tokens/s, two equal ones about 12. Reading a prompt is one big batch and does use all fast
// cores. This applies llama.cpp's own --cpu-mask / --cpu-mask-batch mechanism automatically.
#pragma once

#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <map>
#include <string>
#include <vector>

#include "ggml-cpu.h"
#include "llama.h"

#if defined(__linux__)
#include <sched.h>
#endif

struct AresCpuPlan {
    std::vector<int> decode, batch;  // core ids; empty: one core type, nothing to place
    int n_decode = 0, n_batch = 0;

    bool active() const { return !decode.empty(); }

    // capacity[i] is the relative speed of core i.
    static AresCpuPlan from_capacities(const std::vector<int> & capacity) {
        std::map<int, std::vector<int>> groups;
        for (size_t i = 0; i < capacity.size(); ++i) {
            groups[capacity[i]].push_back(static_cast<int>(i));
        }
        AresCpuPlan plan;
        if (groups.size() < 2) {
            return plan;
        }
        groups.erase(groups.begin());  // the efficiency cores slow everybody down
        for (const auto & g : groups) {
            plan.batch.insert(plan.batch.end(), g.second.begin(), g.second.end());
            if (g.second.size() >= 2 || plan.decode.size() < 2) {
                plan.decode = g.second;  // the fastest type that offers two equal cores
            }
        }
        // Two threads already use the memory bandwidth; a free sibling absorbs other work.
        plan.n_decode = static_cast<int>(std::min<size_t>(2, plan.decode.size()));
        plan.n_batch = static_cast<int>(std::min<size_t>(4, plan.batch.size()));
        return plan;
    }

    static AresCpuPlan detect() {
#if defined(__linux__) && defined(__aarch64__)
        for (const char * file : { "cpu_capacity", "cpufreq/cpuinfo_max_freq" }) {
            std::vector<int> capacity;
            for (int cpu = 0; cpu < 64; ++cpu) {
                const std::string path = "/sys/devices/system/cpu/cpu" + std::to_string(cpu) + "/" + file;
                std::FILE * f = std::fopen(path.c_str(), "r");
                if (f == nullptr) {
                    break;
                }
                int value = 0;
                const bool ok = std::fscanf(f, "%d", &value) == 1;
                std::fclose(f);
                if (!ok) {
                    capacity.clear();
                    break;
                }
                capacity.push_back(value);
            }
            if (!capacity.empty()) {
                return from_capacities(capacity);
            }
        }
#endif
        return {};
    }
};

struct AresCpuPools {
    AresCpuPlan plan;
    ggml_threadpool * decode = nullptr;
    ggml_threadpool * batch = nullptr;

    static ggml_threadpool * make(const std::vector<int> & cpus, int n_threads) {
        ggml_threadpool_params p = ggml_threadpool_params_default(n_threads);
        for (const int cpu : cpus) {
            p.cpumask[cpu] = true;
        }
        return ggml_threadpool_new(&p);
    }

    void attach(llama_context * ctx) {
        if (!plan.active() || ctx == nullptr) {
            return;
        }
        if (decode == nullptr) {
            const Bound keep({});  // creating a pool also binds the calling thread
            decode = make(plan.decode, plan.n_decode);
            batch = make(plan.batch, plan.n_batch);
        }
        if (decode != nullptr && batch != nullptr) {
            llama_attach_threadpool(ctx, decode, batch);
        }
    }

    // After the contexts are gone.
    void free_all() {
        if (decode != nullptr) ggml_threadpool_free(decode);
        if (batch != nullptr) ggml_threadpool_free(batch);
        decode = batch = nullptr;
    }

    // The calling thread computes too: bind it for the call and restore it afterwards.
    struct Bound {
#if defined(__linux__)
        cpu_set_t before;
        bool saved = false;
        explicit Bound(const std::vector<int> & cpus) {
            saved = sched_getaffinity(0, sizeof(before), &before) == 0;
            if (saved && !cpus.empty()) {
                cpu_set_t set;
                CPU_ZERO(&set);
                for (const int cpu : cpus) CPU_SET(cpu, &set);
                sched_setaffinity(0, sizeof(set), &set);
            }
        }
        ~Bound() {
            if (saved) sched_setaffinity(0, sizeof(before), &before);
        }
#else
        explicit Bound(const std::vector<int> &) {}
#endif
        Bound(const Bound &) = delete;
        Bound & operator=(const Bound &) = delete;
    };
};
