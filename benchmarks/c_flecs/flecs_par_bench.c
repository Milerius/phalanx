// Multi-threaded Flecs v4.0.4 benchmark using native `ecs_set_threads` and
// `multi_threaded = true` systems with `ecs_progress`.
// Prints CSV: `bench_name,best_ns,checksum`.

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#include <unistd.h>
#include "flecs.h"

typedef struct { float x, y, z, pad; } Pos;
typedef struct { float vx, vy, vz, pad; } Vel;
typedef struct { int32_t hp, maxHp; } Health;
typedef struct { uint8_t d; } Tag0;
typedef struct { uint8_t d; } Tag1;
typedef struct { uint8_t d; } Tag2;
typedef struct { uint8_t d; } Tag3;

#define REPS 5

static int64_t now_ns(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (int64_t)ts.tv_sec * 1000000000LL + (int64_t)ts.tv_nsec;
}

typedef struct { int64_t ns; int64_t chk; } Res;

static void sys_iter2(ecs_iter_t *it) {
  Pos *p = ecs_field(it, Pos, 0);
  const Vel *v = ecs_field(it, Vel, 1);
  for (int i = 0; i < it->count; ++i) {
    p[i].x += v[i].vx;
    p[i].y += v[i].vy;
    p[i].z += v[i].vz;
  }
}

static void sys_compute64(ecs_iter_t *it) {
  Pos *p = ecs_field(it, Pos, 0);
  const Vel *v = ecs_field(it, Vel, 1);
  Health *h = ecs_field(it, Health, 2);
  for (int i = 0; i < it->count; ++i) {
    p[i].x += v[i].vx;
    p[i].y += v[i].vy;
    p[i].z += v[i].vz;
    uint32_t s = (uint32_t)h[i].hp;
    for (int k = 0; k < 64; ++k) {
      s = (s * 1664525u + 1013904223u) ^ (s >> 13);
    }
    h[i].hp = (int32_t)(s & 0x00FFFFFFu);
  }
}

static void sys_compute16(ecs_iter_t *it) {
  Pos *p = ecs_field(it, Pos, 0);
  const Vel *v = ecs_field(it, Vel, 1);
  Health *h = ecs_field(it, Health, 2);
  for (int i = 0; i < it->count; ++i) {
    p[i].x += v[i].vx;
    p[i].y += v[i].vy;
    p[i].z += v[i].vz;
    uint32_t s = (uint32_t)h[i].hp;
    for (int k = 0; k < 16; ++k) {
      s = (s * 1664525u + 1013904223u) ^ (s >> 13);
    }
    h[i].hp = (int32_t)(s & 0x00FFFFFFu);
  }
}

static Res bench_par_iter2(int nt) {
  int64_t best = INT64_MAX, chk = 0;
  for (int r = 0; r < REPS; ++r) {
    ecs_world_t *w = ecs_init();
    ecs_set_threads(w, nt);
    ECS_COMPONENT(w, Pos);
    ECS_COMPONENT(w, Vel);
    ecs_bulk_desc_t desc = { .count = 1000000 };
    desc.ids[0] = ecs_id(Pos);
    desc.ids[1] = ecs_id(Vel);
    ecs_bulk_init(w, &desc);
    ecs_query_t *q = ecs_query(w, { .terms = { { .id = ecs_id(Pos) }, { .id = ecs_id(Vel) } } });
    ecs_iter_t it0 = ecs_query_iter(w, q);
    while (ecs_query_next(&it0)) {
      Pos *p = ecs_field(&it0, Pos, 0);
      Vel *v = ecs_field(&it0, Vel, 1);
      for (int i = 0; i < it0.count; ++i) {
        p[i] = (Pos){1.0f, 2.0f, 3.0f, 0.0f};
        v[i] = (Vel){0.25f, 0.5f, 0.75f, 0.0f};
      }
    }
    ecs_system_desc_t sdesc = {0};
    sdesc.entity = ecs_entity(w, { .add = ecs_ids(ecs_dependson(EcsOnUpdate)) });
    sdesc.query.terms[0].id = ecs_id(Pos);
    sdesc.query.terms[1].id = ecs_id(Vel);
    sdesc.callback = sys_iter2;
    sdesc.multi_threaded = true;
    ecs_system_init(w, &sdesc);

    int64_t t0 = now_ns();
    for (int tick = 0; tick < 20; ++tick) {
      ecs_progress(w, 0.0f);
    }
    int64_t dt = now_ns() - t0;
    if (dt < best) best = dt;

    double sum = 0.0;
    ecs_iter_t it1 = ecs_query_iter(w, q);
    while (ecs_query_next(&it1)) {
      const Pos *p = ecs_field(&it1, Pos, 0);
      for (int i = 0; i < it1.count; ++i) sum += (double)p[i].x + (double)p[i].y + (double)p[i].z;
    }
    chk = (int64_t)(sum * 4.0);
    ecs_query_fini(q);
    ecs_fini(w);
  }
  return (Res){best, chk};
}

