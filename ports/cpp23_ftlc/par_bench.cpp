// Multi-threaded Pure non-OOP C++26 Phalanx benchmark (compiled by FTLC & Clang++).
// Zero OOP: pure POD persistent pthread worker pool with atomic generation dispatch.
// Prints CSV: `bench_name,best_ns,checksum`.

#include <atomic>
#include <cstdio>
#include <cstdint>
#include <limits>
#include <pthread.h>
#include <time.h>
#include <unistd.h>
#include "phalanx.hpp"

using namespace phalanx;

struct Pos { float x, y, z, pad; };
struct Vel { float vx, vy, vz, pad; };
struct Health { int32_t hp, max_hp; };
struct Tag0 { uint8_t d; };
struct Tag1 { uint8_t d; };
struct Tag2 { uint8_t d; };
struct Tag3 { uint8_t d; };

inline constexpr ComponentId kCidPos = 0;
inline constexpr ComponentId kCidVel = 1;
inline constexpr ComponentId kCidHealth = 2;
inline constexpr ComponentId kCidTag0 = 4;
inline constexpr ComponentId kCidTag1 = 5;
inline constexpr ComponentId kCidTag2 = 6;
inline constexpr ComponentId kCidTag3 = 7;

inline constexpr int kReps = 5;
inline constexpr int kMaxWorkers = 32;

struct BenchRes { int64_t ns; int64_t chk; };

static int64_t now_ns() {
  struct timespec ts{};
  ::clock_gettime(CLOCK_MONOTONIC, &ts);
  return static_cast<int64_t>(ts.tv_sec) * 1'000'000'000LL + static_cast<int64_t>(ts.tv_nsec);
}

// ---------------------------------------------------------------------------
// Zero-OOP Persistent Thread Pool (atomic generation barrier, zero malloc/tick)
// ---------------------------------------------------------------------------

using JobFn = void (*)(void* ctx, int tid, int nthreads);

struct ParPool;
struct WorkerArg {
  ParPool* pool;
  int tid;
};

static PX_INLINE void cpu_relax() {
#if defined(__aarch64__)
  __asm__ volatile("isb" ::: "memory");
#elif defined(__x86_64__)
  __asm__ volatile("pause" ::: "memory");
#endif
}

struct ParPool {
  int nthreads;
  pthread_t threads[kMaxWorkers];
  WorkerArg args[kMaxWorkers];
  JobFn fn;
  void* ctx;
  alignas(128) std::atomic<uint64_t> epoch;
  alignas(128) std::atomic<int> done_count;
  alignas(128) std::atomic<bool> stop;
};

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

