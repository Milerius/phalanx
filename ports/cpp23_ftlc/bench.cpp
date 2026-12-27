// Exact 1:1 7-benchmark suite for Pure non-OOP C++23 Phalanx ECS (FTLC & Clang++).
// Prints CSV: `bench_name,best_ns,checksum`.

#include <cstdio>
#include <cstdint>
#include <limits>
#include <time.h>
#include "phalanx.hpp"

using namespace phalanx;

struct Pos { float x, y, z, pad; };
struct Vel { float vx, vy, vz, pad; };
struct Health { int32_t hp, max_hp; };
struct Armor { uint32_t val; };
struct Status { int32_t code, ticks; };
struct Tag0 { uint8_t d; };
struct Tag1 { uint8_t d; };
struct Tag2 { uint8_t d; };
struct Tag3 { uint8_t d; };
struct DamageEvent { uint32_t src; int32_t amount; };

inline constexpr ComponentId kCidPos = 0;
inline constexpr ComponentId kCidVel = 1;
inline constexpr ComponentId kCidHealth = 2;
inline constexpr ComponentId kCidArmor = 3;
inline constexpr ComponentId kCidTag0 = 4;
inline constexpr ComponentId kCidTag1 = 5;
inline constexpr ComponentId kCidTag2 = 6;
inline constexpr ComponentId kCidTag3 = 7;

inline constexpr int kReps = 5;

struct BenchRes { int64_t ns; int64_t chk; };

static int64_t now_ns() {
  struct timespec ts{};
  ::clock_gettime(CLOCK_MONOTONIC, &ts);
  return static_cast<int64_t>(ts.tv_sec) * 1'000'000'000LL + static_cast<int64_t>(ts.tv_nsec);
}

static PX_INLINE void step_iter2(Pos* PX_RESTRICT p, const Vel* PX_RESTRICT v, std::size_t n) {
  Pos* PX_RESTRICT pa = PX_ASSUME_ALIGNED64(p);
  const Vel* PX_RESTRICT va = PX_ASSUME_ALIGNED64(v);
  for (std::size_t i = 0; i < n; ++i) {
    pa[i].x += va[i].vx;
    pa[i].y += va[i].vy;
    pa[i].z += va[i].vz;
  }
}

static PX_INLINE void step_iter3(Pos* PX_RESTRICT p, const Vel* PX_RESTRICT v, Health* PX_RESTRICT h, std::size_t n) {
  Pos* PX_RESTRICT pa = PX_ASSUME_ALIGNED64(p);
  const Vel* PX_RESTRICT va = PX_ASSUME_ALIGNED64(v);
  Health* PX_RESTRICT ha = PX_ASSUME_ALIGNED64(h);
  for (std::size_t i = 0; i < n; ++i) {
    pa[i].x += va[i].vx;
    pa[i].y += va[i].vy;
    pa[i].z += va[i].vz;
    ha[i].hp += 1;
  }
}