static Res bench_par_compute(int nt) {
  int64_t best = INT64_MAX, chk = 0;
  for (int r = 0; r < REPS; ++r) {
    ecs_world_t *w = ecs_init();
    ecs_set_threads(w, nt);
    ECS_COMPONENT(w, Pos);
    ECS_COMPONENT(w, Vel);
    ECS_COMPONENT(w, Health);
    ecs_bulk_desc_t desc = { .count = 200000 };
    desc.ids[0] = ecs_id(Pos);
    desc.ids[1] = ecs_id(Vel);
    desc.ids[2] = ecs_id(Health);
    ecs_bulk_init(w, &desc);
    ecs_query_t *q = ecs_query(w, { .terms = { { .id = ecs_id(Pos) }, { .id = ecs_id(Vel) }, { .id = ecs_id(Health) } } });
    ecs_iter_t it0 = ecs_query_iter(w, q);
    while (ecs_query_next(&it0)) {
      Pos *p = ecs_field(&it0, Pos, 0);
      Vel *v = ecs_field(&it0, Vel, 1);
      Health *h = ecs_field(&it0, Health, 2);
      for (int i = 0; i < it0.count; ++i) {
        p[i] = (Pos){1.0f, 2.0f, 3.0f, 0.0f};
        v[i] = (Vel){0.25f, 0.5f, 0.75f, 0.0f};
        h[i] = (Health){100, 100};
      }
    }
    ecs_system_desc_t sdesc = {0};
    sdesc.entity = ecs_entity(w, { .add = ecs_ids(ecs_dependson(EcsOnUpdate)) });
    sdesc.query.terms[0].id = ecs_id(Pos);
    sdesc.query.terms[1].id = ecs_id(Vel);
    sdesc.query.terms[2].id = ecs_id(Health);
    sdesc.callback = sys_compute64;
    sdesc.multi_threaded = true;
    ecs_system_init(w, &sdesc);

    int64_t t0 = now_ns();
    for (int tick = 0; tick < 20; ++tick) {
      ecs_progress(w, 0.0f);
    }
    int64_t dt = now_ns() - t0;
    if (dt < best) best = dt;

    int64_t sum_hp = 0;
    double sum_pos = 0.0;
    ecs_iter_t it1 = ecs_query_iter(w, q);
    while (ecs_query_next(&it1)) {
      const Pos *p = ecs_field(&it1, Pos, 0);
      const Health *h = ecs_field(&it1, Health, 2);
      for (int i = 0; i < it1.count; ++i) {
        sum_hp += h[i].hp;
        sum_pos += (double)p[i].x + (double)p[i].y + (double)p[i].z;
      }
    }
    chk = sum_hp + (int64_t)(sum_pos * 4.0);
    ecs_query_fini(q);
    ecs_fini(w);
  }
  return (Res){best, chk};
}

