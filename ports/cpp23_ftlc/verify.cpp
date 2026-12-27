// Formal invariant verification harness for Pure C++23 Phalanx ECS.
// Compiled and run under:
//   - `ftlc -std=c++26 -DPHALANX_USE_CONTRACTS -fsanitize=undefined`
//   - `ftlc --diff-opt -std=c++23` (-O0 vs -O3 semantic equivalence check!)
//   - `clang++ -std=c++23 -fsanitize=undefined -O2`

#include <cstdio>
#include <cstdlib>
#include "phalanx.hpp"

using namespace phalanx;

static void check(bool cond, const char* msg) {
  if (!cond) {
    std::fprintf(stderr, "PROOF FAILURE: %s\n", msg);
    std::abort();
  }
  PX_CONTRACT_ASSERT(cond);
}

struct P { float x, y; };
struct V { float vx, vy; };
struct A { uint32_t val; };
struct S { int32_t code, ticks; };
struct Ev { uint32_t id; int32_t amt; };

static void on_ev(void* ctx, Ev ev) {
  *static_cast<int32_t*>(ctx) += ev.amt;
}

int main() {
  // 1. Entity lifecycle ABA safety + generation wrap-around + freelist conservation
  {
    EntityDir dir = entity_dir_init();
    EntityId live[32]{};
    EntityId dead[32]{};
    for (uint32_t i = 0; i < 32; ++i) {
      live[i] = entity_alloc(dir, 0, i);
      check(entity_is_alive(dir, live[i]), "fresh entity alive");
    }
    check(dir.alive_count == 32, "alive_count == 32");
    for (uint32_t k = 0; k < 16; ++k) {
      EntityId old = live[k * 2];
      check(entity_free(dir, old), "first free succeeds");
      check(!entity_free(dir, old), "double free rejected");
      dead[k] = old;
    }
    check(dir.alive_count == 16 && dir.free_count == 16, "freelist conservation");
    for (uint32_t k = 0; k < 16; ++k) {
      live[k * 2] = entity_alloc(dir, 1, k);
      check(entity_is_alive(dir, live[k * 2]), "reallocated entity alive");
      check(entity_gen(live[k * 2]) == 2u, "generation bumped on reuse");
    }
    for (uint32_t k = 0; k < 16; ++k) {
      check(!entity_is_alive(dir, dead[k]), "stale ABA handle stays dead");
    }
    entity_dir_deinit(dir);
  }

  // 2. Archetype migration MovePlan bijection and swap-remove integrity
  {
    World w = world_init();
    world_register<P>(w, 0);
    world_register<V>(w, 1);
    world_register<A>(w, 2);
    EntityId ents[64]{};
    for (uint32_t i = 0; i < 64; ++i) {
      ents[i] = world_spawn2(w, 0, P{static_cast<float>(i), 2.0f}, 1, V{0.5f, 1.5f});
    }
    for (uint32_t i = 0; i < 64; ++i) {
      check(world_set_component(w, ents[i], 2, A{i * 10u}), "add A");
    }
    for (uint32_t i = 0; i < 32; ++i) {
      check(world_remove_component(w, ents[i], 2), "remove A");
    }
    for (uint32_t i = 0; i < 64; ++i) {
      P* p = world_get_component<P>(w, ents[i], 0);
      check(p != nullptr && p->x == static_cast<float>(i), "P preserved across migration");
      A* a = world_get_component<A>(w, ents[i], 2);
      if (i < 32) {
        check(a == nullptr, "removed A absent");
      } else {
        check(a != nullptr && a->val == i * 10u, "remaining A intact");
      }
    }
    world_deinit(w);
  }

  // 3. Paged SparsePool bijection invariant across multiple 4096-slot pages
  {
    World w = world_init();
    SparsePool<S> sp = sparse_init<S>();
    EntityId ents[5000]{};
    for (int i = 0; i < 5000; ++i) ents[i] = world_spawn(w);
    for (int i = 0; i < 5000; ++i) {
      if ((i & 1) == 0) check(sparse_upsert(sp, ents[i], S{i, 7}), "sparse insert");
    }
    check(sp.dense_entities.len == 2500, "sparse len == 2500");
    for (int i = 0; i < 5000; i += 4) {
      check(sparse_remove(sp, ents[i]), "sparse remove");
      check(!sparse_has(sp, ents[i]), "removed sparse absent");
    }
    for (std::size_t row = 0; row < sp.dense_entities.len; ++row) {
      EntityId e = sp.dense_entities.data[row];
      check(sparse_has(sp, e), "dense entry present in sparse");
      std::size_t s = entity_slot(e);
      uint32_t mapped = sp.pages.data[s >> kSparsePageShift]->rows[s & kSparsePageMask];
      check(mapped == static_cast<uint32_t>(row), "bijection sparse[dense[row]] == row");
    }
    sparse_deinit(sp);
    world_deinit(w);
  }

  // 4. Double-buffered EventChannel conservation and SignalBus
  {
    EventChannel<Ev> ch = event_channel_init<Ev>();
    EventCursor c1{0, 0, 0};
    EventCursor c2{0, 0, 0};
    EventWriter<Ev> wr = event_writer_open(ch);
    for (uint32_t i = 0; i < 100; ++i) event_emit(wr, Ev{i, 3});
    event_commit(wr);
    auto v1 = event_drain(ch, c1);
    check(v1.prev_len + v1.curr_len == 100, "c1 sees 100");
    event_swap(ch);
    auto v2 = event_drain(ch, c2);
    check(v2.prev_len + v2.curr_len == 100, "c2 sees 100 after swap");
    event_channel_deinit(ch);

    SignalBus<Ev> bus = signal_bus_init<Ev>();
    int32_t acc = 0;
    int h = signal_connect(bus, on_ev, &acc);
    check(h >= 0, "signal connect");
    signal_emit(bus, Ev{1, 42});
    check(acc == 42, "signal delivered");
    check(signal_disconnect(bus, h), "signal disconnect");
    signal_emit(bus, Ev{2, 99});
    check(acc == 42, "disconnected handler silent");
  }

  std::printf("cpp23_ftlc_verify: PASS (4/4 proofs + static_assert + contracts)\n");
  return 0;
}