static BenchRes bench_spawn_batch() {
  int64_t best = std::numeric_limits<int64_t>::max();
  int64_t chk = 0;
  for (int r = 0; r < kReps; ++r) {
    int64_t t0 = now_ns();
    World w = world_init();
    world_register<Pos>(w, kCidPos);
    world_register<Vel>(w, kCidVel);
    (void)world_spawn_batch2(w, 100'000, kCidPos, Pos{1.0f, 2.0f, 3.0f, 0.0f}, kCidVel, Vel{0.25f, 0.5f, 0.75f, 0.0f});
    int64_t dt = now_ns() - t0;
    if (dt < best) best = dt;
    chk = static_cast<int64_t>(w.entities.alive_count);
    world_deinit(w);
  }
  return BenchRes{best, chk};
}

static BenchRes bench_iter2() {
  int64_t best = std::numeric_limits<int64_t>::max();
  int64_t chk = 0;
  for (int r = 0; r < kReps; ++r) {
    World w = world_init();
    world_register<Pos>(w, kCidPos);
    world_register<Vel>(w, kCidVel);
    (void)world_spawn_batch2(w, 100'000, kCidPos, Pos{1.0f, 2.0f, 3.0f, 0.0f}, kCidVel, Vel{0.25f, 0.5f, 0.75f, 0.0f});
    QueryPlan q = query_init2(kCidPos, kCidVel);
    query_sync(q, w);
    int64_t t0 = now_ns();
    for (int tick = 0; tick < 50; ++tick) {
      query_sync(q, w);
      for (std::size_t mi = 0; mi < q.matches.len; ++mi) {
        const MatchedTable& mt = q.matches.data[mi];
        ArchetypeTable& tbl = w.tables.data[mt.table_id];
        if (tbl.len == 0) continue;
        step_iter2(reinterpret_cast<Pos*>(tbl.columns.data[mt.cols[0]].buf.data),
                   reinterpret_cast<const Vel*>(tbl.columns.data[mt.cols[1]].buf.data),
                   tbl.len);
      }
    }
    int64_t dt = now_ns() - t0;
    if (dt < best) best = dt;
    double sum = 0.0;
    for (std::size_t mi = 0; mi < q.matches.len; ++mi) {
      const MatchedTable& mt = q.matches.data[mi];
      ArchetypeTable& tbl = w.tables.data[mt.table_id];
      const Pos* p = reinterpret_cast<const Pos*>(tbl.columns.data[mt.cols[0]].buf.data);
      for (std::size_t i = 0; i < tbl.len; ++i) {
        sum += static_cast<double>(p[i].x) + static_cast<double>(p[i].y) + static_cast<double>(p[i].z);
      }
    }
    chk = static_cast<int64_t>(sum * 4.0);
    query_deinit(q);
    world_deinit(w);
  }
  return BenchRes{best, chk};
}

static BenchRes bench_iter3() {
  int64_t best = std::numeric_limits<int64_t>::max();
  int64_t chk = 0;
  for (int r = 0; r < kReps; ++r) {
    World w = world_init();
    world_register<Pos>(w, kCidPos);
    world_register<Vel>(w, kCidVel);
    world_register<Health>(w, kCidHealth);
    (void)world_spawn_batch3(w, 100'000, kCidPos, Pos{1.0f, 2.0f, 3.0f, 0.0f},
                             kCidVel, Vel{0.25f, 0.5f, 0.75f, 0.0f}, kCidHealth, Health{100, 100});
    QueryPlan q = query_init3(kCidPos, kCidVel, kCidHealth);
    query_sync(q, w);
    int64_t t0 = now_ns();
    for (int tick = 0; tick < 50; ++tick) {
      query_sync(q, w);
      for (std::size_t mi = 0; mi < q.matches.len; ++mi) {
        const MatchedTable& mt = q.matches.data[mi];
        ArchetypeTable& tbl = w.tables.data[mt.table_id];
        if (tbl.len == 0) continue;
        step_iter3(reinterpret_cast<Pos*>(tbl.columns.data[mt.cols[0]].buf.data),
                   reinterpret_cast<const Vel*>(tbl.columns.data[mt.cols[1]].buf.data),
                   reinterpret_cast<Health*>(tbl.columns.data[mt.cols[2]].buf.data),
                   tbl.len);
      }
    }
    int64_t dt = now_ns() - t0;
    if (dt < best) best = dt;
    int64_t sum_hp = 0;
    for (std::size_t mi = 0; mi < q.matches.len; ++mi) {
      const MatchedTable& mt = q.matches.data[mi];
      ArchetypeTable& tbl = w.tables.data[mt.table_id];
      const Health* h = reinterpret_cast<const Health*>(tbl.columns.data[mt.cols[2]].buf.data);
      for (std::size_t i = 0; i < tbl.len; ++i) sum_hp += h[i].hp;
    }
    chk = sum_hp;
    query_deinit(q);
    world_deinit(w);
  }
  return BenchRes{best, chk};
}

static BenchRes bench_iter_frag16() {
  int64_t best = std::numeric_limits<int64_t>::max();
  int64_t chk = 0;
  for (int r = 0; r < kReps; ++r) {
    World w = world_init();
    world_register<Pos>(w, kCidPos);
    world_register<Vel>(w, kCidVel);
    world_register<Tag0>(w, kCidTag0);
    world_register<Tag1>(w, kCidTag1);
    world_register<Tag2>(w, kCidTag2);
    world_register<Tag3>(w, kCidTag3);
    for (int combo = 0; combo < 16; ++combo) {
      for (int k = 0; k < 6250; ++k) {
        EntityId e = world_spawn2(w, kCidPos, Pos{1.0f, 2.0f, 3.0f, 0.0f}, kCidVel, Vel{0.25f, 0.5f, 0.75f, 0.0f});
        if (combo & 1) (void)world_set_component(w, e, kCidTag0, Tag0{1});
        if (combo & 2) (void)world_set_component(w, e, kCidTag1, Tag1{1});
        if (combo & 4) (void)world_set_component(w, e, kCidTag2, Tag2{1});
        if (combo & 8) (void)world_set_component(w, e, kCidTag3, Tag3{1});
      }
    }
    QueryPlan q = query_init2(kCidPos, kCidVel);
    query_sync(q, w);
    int64_t t0 = now_ns();
    for (int tick = 0; tick < 50; ++tick) {
      query_sync(q, w);
      for (std::size_t mi = 0; mi < q.matches.len; ++mi) {
        const MatchedTable& mt = q.matches.data[mi];
        ArchetypeTable& tbl = w.tables.data[mt.table_id];
        if (tbl.len == 0) continue;
        step_iter2(reinterpret_cast<Pos*>(tbl.columns.data[mt.cols[0]].buf.data),
                   reinterpret_cast<const Vel*>(tbl.columns.data[mt.cols[1]].buf.data),
                   tbl.len);
      }
    }
    int64_t dt = now_ns() - t0;
    if (dt < best) best = dt;
    double sum = 0.0;
    for (std::size_t mi = 0; mi < q.matches.len; ++mi) {
      const MatchedTable& mt = q.matches.data[mi];
      ArchetypeTable& tbl = w.tables.data[mt.table_id];
      const Pos* p = reinterpret_cast<const Pos*>(tbl.columns.data[mt.cols[0]].buf.data);
      for (std::size_t i = 0; i < tbl.len; ++i) {
        sum += static_cast<double>(p[i].x) + static_cast<double>(p[i].y) + static_cast<double>(p[i].z);
      }
    }
    chk = static_cast<int64_t>(sum * 4.0);
    query_deinit(q);
    world_deinit(w);
  }
  return BenchRes{best, chk};
}

static BenchRes bench_sparse_churn() {
  int64_t best = std::numeric_limits<int64_t>::max();
  int64_t chk = 0;
  for (int r = 0; r < kReps; ++r) {
    World w = world_init();
    world_register<Pos>(w, kCidPos);
    AlignedBuf<EntityId> ents = buf_init<EntityId>();
    buf_reserve(ents, 50'000);
    for (int i = 0; i < 50'000; ++i) buf_push(ents, world_spawn(w));
    SparsePool<Status> sp = sparse_init<Status>();
    int64_t t0 = now_ns();
    for (int i = 0; i < 50'000; ++i) {
      (void)sparse_upsert(sp, ents.data[i], Status{i & 7, 10});
    }
    int64_t acc = 0;
    for (std::size_t i = 0; i < sp.dense_values.len; ++i) acc += sp.dense_values.data[i].ticks;
    for (int i = 0; i < 50'000; ++i) {
      (void)sparse_remove(sp, ents.data[i]);
    }
    int64_t dt = now_ns() - t0;
    if (dt < best) best = dt;
    chk = acc + static_cast<int64_t>(sp.dense_entities.len);
    sparse_deinit(sp);
    buf_deinit(ents);
    world_deinit(w);
  }
  return BenchRes{best, chk};
}

static BenchRes bench_table_add_remove() {
  int64_t best = std::numeric_limits<int64_t>::max();
  int64_t chk = 0;
  for (int r = 0; r < kReps; ++r) {
    World w = world_init();
    world_register<Pos>(w, kCidPos);
    world_register<Vel>(w, kCidVel);
    world_register<Armor>(w, kCidArmor);
    AlignedBuf<EntityId> ents = buf_init<EntityId>();
    buf_reserve(ents, 20'000);
    for (int i = 0; i < 20'000; ++i) {
      buf_push(ents, world_spawn2(w, kCidPos, Pos{1.0f, 2.0f, 3.0f, 0.0f}, kCidVel, Vel{0.25f, 0.5f, 0.75f, 0.0f}));
    }
    int64_t t0 = now_ns();
    for (uint32_t i = 0; i < 20'000; ++i) {
      (void)world_set_component(w, ents.data[i], kCidArmor, Armor{i});
    }
    for (uint32_t i = 0; i < 20'000; ++i) {
      (void)world_remove_component(w, ents.data[i], kCidArmor);
    }
    int64_t dt = now_ns() - t0;
    if (dt < best) best = dt;
    chk = static_cast<int64_t>(w.entities.alive_count);
    buf_deinit(ents);
    world_deinit(w);
  }
  return BenchRes{best, chk};
}

static BenchRes bench_events() {
  int64_t best = std::numeric_limits<int64_t>::max();
  int64_t chk = 0;
  for (int r = 0; r < kReps; ++r) {
    EventChannel<DamageEvent> ch = event_channel_init<DamageEvent>();
    EventCursor cur{0, 0, 0};
    int64_t sum = 0;
    int64_t t0 = now_ns();
    for (int frame = 0; frame < 10; ++frame) {
      EventWriter<DamageEvent> wr = event_writer_open(ch);
      for (uint32_t i = 0; i < 100'000; ++i) {
        event_emit(wr, DamageEvent{i, static_cast<int32_t>((i & 15u) + 1u)});
      }
      event_commit(wr);
      auto v = event_drain(ch, cur);
      for (std::size_t i = 0; i < v.prev_len; ++i) sum += v.prev_ptr[i].amount;
      for (std::size_t i = 0; i < v.curr_len; ++i) sum += v.curr_ptr[i].amount;
      event_swap(ch);
    }
    int64_t dt = now_ns() - t0;
    if (dt < best) best = dt;
    chk = sum;
    event_channel_deinit(ch);
  }
  return BenchRes{best, chk};
}

static void emit(const char* name, BenchRes r) {
  std::printf("%s,%lld,%lld\n", name, static_cast<long long>(r.ns), static_cast<long long>(r.chk));
}

int main() {
  emit("spawn_batch_100k", bench_spawn_batch());
  emit("iter2_100k_x50", bench_iter2());
  emit("iter3_100k_x50", bench_iter3());
  emit("iter_frag16_100k_x50", bench_iter_frag16());
  emit("churn_sparse_50k", bench_sparse_churn());
  emit("add_remove_table_20k", bench_table_add_remove());
  emit("events_100k_x10", bench_events());
  return 0;
}