static Res bench_par_frag16(int nt) {
  int64_t best = INT64_MAX, chk = 0;
  for (int r = 0; r < REPS; ++r) {
    ecs_world_t *w = ecs_init();
    ecs_set_threads(w, nt);
    ECS_COMPONENT(w, Pos);
    ECS_COMPONENT(w, Vel);
    ECS_COMPONENT(w, Health);
    ECS_COMPONENT(w, Tag0);
    ECS_COMPONENT(w, Tag1);
    ECS_COMPONENT(w, Tag2);
    ECS_COMPONENT(w, Tag3);
    for (int combo = 0; combo < 16; ++combo) {
      ecs_bulk_desc_t desc = { .count = 31250 };
      int n = 0;
      desc.ids[n++] = ecs_id(Pos);
      desc.ids[n++] = ecs_id(Vel);
      desc.ids[n++] = ecs_id(Health);
      if (combo & 1) desc.ids[n++] = ecs_id(Tag0);
      if (combo & 2) desc.ids[n++] = ecs_id(Tag1);
      if (combo & 4) desc.ids[n++] = ecs_id(Tag2);
      if (combo & 8) desc.ids[n++] = ecs_id(Tag3);
      ecs_bulk_init(w, &desc);
    }
    ecs_query_t *q = ecs_query(w, { .terms = { { .id = ecs_id(Pos) }, { .id = ecs_id(Vel) }, { .id = ecs_id(Health) } } });
    ecs_iter_t it0 = ecs_query_iter(w, q);
    while (ecs_query_next(&it0)) {
      Pos *p = ecs_field(&it0, Pos, 0);
      Vel *v = ecs_field(&it0, Vel, 1);
      Health *h = ecs_field(&it0, Health, 2);
      for (int i = 0; i < it0.count; ++i) {
        p[i] = (Pos){1.0f, 2.0f, 3.0f, 0.0f};
        v[i] = (Vel){0.25f, 0.5f, 0.75f, 0.0f};
        h[i] = (Health){100, 100};
      }
    }
    ecs_system_desc_t sdesc = {0};
    sdesc.entity = ecs_entity(w, { .add = ecs_ids(ecs_dependson(EcsOnUpdate)) });
    sdesc.query.terms[0].id = ecs_id(Pos);
    sdesc.query.terms[1].id = ecs_id(Vel);
    sdesc.query.terms[2].id = ecs_id(Health);
    sdesc.callback = sys_compute16;
    sdesc.multi_threaded = true;
    ecs_system_init(w, &sdesc);

    int64_t t0 = now_ns();
    for (int tick = 0; tick < 20; ++tick) {
      ecs_progress(w, 0.0f);
    }
    int64_t dt = now_ns() - t0;
    if (dt < best) best = dt;

    int64_t sum_hp = 0;
    double sum_pos = 0.0;
    ecs_iter_t it1 = ecs_query_iter(w, q);
    while (ecs_query_next(&it1)) {
      const Pos *p = ecs_field(&it1, Pos, 0);
      const Health *h = ecs_field(&it1, Health, 2);
      for (int i = 0; i < it1.count; ++i) {
        sum_hp += h[i].hp;
        sum_pos += (double)p[i].x + (double)p[i].y + (double)p[i].z;
      }
    }
    chk = sum_hp + (int64_t)(sum_pos * 4.0);
    ecs_query_fini(q);
    ecs_fini(w);
  }
  return (Res){best, chk};
}

static void emit(const char *name, Res r) {
  printf("%s,%lld,%lld\n", name, (long long)r.ns, (long long)r.chk);
}

int main(void) {
  long ncpu = sysconf(_SC_NPROCESSORS_ONLN);
  int nt = (ncpu > 0 && ncpu <= 32) ? (int)ncpu : 8;
  emit("par_iter2_1m_x20", bench_par_iter2(nt));
  emit("par_compute_200k_x20", bench_par_compute(nt));
  emit("par_frag16_500k_x20", bench_par_frag16(nt));
  return 0;
}
