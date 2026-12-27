#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#include "flecs.h"

typedef struct { float x, y, z, pad; } Pos;
typedef struct { float vx, vy, vz, pad; } Vel;
typedef struct { int32_t hp, maxHp; } Health;
typedef struct { uint32_t val; } Armor;
typedef struct { int32_t code, ticks; } Status;
typedef struct { uint8_t d; } Tag0;
typedef struct { uint8_t d; } Tag1;
typedef struct { uint8_t d; } Tag2;
typedef struct { uint8_t d; } Tag3;
typedef struct { uint32_t src; int32_t amount; } DamageEvent;

#define REPS 5

static int64_t now_ns(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (int64_t)ts.tv_sec * 1000000000LL + (int64_t)ts.tv_nsec;
}

typedef struct { int64_t ns; int64_t chk; } Res;

static Res bench_spawn_batch(void) {
  int64_t best = INT64_MAX, chk = 0;
  for (int r = 0; r < REPS; ++r) {
    int64_t t0 = now_ns();
    ecs_world_t *w = ecs_init();
    ECS_COMPONENT(w, Pos);
    ECS_COMPONENT(w, Vel);
    ecs_id_t ids[2] = { ecs_id(Pos), ecs_id(Vel) };
    ecs_bulk_desc_t desc = { .count = 100000 };
    desc.ids[0] = ids[0];
    desc.ids[1] = ids[1];
    ecs_bulk_init(w, &desc);
    ecs_query_t *q = ecs_query(w, { .terms = { { .id = ecs_id(Pos) }, { .id = ecs_id(Vel) } } });
    ecs_iter_t it = ecs_query_iter(w, q);
    while (ecs_query_next(&it)) {
      Pos *p = ecs_field(&it, Pos, 0);
      Vel *v = ecs_field(&it, Vel, 1);
      for (int i = 0; i < it.count; ++i) {
        p[i] = (Pos){1.0f, 2.0f, 3.0f, 0.0f};
        v[i] = (Vel){0.25f, 0.5f, 0.75f, 0.0f};
      }
    }
    int64_t dt = now_ns() - t0;
    if (dt < best) best = dt;
    chk = 100000;
    ecs_query_fini(q);
    ecs_fini(w);
  }
  return (Res){best, chk};
}

static Res bench_iter2(void) {
  int64_t best = INT64_MAX, chk = 0;
  for (int r = 0; r < REPS; ++r) {
    ecs_world_t *w = ecs_init();
    ECS_COMPONENT(w, Pos);
    ECS_COMPONENT(w, Vel);
    ecs_bulk_desc_t desc = { .count = 100000 };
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
    int64_t t0 = now_ns();
    for (int tick = 0; tick < 50; ++tick) {
      ecs_iter_t it = ecs_query_iter(w, q);
      while (ecs_query_next(&it)) {
        Pos *p = ecs_field(&it, Pos, 0);
        const Vel *v = ecs_field(&it, Vel, 1);
        for (int i = 0; i < it.count; ++i) {
          p[i].x += v[i].vx;
          p[i].y += v[i].vy;
          p[i].z += v[i].vz;
        }
      }
    }
    int64_t dt = now_ns() - t0;
    if (dt < best) best = dt;
    double sum = 0.0;
    ecs_iter_t it2 = ecs_query_iter(w, q);
    while (ecs_query_next(&it2)) {
      const Pos *p = ecs_field(&it2, Pos, 0);
      for (int i = 0; i < it2.count; ++i) sum += (double)p[i].x + (double)p[i].y + (double)p[i].z;
    }
    chk = (int64_t)(sum * 4.0);
    ecs_query_fini(q);
    ecs_fini(w);
  }
  return (Res){best, chk};
}

