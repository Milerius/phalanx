// Multi-threaded EnTT v3.14.0 benchmark using persistent pthread worker pool
// over EnTT's owning group / storage ranges.
// Prints CSV: `bench_name,best_ns,checksum`.

#include <atomic>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <limits>
#include <pthread.h>
#include <unistd.h>
#include <vector>
#include "entt.hpp"

struct Pos { float x, y, z, pad; };
struct Vel { float vx, vy, vz, pad; };
struct Health { int32_t hp, maxHp; };
struct Tag0 { uint8_t d; };
struct Tag1 { uint8_t d; };
struct Tag2 { uint8_t d; };
struct Tag3 { uint8_t d; };

static constexpr int REPS = 5;
static constexpr int MAX_WORKERS = 32;

static int64_t now_ns() {
  return std::chrono::duration_cast<std::chrono::nanoseconds>(
      std::chrono::steady_clock::now().time_since_epoch()).count();
}

struct Res { int64_t ns; int64_t chk; };

using JobFn = void (*)(void* ctx, int tid, int nt);

struct ParPool;
struct WorkerArg { ParPool* pool; int tid; };

struct ParPool {
  int nthreads;
  pthread_t threads[MAX_WORKERS];
  WorkerArg args[MAX_WORKERS];
  JobFn fn;
  void* ctx;
  alignas(128) std::atomic<uint64_t> epoch;
  alignas(128) std::atomic<int> done_count;
  alignas(128) std::atomic<bool> stop;
};

static inline void cpu_relax() {
#if defined(__aarch64__)
  __asm__ volatile("isb" ::: "memory");
#elif defined(__x86_64__)
  __asm__ volatile("pause" ::: "memory");
#endif
}

static void* worker_entry(void* raw) {
  auto* arg = static_cast<WorkerArg*>(raw);
  ParPool* p = arg->pool;
  int tid = arg->tid;
  uint64_t seen = 0;
  for (;;) {
    uint64_t cur = p->epoch.load(std::memory_order_acquire);
    while (cur == seen) {
      if (p->stop.load(std::memory_order_relaxed)) return nullptr;
      cpu_relax();
      cur = p->epoch.load(std::memory_order_acquire);
    }
    seen = cur;
    p->fn(p->ctx, tid, p->nthreads);
    p->done_count.fetch_add(1, std::memory_order_release);
  }
}

static void pool_init(ParPool& p, int nt) {
  p.nthreads = nt < 1 ? 1 : (nt > MAX_WORKERS ? MAX_WORKERS : nt);
  p.epoch.store(0);
  p.done_count.store(0);
  p.stop.store(false);
  for (int t = 1; t < p.nthreads; ++t) {
    p.args[t] = WorkerArg{&p, t};
    ::pthread_create(&p.threads[t], nullptr, worker_entry, &p.args[t]);
  }
}

static void pool_dispatch(ParPool& p, JobFn fn, void* ctx) {
  p.fn = fn;
  p.ctx = ctx;
  p.done_count.store(0, std::memory_order_relaxed);
  p.epoch.fetch_add(1, std::memory_order_release);
  fn(ctx, 0, p.nthreads);
  int want = p.nthreads - 1;
  while (p.done_count.load(std::memory_order_acquire) < want) {
    cpu_relax();
  }
}

static void pool_deinit(ParPool& p) {
  p.stop.store(true, std::memory_order_release);
  for (int t = 1; t < p.nthreads; ++t) ::pthread_join(p.threads[t], nullptr);
}

