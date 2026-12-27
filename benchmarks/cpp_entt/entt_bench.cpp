#include <chrono>
#include <cstdint>
#include <cstdio>
#include <limits>
#include <vector>
#include "entt.hpp"

struct Pos { float x, y, z, pad; };
struct Vel { float vx, vy, vz, pad; };
struct Health { int32_t hp, maxHp; };
struct Armor { uint32_t val; };
struct Status { int32_t code, ticks; };
struct Tag0 { uint8_t d; };
struct Tag1 { uint8_t d; };
struct Tag2 { uint8_t d; };
struct Tag3 { uint8_t d; };
struct DamageEvent { uint32_t src; int32_t amount; };

static constexpr int REPS = 5;

static int64_t now_ns() {
  return std::chrono::duration_cast<std::chrono::nanoseconds>(
      std::chrono::steady_clock::now().time_since_epoch()).count();
}

struct Res { int64_t ns; int64_t chk; };

static Res bench_spawn_batch() {
  int64_t best = std::numeric_limits<int64_t>::max();
  int64_t chk = 0;
  for (int r = 0; r < REPS; ++r) {
    int64_t t0 = now_ns();
    entt::registry reg;
    std::vector<entt::entity> ents(100000);
    reg.create(ents.begin(), ents.end());
    reg.insert<Pos>(ents.begin(), ents.end(), Pos{1.0f, 2.0f, 3.0f, 0.0f});
    reg.insert<Vel>(ents.begin(), ents.end(), Vel{0.25f, 0.5f, 0.75f, 0.0f});
    int64_t dt = now_ns() - t0;
    if (dt < best) best = dt;
    chk = static_cast<int64_t>(reg.storage<entt::entity>().in_use());
  }
  return {best, chk};
}

static Res bench_iter2() {
  int64_t best = std::numeric_limits<int64_t>::max();
  int64_t chk = 0;
  for (int r = 0; r < REPS; ++r) {
    entt::registry reg;
    std::vector<entt::entity> ents(100000);
    reg.create(ents.begin(), ents.end());
    reg.insert<Pos>(ents.begin(), ents.end(), Pos{1.0f, 2.0f, 3.0f, 0.0f});
    reg.insert<Vel>(ents.begin(), ents.end(), Vel{0.25f, 0.5f, 0.75f, 0.0f});
    auto grp = reg.group<Pos>(entt::get<Vel>);
    int64_t t0 = now_ns();
    for (int tick = 0; tick < 50; ++tick) {
      grp.each([](Pos &p, const Vel &v) {
        p.x += v.vx;
        p.y += v.vy;
        p.z += v.vz;
      });
    }
    int64_t dt = now_ns() - t0;
    if (dt < best) best = dt;
    double sum = 0.0;
    grp.each([&](const Pos &p, const Vel &) {
      sum += double(p.x) + double(p.y) + double(p.z);
    });
    chk = static_cast<int64_t>(sum * 4.0);
  }
  return {best, chk};
}

static Res bench_iter3() {
  int64_t best = std::numeric_limits<int64_t>::max();
  int64_t chk = 0;
  for (int r = 0; r < REPS; ++r) {
    entt::registry reg;
    std::vector<entt::entity> ents(100000);
    reg.create(ents.begin(), ents.end());
    reg.insert<Pos>(ents.begin(), ents.end(), Pos{1.0f, 2.0f, 3.0f, 0.0f});
    reg.insert<Vel>(ents.begin(), ents.end(), Vel{0.25f, 0.5f, 0.75f, 0.0f});
    reg.insert<Health>(ents.begin(), ents.end(), Health{100, 100});
    auto grp = reg.group<Pos, Vel, Health>();
    int64_t t0 = now_ns();
    for (int tick = 0; tick < 50; ++tick) {
      grp.each([](Pos &p, const Vel &v, Health &h) {
        p.x += v.vx;
        p.y += v.vy;
        p.z += v.vz;
        h.hp += 1;
      });
    }
    int64_t dt = now_ns() - t0;
    if (dt < best) best = dt;
    int64_t sumHp = 0;
    grp.each([&](const Pos &, const Vel &, const Health &h) { sumHp += h.hp; });
    chk = sumHp;
  }
  return {best, chk};
}