static Res bench_iter3(void) {
  int64_t best = INT64_MAX, chk = 0;
  for (int r = 0; r < REPS; ++r) {
    ecs_world_t *w = ecs_init();
    ECS_COMPONENT(w, Pos);
    ECS_COMPONENT(w, Vel);
    ECS_COMPONENT(w, Health);
    ecs_bulk_desc_t desc = { .count = 100000 };
    desc.ids[0] = ecs_id(Pos);
    desc.ids[1] = ecs_id(Vel);
    desc.ids[2] = ecs_id(Health);
    ecs_bulk_init(w, &desc);
    ecs_query_t *q = ecs_query(w, { .terms = {
      { .id = ecs_id(Pos) }, { .id = ecs_id(Vel) }, { .id = ecs_id(Health) }
    } });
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
    int64_t t0 = now_ns();
    for (int tick = 0; tick < 50; ++tick) {
      ecs_iter_t it = ecs_query_iter(w, q);
      while (ecs_query_next(&it)) {
        Pos *p = ecs_field(&it, Pos, 0);
        const Vel *v = ecs_field(&it, Vel, 1);
        Health *h = ecs_field(&it, Health, 2);
        for (int i = 0; i < it.count; ++i) {
          p[i].x += v[i].vx;
          p[i].y += v[i].vy;
          p[i].z += v[i].vz;
          h[i].hp += 1;
        }
      }
    }
    int64_t dt = now_ns() - t0;
    if (dt < best) best = dt;
    int64_t sumHp = 0;
    ecs_iter_t it2 = ecs_query_iter(w, q);
    while (ecs_query_next(&it2)) {
      const Health *h = ecs_field(&it2, Health, 2);
      for (int i = 0; i < it2.count; ++i) sumHp += h[i].hp;
    }
    chk = sumHp;
    ecs_query_fini(q);
    ecs_fini(w);
  }
  return (Res){best, chk};
}

static Res bench_iter_frag16(void) {
  int64_t best = INT64_MAX, chk = 0;
  for (int r = 0; r < REPS; ++r) {
    ecs_world_t *w = ecs_init();
    ECS_COMPONENT(w, Pos);
    ECS_COMPONENT(w, Vel);
    ECS_COMPONENT(w, Tag0);
    ECS_COMPONENT(w, Tag1);
    ECS_COMPONENT(w, Tag2);
    ECS_COMPONENT(w, Tag3);
    for (int combo = 0; combo < 16; ++combo) {
      for (int k = 0; k < 6250; ++k) {
        ecs_entity_t e = ecs_new(w);
        ecs_set(w, e, Pos, {1.0f, 2.0f, 3.0f, 0.0f});
        ecs_set(w, e, Vel, {0.25f, 0.5f, 0.75f, 0.0f});
        if (combo & 1) ecs_set(w, e, Tag0, {1});
        if (combo & 2) ecs_set(w, e, Tag1, {1});
        if (combo & 4) ecs_set(w, e, Tag2, {1});
        if (combo & 8) ecs_set(w, e, Tag3, {1});
      }
    }
    ecs_query_t *q = ecs_query(w, { .terms = { { .id = ecs_id(Pos) }, { .id = ecs_id(Vel) } } });
    int64_t t0 = now_ns();
    for (int tick = 0; tick < 50; ++tick) {
      ecs_iter_t it = ecs_query_iter(w, q);
      while (ecs_query_next(&it)) {
        Pos *p = ecs_field(&it, Pos, 0);
        const Vel *v = ecs_field(&it, Vel, 1);
        for (int i = 0; i < it.count; ++i) {
          p[i].x += v[i].vx;
          p[i].y += v[i].vy;
          p[i].z += v[i].vz;
        }
      }
    }
    int64_t dt = now_ns() - t0;
    if (dt < best) best = dt;
    double sum = 0.0;
    ecs_iter_t it2 = ecs_query_iter(w, q);
    while (ecs_query_next(&it2)) {
      const Pos *p = ecs_field(&it2, Pos, 0);
      for (int i = 0; i < it2.count; ++i) sum += (double)p[i].x + (double)p[i].y + (double)p[i].z;
    }
    chk = (int64_t)(sum * 4.0);
    ecs_query_fini(q);
    ecs_fini(w);
  }
  return (Res){best, chk};
}