static Res bench_par_iter2(ParPool& pool) {
  int64_t best = std::numeric_limits<int64_t>::max();
  int64_t chk = 0;
  for (int r = 0; r < REPS; ++r) {
    entt::registry reg;
    std::vector<entt::entity> ents(1'000'000);
    reg.create(ents.begin(), ents.end());
    reg.insert<Pos>(ents.begin(), ents.end(), Pos{1.0f, 2.0f, 3.0f, 0.0f});
    reg.insert<Vel>(ents.begin(), ents.end(), Vel{0.25f, 0.5f, 0.75f, 0.0f});
    auto grp = reg.group<Pos, Vel>();
    struct Ctx { decltype(grp)* g; alignas(128) std::atomic<std::size_t> next; };
    Ctx ctx{&grp, 0};
    auto fn = [](void* raw, int /*tid*/, int /*nt*/) {
      auto* c = static_cast<Ctx*>(raw);
      auto& g = *c->g;
      std::size_t n = g.size();
      auto* ps = g.storage<Pos>();
      auto* vs = g.storage<Vel>();
      constexpr std::size_t kChunk = 16384;
      for (;;) {
        std::size_t lo = c->next.fetch_add(kChunk, std::memory_order_relaxed);
        if (lo >= n) break;
        std::size_t hi = (lo + kChunk < n) ? (lo + kChunk) : n;
        auto itP = ps->rbegin() + static_cast<std::ptrdiff_t>(lo);
        auto itV = vs->rbegin() + static_cast<std::ptrdiff_t>(lo);
        for (std::size_t i = lo; i < hi; ++i, ++itP, ++itV) {
          Pos& p = *itP;
          const Vel& v = *itV;
          p.x += v.vx;
          p.y += v.vy;
          p.z += v.vz;
        }
      }
    };
    int64_t t0 = now_ns();
    for (int tick = 0; tick < 20; ++tick) {
      ctx.next.store(0, std::memory_order_relaxed);
      pool_dispatch(pool, fn, &ctx);
    }
    int64_t dt = now_ns() - t0;
    if (dt < best) best = dt;
    double sum = 0.0;
    grp.each([&](const Pos& p, const Vel&) { sum += double(p.x) + double(p.y) + double(p.z); });
    chk = static_cast<int64_t>(sum * 4.0);
  }
  return {best, chk};
}