static Res bench_iter_frag16() {
  int64_t best = std::numeric_limits<int64_t>::max();
  int64_t chk = 0;
  for (int r = 0; r < REPS; ++r) {
    entt::registry reg;
    for (int combo = 0; combo < 16; ++combo) {
      for (int k = 0; k < 6250; ++k) {
        auto e = reg.create();
        reg.emplace<Pos>(e, Pos{1.0f, 2.0f, 3.0f, 0.0f});
        reg.emplace<Vel>(e, Vel{0.25f, 0.5f, 0.75f, 0.0f});
        if (combo & 1) reg.emplace<Tag0>(e, Tag0{1});
        if (combo & 2) reg.emplace<Tag1>(e, Tag1{1});
        if (combo & 4) reg.emplace<Tag2>(e, Tag2{1});
        if (combo & 8) reg.emplace<Tag3>(e, Tag3{1});
      }
    }
    auto view = reg.view<Pos, const Vel>();
    int64_t t0 = now_ns();
    for (int tick = 0; tick < 50; ++tick) {
      view.each([](Pos &p, const Vel &v) {
        p.x += v.vx;
        p.y += v.vy;
        p.z += v.vz;
      });
    }
    int64_t dt = now_ns() - t0;
    if (dt < best) best = dt;
    double sum = 0.0;
    view.each([&](const Pos &p, const Vel &) {
      sum += double(p.x) + double(p.y) + double(p.z);
    });
    chk = static_cast<int64_t>(sum * 4.0);
  }
  return {best, chk};
}

static Res bench_sparse_churn() {
  int64_t best = std::numeric_limits<int64_t>::max();
  int64_t chk = 0;
  for (int r = 0; r < REPS; ++r) {
    entt::registry reg;
    std::vector<entt::entity> ents(50000);
    reg.create(ents.begin(), ents.end());
    int64_t t0 = now_ns();
    for (int i = 0; i < 50000; ++i) {
      reg.emplace<Status>(ents[i], Status{i & 7, 10});
    }
    int64_t acc = 0;
    for (auto e : reg.view<Status>()) {
      acc += reg.get<Status>(e).ticks;
    }
    for (int i = 0; i < 50000; ++i) {
      reg.remove<Status>(ents[i]);
    }
    int64_t dt = now_ns() - t0;
    if (dt < best) best = dt;
    chk = acc + static_cast<int64_t>(reg.storage<Status>().size());
  }
  return {best, chk};
}

static Res bench_table_add_remove() {
  int64_t best = std::numeric_limits<int64_t>::max();
  int64_t chk = 0;
  for (int r = 0; r < REPS; ++r) {
    entt::registry reg;
    std::vector<entt::entity> ents(20000);
    reg.create(ents.begin(), ents.end());
    reg.insert<Pos>(ents.begin(), ents.end(), Pos{1.0f, 2.0f, 3.0f, 0.0f});
    reg.insert<Vel>(ents.begin(), ents.end(), Vel{0.25f, 0.5f, 0.75f, 0.0f});
    int64_t t0 = now_ns();
    for (int i = 0; i < 20000; ++i) {
      reg.emplace<Armor>(ents[i], Armor{static_cast<uint32_t>(i)});
    }
    for (int i = 0; i < 20000; ++i) {
      reg.remove<Armor>(ents[i]);
    }
    int64_t dt = now_ns() - t0;
    if (dt < best) best = dt;
    chk = static_cast<int64_t>(reg.storage<entt::entity>().in_use());
  }
  return {best, chk};
}

struct EventSink {
  int64_t sum = 0;
  void on(const DamageEvent &ev) { sum += ev.amount; }
};

static Res bench_events() {
  int64_t best = std::numeric_limits<int64_t>::max();
  int64_t chk = 0;
  for (int r = 0; r < REPS; ++r) {
    entt::dispatcher disp;
    EventSink sink;
    disp.sink<DamageEvent>().connect<&EventSink::on>(sink);
    int64_t t0 = now_ns();
    for (int frame = 0; frame < 10; ++frame) {
      for (int i = 0; i < 100000; ++i) {
        disp.enqueue<DamageEvent>(DamageEvent{static_cast<uint32_t>(i), (i & 15) + 1});
      }
      disp.update<DamageEvent>();
    }
    int64_t dt = now_ns() - t0;
    if (dt < best) best = dt;
    chk = sink.sum;
  }
  return {best, chk};
}

static void emit(const char *name, Res r) {
  std::printf("%s,%lld,%lld\n", name, (long long)r.ns, (long long)r.chk);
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