static Res bench_sparse_churn(void) {
  int64_t best = INT64_MAX, chk = 0;
  for (int r = 0; r < REPS; ++r) {
    ecs_world_t *w = ecs_init();
    ECS_COMPONENT(w, Status);
    ecs_add_id(w, ecs_id(Status), EcsSparse);
    ecs_entity_t *ents = (ecs_entity_t *)malloc(sizeof(ecs_entity_t) * 50000);
    for (int i = 0; i < 50000; ++i) ents[i] = ecs_new(w);
    int64_t t0 = now_ns();
    for (int i = 0; i < 50000; ++i) {
      ecs_set(w, ents[i], Status, {i & 7, 10});
    }
    int64_t acc = 0;
    for (int i = 0; i < 50000; ++i) {
      const Status *s = ecs_get(w, ents[i], Status);
      if (s) acc += s->ticks;
    }
    for (int i = 0; i < 50000; ++i) {
      ecs_remove(w, ents[i], Status);
    }
    int64_t dt = now_ns() - t0;
    if (dt < best) best = dt;
    chk = acc;
    free(ents);
    ecs_fini(w);
  }
  return (Res){best, chk};
}

static Res bench_table_add_remove(void) {
  int64_t best = INT64_MAX, chk = 0;
  for (int r = 0; r < REPS; ++r) {
    ecs_world_t *w = ecs_init();
    ECS_COMPONENT(w, Pos);
    ECS_COMPONENT(w, Vel);
    ECS_COMPONENT(w, Armor);
    ecs_entity_t *ents = (ecs_entity_t *)malloc(sizeof(ecs_entity_t) * 20000);
    for (int i = 0; i < 20000; ++i) {
      ecs_entity_t e = ecs_new(w);
      ecs_set(w, e, Pos, {1.0f, 2.0f, 3.0f, 0.0f});
      ecs_set(w, e, Vel, {0.25f, 0.5f, 0.75f, 0.0f});
      ents[i] = e;
    }
    int64_t t0 = now_ns();
    for (int i = 0; i < 20000; ++i) {
      ecs_set(w, ents[i], Armor, {(uint32_t)i});
    }
    for (int i = 0; i < 20000; ++i) {
      ecs_remove(w, ents[i], Armor);
    }
    int64_t dt = now_ns() - t0;
    if (dt < best) best = dt;
    chk = 20000;
    free(ents);
    ecs_fini(w);
  }
  return (Res){best, chk};
}

static int64_t g_event_sum = 0;
static void on_damage(ecs_iter_t *it) {
  const DamageEvent *ev = (const DamageEvent *)it->param;
  if (ev) g_event_sum += ev->amount;
}

static Res bench_events(void) {
  int64_t best = INT64_MAX, chk = 0;
  for (int r = 0; r < REPS; ++r) {
    ecs_world_t *w = ecs_init();
    ECS_COMPONENT(w, Pos);
    ECS_COMPONENT(w, DamageEvent);
    ecs_entity_t target = ecs_new(w);
    ecs_set(w, target, Pos, {0, 0, 0, 0});
    ecs_observer(w, {
      .query.terms = { { ecs_id(Pos) } },
      .events = { ecs_id(DamageEvent) },
      .callback = on_damage
    });
    g_event_sum = 0;
    ecs_id_t ids[1] = { ecs_id(Pos) };
    ecs_type_t type = { .array = ids, .count = 1 };
    int64_t t0 = now_ns();
    for (int frame = 0; frame < 10; ++frame) {
      for (int i = 0; i < 100000; ++i) {
        DamageEvent ev = { (uint32_t)i, (i & 15) + 1 };
        ecs_emit(w, &(ecs_event_desc_t){
          .event = ecs_id(DamageEvent),
          .ids = &type,
          .entity = target,
          .param = &ev
        });
      }
    }
    int64_t dt = now_ns() - t0;
    if (dt < best) best = dt;
    chk = g_event_sum;
    ecs_fini(w);
  }
  return (Res){best, chk};
}

static void emit(const char *name, Res r) {
  printf("%s,%lld,%lld\n", name, (long long)r.ns, (long long)r.chk);
}

int main(void) {
  emit("spawn_batch_100k", bench_spawn_batch());
  emit("iter2_100k_x50", bench_iter2());
  emit("iter3_100k_x50", bench_iter3());
  emit("iter_frag16_100k_x50", bench_iter_frag16());
  emit("churn_sparse_50k", bench_sparse_churn());
  emit("add_remove_table_20k", bench_table_add_remove());
  emit("events_100k_x10", bench_events());
  return 0;
}