static Res bench_par_compute(ParPool& pool) {
  int64_t best = std::numeric_limits<int64_t>::max();
  int64_t chk = 0;
  for (int r = 0; r < REPS; ++r) {
    entt::registry reg;
    std::vector<entt::entity> ents(200'000);
    reg.create(ents.begin(), ents.end());
    reg.insert<Pos>(ents.begin(), ents.end(), Pos{1.0f, 2.0f, 3.0f, 0.0f});
    reg.insert<Vel>(ents.begin(), ents.end(), Vel{0.25f, 0.5f, 0.75f, 0.0f});
    reg.insert<Health>(ents.begin(), ents.end(), Health{100, 100});
    auto grp = reg.group<Pos, Vel, Health>();
    struct Ctx { decltype(grp)* g; alignas(128) std::atomic<std::size_t> next; };
    Ctx ctx{&grp, 0};
    auto fn = [](void* raw, int /*tid*/, int /*nt*/) {
      auto* c = static_cast<Ctx*>(raw);
      auto& g = *c->g;
      std::size_t n = g.size();
      auto* ps = g.storage<Pos>();
      auto* vs = g.storage<Vel>();
      auto* hs = g.storage<Health>();
      constexpr std::size_t kChunk = 2048;
      for (;;) {
        std::size_t lo = c->next.fetch_add(kChunk, std::memory_order_relaxed);
        if (lo >= n) break;
        std::size_t hi = (lo + kChunk < n) ? (lo + kChunk) : n;
        auto itP = ps->rbegin() + static_cast<std::ptrdiff_t>(lo);
        auto itV = vs->rbegin() + static_cast<std::ptrdiff_t>(lo);
        auto itH = hs->rbegin() + static_cast<std::ptrdiff_t>(lo);
        for (std::size_t i = lo; i < hi; ++i, ++itP, ++itV, ++itH) {
          Pos& p = *itP;
          const Vel& v = *itV;
          Health& h = *itH;
          p.x += v.vx;
          p.y += v.vy;
          p.z += v.vz;
          uint32_t s = static_cast<uint32_t>(h.hp);
          for (int k = 0; k < 64; ++k) s = (s * 1664525u + 1013904223u) ^ (s >> 13);
          h.hp = static_cast<int32_t>(s & 0x00FFFFFFu);
        }
      }
    };
    int64_t t0 = now_ns();
    for (int tick = 0; tick < 20; ++tick) {
      ctx.next.store(0, std::memory_order_relaxed);
      pool_dispatch(pool, fn, &ctx);
    }
    int64_t dt = now_ns() - t0;
    if (dt < best) best = dt;
    int64_t sum_hp = 0;
    double sum_pos = 0.0;
    grp.each([&](const Pos& p, const Vel&, const Health& h) {
      sum_hp += h.hp;
      sum_pos += double(p.x) + double(p.y) + double(p.z);
    });
    chk = sum_hp + static_cast<int64_t>(sum_pos * 4.0);
  }
  return {best, chk};
}

static Res bench_par_frag16(ParPool& pool) {
  int64_t best = std::numeric_limits<int64_t>::max();
  int64_t chk = 0;
  for (int r = 0; r < REPS; ++r) {
    entt::registry reg;
    std::vector<entt::entity> ents(500'000);
    reg.create(ents.begin(), ents.end());
    reg.insert<Pos>(ents.begin(), ents.end(), Pos{1.0f, 2.0f, 3.0f, 0.0f});
    reg.insert<Vel>(ents.begin(), ents.end(), Vel{0.25f, 0.5f, 0.75f, 0.0f});
    reg.insert<Health>(ents.begin(), ents.end(), Health{100, 100});
    for (int combo = 0; combo < 16; ++combo) {
      auto first = ents.begin() + combo * 31'250;
      auto last = first + 31'250;
      if (combo & 1) reg.insert<Tag0>(first, last, Tag0{1});
      if (combo & 2) reg.insert<Tag1>(first, last, Tag1{1});
      if (combo & 4) reg.insert<Tag2>(first, last, Tag2{1});
      if (combo & 8) reg.insert<Tag3>(first, last, Tag3{1});
    }
    auto view = reg.view<Pos, Vel, Health>();
    struct Ctx { entt::registry* r; decltype(view)* v; alignas(128) std::atomic<std::size_t> next; };
    Ctx ctx{&reg, &view, 0};
    auto fn = [](void* raw, int /*tid*/, int /*nt*/) {
      auto* c = static_cast<Ctx*>(raw);
      auto& sp = c->r->storage<Pos>();
      auto& sv = c->r->storage<Vel>();
      auto& sh = c->r->storage<Health>();
      std::size_t n = sp.size();
      const entt::entity* data = sp.data();
      constexpr std::size_t kChunk = 8192;
      for (;;) {
        std::size_t lo = c->next.fetch_add(kChunk, std::memory_order_relaxed);
        if (lo >= n) break;
        std::size_t hi = (lo + kChunk < n) ? (lo + kChunk) : n;
        for (std::size_t i = lo; i < hi; ++i) {
          entt::entity e = data[i];
          Pos& p = sp.get(e);
          const Vel& v = sv.get(e);
          Health& h = sh.get(e);
          p.x += v.vx;
          p.y += v.vy;
          p.z += v.vz;
          uint32_t s = static_cast<uint32_t>(h.hp);
          for (int k = 0; k < 16; ++k) s = (s * 1664525u + 1013904223u) ^ (s >> 13);
          h.hp = static_cast<int32_t>(s & 0x00FFFFFFu);
        }
      }
    };
    int64_t t0 = now_ns();
    for (int tick = 0; tick < 20; ++tick) {
      ctx.next.store(0, std::memory_order_relaxed);
      pool_dispatch(pool, fn, &ctx);
    }
    int64_t dt = now_ns() - t0;
    if (dt < best) best = dt;
    int64_t sum_hp = 0;
    double sum_pos = 0.0;
    view.each([&](const Pos& p, const Vel&, const Health& h) {
      sum_hp += h.hp;
      sum_pos += double(p.x) + double(p.y) + double(p.z);
    });
    chk = sum_hp + static_cast<int64_t>(sum_pos * 4.0);
  }
  return {best, chk};
}

static void emit(const char* name, Res r) {
  std::printf("%s,%lld,%lld\n", name, static_cast<long long>(r.ns), static_cast<long long>(r.chk));
}

int main() {
  long ncpu = ::sysconf(_SC_NPROCESSORS_ONLN);
  int nt = (ncpu > 0 && ncpu <= MAX_WORKERS) ? static_cast<int>(ncpu) : 8;
  ParPool pool{};
  pool_init(pool, nt);
  emit("par_iter2_1m_x20", bench_par_iter2(pool));
  emit("par_compute_200k_x20", bench_par_compute(pool));
  emit("par_frag16_500k_x20", bench_par_frag16(pool));
  pool_deinit(pool);
  return 0;
}