static void pool_init(ParPool& p, int nthreads) {
  if (nthreads < 1) nthreads = 1;
  if (nthreads > kMaxWorkers) nthreads = kMaxWorkers;
  p.nthreads = nthreads;
  p.fn = nullptr;
  p.ctx = nullptr;
  p.epoch.store(0, std::memory_order_relaxed);
  p.done_count.store(0, std::memory_order_relaxed);
  p.stop.store(false, std::memory_order_relaxed);
  for (int t = 1; t < nthreads; ++t) {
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
  for (int t = 1; t < p.nthreads; ++t) {
    ::pthread_join(p.threads[t], nullptr);
  }
}

// ---------------------------------------------------------------------------
// Kernels
// ---------------------------------------------------------------------------

static PX_INLINE void kernel_iter2(Pos* PX_RESTRICT p, const Vel* PX_RESTRICT v, std::size_t lo, std::size_t hi) {
  for (std::size_t i = lo; i < hi; ++i) {
    p[i].x += v[i].vx;
    p[i].y += v[i].vy;
    p[i].z += v[i].vz;
  }
}

template <int Rounds>
static PX_INLINE void kernel_compute(
    Pos* PX_RESTRICT p, const Vel* PX_RESTRICT v, Health* PX_RESTRICT h,
    std::size_t lo, std::size_t hi) {
  for (std::size_t i = lo; i < hi; ++i) {
    p[i].x += v[i].vx;
    p[i].y += v[i].vy;
    p[i].z += v[i].vz;
    uint32_t s = static_cast<uint32_t>(h[i].hp);
    for (int k = 0; k < Rounds; ++k) {
      s = (s * 1664525u + 1013904223u) ^ (s >> 13);
    }
    h[i].hp = static_cast<int32_t>(s & 0x00FF'FFFFu);
  }
}

struct Iter2Job { Pos* p; const Vel* v; std::size_t n; alignas(128) std::atomic<std::size_t> next; };
static void run_iter2_job(void* raw, int /*tid*/, int /*nt*/) {
  auto* j = static_cast<Iter2Job*>(raw);
  constexpr std::size_t kChunk = 16384;
  for (;;) {
    std::size_t lo = j->next.fetch_add(kChunk, std::memory_order_relaxed);
    if (lo >= j->n) break;
    std::size_t hi = (lo + kChunk < j->n) ? (lo + kChunk) : j->n;
    kernel_iter2(j->p, j->v, lo, hi);
  }
}

struct ComputeJob { Pos* p; const Vel* v; Health* h; std::size_t n; alignas(128) std::atomic<std::size_t> next; };
static void run_compute_job(void* raw, int /*tid*/, int /*nt*/) {
  auto* j = static_cast<ComputeJob*>(raw);
  constexpr std::size_t kChunk = 2048;
  for (;;) {
    std::size_t lo = j->next.fetch_add(kChunk, std::memory_order_relaxed);
    if (lo >= j->n) break;
    std::size_t hi = (lo + kChunk < j->n) ? (lo + kChunk) : j->n;
    kernel_compute<64>(j->p, j->v, j->h, lo, hi);
  }
}

struct FragJob { World* w; QueryPlan* q; alignas(128) std::atomic<std::size_t> next; };
static void run_frag_job(void* raw, int /*tid*/, int /*nt*/) {
  auto* j = static_cast<FragJob*>(raw);
  std::size_t m = j->q->matches.len;
  for (;;) {
    std::size_t mi = j->next.fetch_add(1, std::memory_order_relaxed);
    if (mi >= m) break;
    const MatchedTable& mt = j->q->matches.data[mi];
    ArchetypeTable& tbl = j->w->tables.data[mt.table_id];
    kernel_compute<16>(
        reinterpret_cast<Pos*>(tbl.columns.data[mt.cols[0]].buf.data),
        reinterpret_cast<const Vel*>(tbl.columns.data[mt.cols[1]].buf.data),
        reinterpret_cast<Health*>(tbl.columns.data[mt.cols[2]].buf.data),
        0, tbl.len);
  }
}

static BenchRes bench_par_iter2(ParPool& pool) {
  int64_t best = std::numeric_limits<int64_t>::max();
  int64_t chk = 0;
  for (int r = 0; r < kReps; ++r) {
    World w = world_init();
    world_register<Pos>(w, kCidPos);
    world_register<Vel>(w, kCidVel);
    (void)world_spawn_batch2(w, 1'000'000, kCidPos, Pos{1.0f, 2.0f, 3.0f, 0.0f}, kCidVel, Vel{0.25f, 0.5f, 0.75f, 0.0f});
    QueryPlan q = query_init2(kCidPos, kCidVel);
    query_sync(q, w);
    const MatchedTable& mt = q.matches.data[0];
    ArchetypeTable& tbl = w.tables.data[mt.table_id];
    Iter2Job job{
        reinterpret_cast<Pos*>(tbl.columns.data[mt.cols[0]].buf.data),
        reinterpret_cast<const Vel*>(tbl.columns.data[mt.cols[1]].buf.data),
        tbl.len, 0};
    int64_t t0 = now_ns();
    for (int tick = 0; tick < 20; ++tick) {
      job.next.store(0, std::memory_order_relaxed);
      pool_dispatch(pool, run_iter2_job, &job);
    }
    int64_t dt = now_ns() - t0;
    if (dt < best) best = dt;
    double sum = 0.0;
    for (std::size_t i = 0; i < tbl.len; ++i) {
      sum += static_cast<double>(job.p[i].x) + static_cast<double>(job.p[i].y) + static_cast<double>(job.p[i].z);
    }
    chk = static_cast<int64_t>(sum * 4.0);
    query_deinit(q);
    world_deinit(w);
  }
  return BenchRes{best, chk};
}

static BenchRes bench_par_compute(ParPool& pool) {
  int64_t best = std::numeric_limits<int64_t>::max();
  int64_t chk = 0;
  for (int r = 0; r < kReps; ++r) {
    World w = world_init();
    world_register<Pos>(w, kCidPos);
    world_register<Vel>(w, kCidVel);
    world_register<Health>(w, kCidHealth);
    (void)world_spawn_batch3(w, 200'000, kCidPos, Pos{1.0f, 2.0f, 3.0f, 0.0f},
                             kCidVel, Vel{0.25f, 0.5f, 0.75f, 0.0f}, kCidHealth, Health{100, 100});
    QueryPlan q = query_init3(kCidPos, kCidVel, kCidHealth);
    query_sync(q, w);
    const MatchedTable& mt = q.matches.data[0];
    ArchetypeTable& tbl = w.tables.data[mt.table_id];
    ComputeJob job{
        reinterpret_cast<Pos*>(tbl.columns.data[mt.cols[0]].buf.data),
        reinterpret_cast<const Vel*>(tbl.columns.data[mt.cols[1]].buf.data),
        reinterpret_cast<Health*>(tbl.columns.data[mt.cols[2]].buf.data),
        tbl.len, 0};
    int64_t t0 = now_ns();
    for (int tick = 0; tick < 20; ++tick) {
      job.next.store(0, std::memory_order_relaxed);
      pool_dispatch(pool, run_compute_job, &job);
    }
    int64_t dt = now_ns() - t0;
    if (dt < best) best = dt;
    int64_t sum_hp = 0;
    double sum_pos = 0.0;
    for (std::size_t i = 0; i < tbl.len; ++i) {
      sum_hp += job.h[i].hp;
      sum_pos += static_cast<double>(job.p[i].x) + static_cast<double>(job.p[i].y) + static_cast<double>(job.p[i].z);
    }
    chk = sum_hp + static_cast<int64_t>(sum_pos * 4.0);
    query_deinit(q);
    world_deinit(w);
  }
  return BenchRes{best, chk};
}

static BenchRes bench_par_frag16(ParPool& pool) {
  int64_t best = std::numeric_limits<int64_t>::max();
  int64_t chk = 0;
  for (int r = 0; r < kReps; ++r) {
    World w = world_init();
    world_register<Pos>(w, kCidPos);
    world_register<Vel>(w, kCidVel);
    world_register<Health>(w, kCidHealth);
    world_register<Tag0>(w, kCidTag0);
    world_register<Tag1>(w, kCidTag1);
    world_register<Tag2>(w, kCidTag2);
    world_register<Tag3>(w, kCidTag3);
    for (int combo = 0; combo < 16; ++combo) {
      ComponentMask m = mask_with_bit(mask_with_bit(mask_single(kCidPos), kCidVel), kCidHealth);
      if (combo & 1) m = mask_with_bit(m, kCidTag0);
      if (combo & 2) m = mask_with_bit(m, kCidTag1);
      if (combo & 4) m = mask_with_bit(m, kCidTag2);
      if (combo & 8) m = mask_with_bit(m, kCidTag3);
      uint32_t tid = world_get_or_create_table(w, m);
      ArchetypeTable& tbl = w.tables.data[tid];
      std::size_t sr = table_push_rows_uninit(tbl, 31'250);
      entity_reserve_fresh_slots(w.entities, 31'250, tid, static_cast<uint32_t>(sr), tbl.entities.data + sr);
      Pos* cp = table_col_ptr<Pos>(tbl, kCidPos);
      Vel* cv = table_col_ptr<Vel>(tbl, kCidVel);
      Health* ch = table_col_ptr<Health>(tbl, kCidHealth);
      for (std::size_t i = 0; i < 31'250; ++i) {
        cp[sr + i] = Pos{1.0f, 2.0f, 3.0f, 0.0f};
        cv[sr + i] = Vel{0.25f, 0.5f, 0.75f, 0.0f};
        ch[sr + i] = Health{100, 100};
      }
    }
    QueryPlan q = query_init3(kCidPos, kCidVel, kCidHealth);
    query_sync(q, w);
    FragJob job{&w, &q, 0};
    int64_t t0 = now_ns();
    for (int tick = 0; tick < 20; ++tick) {
      job.next.store(0, std::memory_order_relaxed);
      pool_dispatch(pool, run_frag_job, &job);
    }
    int64_t dt = now_ns() - t0;
    if (dt < best) best = dt;
    int64_t sum_hp = 0;
    double sum_pos = 0.0;
    for (std::size_t mi = 0; mi < q.matches.len; ++mi) {
      const MatchedTable& mt = q.matches.data[mi];
      ArchetypeTable& tbl = w.tables.data[mt.table_id];
      const Pos* p = reinterpret_cast<const Pos*>(tbl.columns.data[mt.cols[0]].buf.data);
      const Health* h = reinterpret_cast<const Health*>(tbl.columns.data[mt.cols[2]].buf.data);
      for (std::size_t i = 0; i < tbl.len; ++i) {
        sum_hp += h[i].hp;
        sum_pos += static_cast<double>(p[i].x) + static_cast<double>(p[i].y) + static_cast<double>(p[i].z);
      }
    }
    chk = sum_hp + static_cast<int64_t>(sum_pos * 4.0);
    query_deinit(q);
    world_deinit(w);
  }
  return BenchRes{best, chk};
}

static void emit(const char* name, BenchRes r) {
  std::printf("%s,%lld,%lld\n", name, static_cast<long long>(r.ns), static_cast<long long>(r.chk));
}

int main() {
  long ncpu = ::sysconf(_SC_NPROCESSORS_ONLN);
  int nt = (ncpu > 0 && ncpu <= kMaxWorkers) ? static_cast<int>(ncpu) : 8;
  ParPool pool{};
  pool_init(pool, nt);
  emit("par_iter2_1m_x20", bench_par_iter2(pool));
  emit("par_compute_200k_x20", bench_par_compute(pool));
  emit("par_frag16_500k_x20", bench_par_frag16(pool));
  pool_deinit(pool);
  return 0;
}
