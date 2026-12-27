// Phalanx 1:1 Dual-Storage Hybrid ECS in Pure Data-Oriented C++23 (ZERO OOP).
//
// Strictly non-OOP design:
//   - Zero classes, zero member functions, zero constructors/destructors,
//     zero inheritance, zero virtual dispatch, zero RTTI/exceptions.
//   - Pure POD structs + constexpr/inline free functions + templates.
//   - Compiles cleanly under both FTLC (-std=c++23 / -std=c++26 contracts)
//     and Clang++ (-std=c++23 -O3 -mcpu=native).
//
// Formal / static verification:
//   - `static_assert` compile-time proofs of 16B layout, generation monotonicity,
//     and 256-bit ComponentMask set algebra.
//   - C++26 `pre(...)`, `post(...)`, and `contract_assert(...)` checked under
//     `ftlc -std=c++26 -fsanitize=undefined` and `ftlc --diff-opt`.

#pragma once

#include <bit>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <cstddef>

#if defined(PHALANX_USE_CONTRACTS) && (__cplusplus >= 202400L)
#define PX_PRE(...) pre(__VA_ARGS__)
#define PX_POST(...) post(__VA_ARGS__)
#define PX_CONTRACT_ASSERT(...) contract_assert(__VA_ARGS__)
#else
#define PX_PRE(...)
#define PX_POST(...)
#define PX_CONTRACT_ASSERT(...) ((void)0)
#endif

#if defined(__GNUC__) || defined(__clang__)
#define PX_RESTRICT __restrict__
#define PX_ASSUME_ALIGNED64(p) static_cast<decltype(p)>(__builtin_assume_aligned((p), 64))
#define PX_UNLIKELY(x) __builtin_expect(!!(x), 0)
#define PX_NOINLINE __attribute__((noinline))
#define PX_INLINE inline __attribute__((always_inline))
#else
#define PX_RESTRICT
#define PX_ASSUME_ALIGNED64(p) (p)
#define PX_UNLIKELY(x) (x)
#define PX_NOINLINE
#define PX_INLINE inline
#endif

namespace phalanx {

inline constexpr std::size_t kCacheLineBytes = 64;
inline constexpr std::size_t kMaxComponents = 256;
inline constexpr uint32_t kInvalidSlot = 0xFFFF'FFFFu;
inline constexpr uint32_t kInvalidTable = 0xFFFF'FFFFu;
inline constexpr int16_t kNoColumn = -1;
inline constexpr int32_t kNoEdge = -1;
inline constexpr std::size_t kMaxInlineMoveCols = 16;
inline constexpr std::size_t kMaxQueryCols = 4;
inline constexpr std::size_t kMaxSignalListeners = 32;
inline constexpr uint32_t kSparsePageShift = 12;
inline constexpr std::size_t kSparsePageSize = std::size_t{1} << kSparsePageShift;
inline constexpr std::size_t kSparsePageMask = kSparsePageSize - 1;
inline constexpr uint32_t kEmptyDenseRow = 0xFFFF'FFFFu;
inline constexpr int32_t kHashEmpty = -1;
inline constexpr std::size_t kInitialHashCap = 64;

using ComponentId = uint8_t;
using EntityId = uint64_t;
inline constexpr EntityId kNullEntity = 0;

// ---------------------------------------------------------------------------
// 64-byte aligned raw memory helpers
// ---------------------------------------------------------------------------

PX_INLINE void* alloc_aligned64(std::size_t bytes) {
  std::size_t n = bytes == 0 ? kCacheLineBytes : bytes;
  std::size_t rounded = (n + kCacheLineBytes - 1) & ~(kCacheLineBytes - 1);
  void* raw = nullptr;
  if (::posix_memalign(&raw, kCacheLineBytes, rounded) != 0 || raw == nullptr) {
    std::abort();
  }
  return raw;
}

PX_INLINE constexpr std::size_t next_cap(std::size_t cur, const std::size_t needed)
    PX_POST(r: r >= needed) {
  if (needed == 0) return 0;
  std::size_t cap = cur < 64 ? 64 : cur;
  while (cap < needed) cap <<= 1;
  return cap;
}

template <typename T>
struct AlignedBuf {
  T* data;
  std::size_t len;
  std::size_t cap;
};

template <typename T>
PX_INLINE AlignedBuf<T> buf_init() {
  return AlignedBuf<T>{nullptr, 0, 0};
}

template <typename T>
PX_INLINE void buf_deinit(AlignedBuf<T>& b) {
  if (b.data != nullptr) std::free(b.data);
  b.data = nullptr;
  b.len = 0;
  b.cap = 0;
}

template <typename T>
PX_NOINLINE void buf_reserve(AlignedBuf<T>& b, std::size_t needed) {
  if (needed <= b.cap) return;
  std::size_t new_cap = next_cap(b.cap, needed);
  T* dst = static_cast<T*>(alloc_aligned64(new_cap * sizeof(T)));
  if (b.data != nullptr) {
    if (b.len > 0) std::memcpy(dst, b.data, b.len * sizeof(T));
    std::free(b.data);
  }
  b.data = dst;
  b.cap = new_cap;
}

template <typename T>
PX_INLINE void buf_push(AlignedBuf<T>& b, T val) {
  std::size_t n = b.len;
  if (PX_UNLIKELY(n >= b.cap)) buf_reserve(b, n + 1);
  b.data[n] = val;
  b.len = n + 1;
}

struct AlignedRawBuf {
  uint8_t* data;
  std::size_t elem_size;
  std::size_t cap;
};

PX_INLINE AlignedRawBuf raw_buf_init(std::size_t elem_size) {
  return AlignedRawBuf{nullptr, elem_size, 0};
}

PX_INLINE void raw_buf_deinit(AlignedRawBuf& b) {
  if (b.data != nullptr) std::free(b.data);
  b.data = nullptr;
  b.cap = 0;
}

PX_NOINLINE void raw_buf_reserve(AlignedRawBuf& b, std::size_t needed, std::size_t cur_len) {
  if (needed <= b.cap || b.elem_size == 0) {
    if (needed > b.cap) b.cap = needed;
    return;
  }
  std::size_t new_cap = next_cap(b.cap, needed);
  uint8_t* dst = static_cast<uint8_t*>(alloc_aligned64(new_cap * b.elem_size));
  if (b.data != nullptr) {
    if (cur_len > 0) std::memcpy(dst, b.data, cur_len * b.elem_size);
    std::free(b.data);
  }
  b.data = dst;
  b.cap = new_cap;
}

// ---------------------------------------------------------------------------
// 256-bit ComponentMask (POD + pure constexpr free functions)
// ---------------------------------------------------------------------------

struct ComponentMask {
  uint64_t words[4];
};

PX_INLINE constexpr ComponentMask mask_empty() {
  return ComponentMask{{0, 0, 0, 0}};
}

PX_INLINE constexpr ComponentMask mask_with_bit(ComponentMask m, ComponentId cid) {
  m.words[cid >> 6] |= (uint64_t{1} << (cid & 63u));
  return m;
}

PX_INLINE constexpr ComponentMask mask_without_bit(ComponentMask m, ComponentId cid) {
  m.words[cid >> 6] &= ~(uint64_t{1} << (cid & 63u));
  return m;
}

PX_INLINE constexpr ComponentMask mask_single(ComponentId cid) {
  return mask_with_bit(mask_empty(), cid);
}

PX_INLINE constexpr bool mask_has_bit(ComponentMask m, ComponentId cid) {
  return (m.words[cid >> 6] & (uint64_t{1} << (cid & 63u))) != 0;
}

PX_INLINE constexpr bool mask_eq(ComponentMask a, ComponentMask b) {
  return a.words[0] == b.words[0] && a.words[1] == b.words[1] &&
         a.words[2] == b.words[2] && a.words[3] == b.words[3];
}

PX_INLINE constexpr bool mask_contains_all(ComponentMask m, ComponentMask req) {
  return ((m.words[0] & req.words[0]) == req.words[0]) &&
         ((m.words[1] & req.words[1]) == req.words[1]) &&
         ((m.words[2] & req.words[2]) == req.words[2]) &&
         ((m.words[3] & req.words[3]) == req.words[3]);
}

PX_INLINE constexpr bool mask_contains_none(ComponentMask m, ComponentMask excl) {
  return ((m.words[0] & excl.words[0]) | (m.words[1] & excl.words[1]) |
          (m.words[2] & excl.words[2]) | (m.words[3] & excl.words[3])) == 0;
}

PX_INLINE constexpr uint32_t mask_popcount(ComponentMask m) {
  return static_cast<uint32_t>(
      std::popcount(m.words[0]) + std::popcount(m.words[1]) +
      std::popcount(m.words[2]) + std::popcount(m.words[3]));
}

PX_INLINE constexpr uint64_t mask_hash(ComponentMask m) {
  uint64_t h = 0x9E37'79B9'7F4A'7C15ULL;
  for (int i = 0; i < 4; ++i) {
    uint64_t x = m.words[i] + 0x9E37'79B9'7F4A'7C15ULL;
    x = (x ^ (x >> 30)) * 0xBF58'476D'1CE4'E5B9ULL;
    x = (x ^ (x >> 27)) * 0x94D0'49BB'1331'11EBULL;
    x = x ^ (x >> 31);
    h = (h ^ x) * 0x1000'0000'01B3ULL;
  }
  return h;
}

// ---------------------------------------------------------------------------
// Generational EntityId & 16-byte EntityRecord + EntityDir
// ---------------------------------------------------------------------------

PX_INLINE constexpr EntityId make_entity(const uint32_t slot, const uint32_t gen)
    PX_PRE(gen != 0u) PX_POST(r: r != kNullEntity && (r >> 32) == gen) {
  return (static_cast<uint64_t>(gen) << 32) | static_cast<uint64_t>(slot);
}

PX_INLINE constexpr uint32_t entity_slot(EntityId e) {
  return static_cast<uint32_t>(e & 0xFFFF'FFFFULL);
}

PX_INLINE constexpr uint32_t entity_gen(EntityId e) {
  return static_cast<uint32_t>(e >> 32);
}

PX_INLINE constexpr uint32_t next_generation(const uint32_t g)
    PX_POST(r: r != 0u && (g == 0u || r != g)) {
  uint32_t bumped = g + 1u;
  return bumped == 0u ? 1u : bumped;
}

struct EntityRecord {
  uint32_t table_id;
  uint32_t row;
  uint32_t gen;
  uint32_t next_free;
};

struct EntityDir {
  AlignedBuf<EntityRecord> records;
  uint32_t free_head;
  std::size_t free_count;
  std::size_t alive_count;
};

PX_INLINE EntityDir entity_dir_init() {
  return EntityDir{buf_init<EntityRecord>(), kInvalidSlot, 0, 0};
}

PX_INLINE void entity_dir_deinit(EntityDir& d) {
  buf_deinit(d.records);
}

PX_INLINE bool entity_is_alive(const EntityDir& d, EntityId e) {
  uint32_t g = entity_gen(e);
  if (g == 0u) return false;
  uint32_t s = entity_slot(e);
  if (s >= d.records.len) return false;
  const EntityRecord& rec = d.records.data[s];
  return rec.gen == g && rec.table_id != kInvalidTable;
}

PX_INLINE EntityId entity_alloc(EntityDir& d, uint32_t table_id, uint32_t row) {
  if (d.free_head != kInvalidSlot) {
    uint32_t s = d.free_head;
    EntityRecord old_rec = d.records.data[s];
    d.records.data[s] = EntityRecord{table_id, row, old_rec.gen, kInvalidSlot};
    d.free_head = old_rec.next_free;
    d.free_count -= 1;
    d.alive_count += 1;
    return make_entity(s, old_rec.gen);
  }
  uint32_t s = static_cast<uint32_t>(d.records.len);
  buf_push(d.records, EntityRecord{table_id, row, 1u, kInvalidSlot});
  d.alive_count += 1;
  return make_entity(s, 1u);
}

PX_INLINE void entity_reserve_fresh_slots(
    EntityDir& d, std::size_t count, uint32_t table_id, uint32_t start_row, EntityId* out_ids) {
  std::size_t written = 0;
  while (written < count && d.free_head != kInvalidSlot) {
    uint32_t s = d.free_head;
    EntityRecord old_rec = d.records.data[s];
    d.records.data[s] = EntityRecord{
        table_id, start_row + static_cast<uint32_t>(written), old_rec.gen, kInvalidSlot};
    d.free_head = old_rec.next_free;
    d.free_count -= 1;
    out_ids[written] = make_entity(s, old_rec.gen);
    written += 1;
  }
  std::size_t rem = count - written;
  if (rem > 0) {
    std::size_t base = d.records.len;
    std::size_t new_len = base + rem;
    buf_reserve(d.records, new_len);
    EntityRecord* recs = d.records.data;
    for (std::size_t k = 0; k < rem; ++k) {
      std::size_t idx = base + k;
      recs[idx] = EntityRecord{
          table_id, start_row + static_cast<uint32_t>(written + k), 1u, kInvalidSlot};
      out_ids[written + k] = make_entity(static_cast<uint32_t>(idx), 1u);
    }
    d.records.len = new_len;
  }
  d.alive_count += count;
}

PX_INLINE bool entity_free(EntityDir& d, EntityId e) {
  uint32_t g = entity_gen(e);
  if (g == 0u) return false;
  uint32_t s = entity_slot(e);
  if (s >= d.records.len) return false;
  EntityRecord old_rec = d.records.data[s];
  if (old_rec.gen != g || old_rec.table_id == kInvalidTable) return false;
  d.records.data[s] = EntityRecord{kInvalidTable, 0u, next_generation(g), d.free_head};
  d.free_head = s;
  d.free_count += 1;
  d.alive_count -= 1;
  return true;
}

PX_INLINE bool entity_get_location(const EntityDir& d, EntityId e, uint32_t& out_tid, uint32_t& out_row) {
  uint32_t g = entity_gen(e);
  if (g == 0u) return false;
  uint32_t s = entity_slot(e);
  if (s >= d.records.len) return false;
  const EntityRecord& rec = d.records.data[s];
  if (rec.gen != g || rec.table_id == kInvalidTable) return false;
  out_tid = rec.table_id;
  out_row = rec.row;
  return true;
}

PX_INLINE void entity_set_location(EntityDir& d, EntityId e, uint32_t tid, uint32_t row) {
  uint32_t s = entity_slot(e);
  if (s < d.records.len) {
    d.records.data[s].table_id = tid;
    d.records.data[s].row = row;
  }
}

PX_INLINE void entity_set_row_only(EntityDir& d, EntityId e, uint32_t row) {
  uint32_t s = entity_slot(e);
  if (s < d.records.len) d.records.data[s].row = row;
}

// ---------------------------------------------------------------------------
// ArchetypeTable + MovePlan
// ---------------------------------------------------------------------------

struct Column {
  ComponentId comp_id;
  std::size_t elem_size;
  AlignedRawBuf buf;
};

struct ColCopyOp {
  uint16_t src_col;
  uint16_t dst_col;
  uint16_t elem_size;
  uint16_t pad;
};

struct MovePlan {
  int32_t dst_tid;
  uint32_t shared_count;
  int16_t added_col;
  int16_t removed_col;
  ColCopyOp ops[kMaxInlineMoveCols];
  AlignedBuf<ColCopyOp> overflow;
};

struct ArchetypeTable {
  uint32_t id;
  ComponentMask mask;
  std::size_t len;
  std::size_t cap;
  AlignedBuf<EntityId> entities;
  AlignedBuf<Column> columns;
  int16_t col_of_comp[kMaxComponents];
  int32_t add_edges[kMaxComponents];
  int32_t remove_edges[kMaxComponents];
};

PX_INLINE ArchetypeTable table_init(uint32_t id, ComponentMask mask, const std::size_t (&comp_sizes)[kMaxComponents]) {
  ArchetypeTable t{};
  t.id = id;
  t.mask = mask;
  t.len = 0;
  t.cap = 0;
  t.entities = buf_init<EntityId>();
  t.columns = buf_init<Column>();
  for (std::size_t c = 0; c < kMaxComponents; ++c) {
    t.col_of_comp[c] = kNoColumn;
    t.add_edges[c] = kNoEdge;
    t.remove_edges[c] = kNoEdge;
  }
  for (std::size_t w = 0; w < 4; ++w) {
    uint64_t bits = mask.words[w];
    while (bits != 0) {
      unsigned tz = static_cast<unsigned>(std::countr_zero(bits));
      ComponentId cid = static_cast<ComponentId>((w << 6) | tz);
      t.col_of_comp[cid] = static_cast<int16_t>(t.columns.len);
      std::size_t sz = comp_sizes[cid];
      buf_push(t.columns, Column{cid, sz, raw_buf_init(sz)});
      bits &= (bits - 1);
    }
  }
  return t;
}

PX_INLINE void table_deinit(ArchetypeTable& t) {
  buf_deinit(t.entities);
  for (std::size_t i = 0; i < t.columns.len; ++i) {
    raw_buf_deinit(t.columns.data[i].buf);
  }
  buf_deinit(t.columns);
}

PX_NOINLINE void table_reserve_rows(ArchetypeTable& t, std::size_t needed) {
  if (needed == 0 || needed <= t.cap) return;
  std::size_t target = next_cap(t.cap, needed);
  t.entities.len = t.len;
  buf_reserve(t.entities, target);
  for (std::size_t i = 0; i < t.columns.len; ++i) {
    raw_buf_reserve(t.columns.data[i].buf, target, t.len);
  }
  t.cap = target;
}

PX_INLINE std::size_t table_push_row_uninit(ArchetypeTable& t, EntityId e) {
  std::size_t row = t.len;
  std::size_t next_len = row + 1;
  if (PX_UNLIKELY(next_len > t.cap)) table_reserve_rows(t, next_len);
  t.entities.data[row] = e;
  t.entities.len = next_len;
  t.len = next_len;
  return row;
}

PX_INLINE std::size_t table_push_rows_uninit(ArchetypeTable& t, std::size_t count) {
  std::size_t start_row = t.len;
  if (count > 0) {
    std::size_t new_len = start_row + count;
    if (new_len > t.cap) table_reserve_rows(t, new_len);
    t.entities.len = new_len;
    t.len = new_len;
  }
  return start_row;
}

template <typename T>
PX_INLINE T* table_col_ptr(const ArchetypeTable& t, ComponentId cid) {
  int16_t idx = t.col_of_comp[cid];
  if (idx < 0) return nullptr;
  return PX_ASSUME_ALIGNED64(reinterpret_cast<T*>(t.columns.data[idx].buf.data));
}

template <typename T>
PX_INLINE void table_write_col_at(ArchetypeTable& t, std::size_t row, int16_t col_idx, T val) {
  if (col_idx >= 0) {
    T* p = reinterpret_cast<T*>(t.columns.data[col_idx].buf.data);
    p[row] = val;
  }
}

PX_INLINE EntityId table_swap_remove_row(ArchetypeTable& t, std::size_t row) {
  std::size_t last = t.len - 1;
  EntityId moved = kNullEntity;
  if (row < last) {
    moved = t.entities.data[last];
    t.entities.data[row] = moved;
    for (std::size_t i = 0; i < t.columns.len; ++i) {
      std::size_t sz = t.columns.data[i].elem_size;
      if (sz > 0) {
        uint8_t* d = t.columns.data[i].buf.data;
        std::memcpy(d + row * sz, d + last * sz, sz);
      }
    }
  }
  t.len = last;
  t.entities.len = last;
  return moved;
}

PX_INLINE MovePlan build_move_plan(
    const ArchetypeTable& src, const ArchetypeTable& dst, int32_t dst_tid, int added_cid, int removed_cid) {
  MovePlan plan{};
  plan.dst_tid = dst_tid;
  plan.shared_count = 0;
  plan.added_col = added_cid >= 0 ? dst.col_of_comp[added_cid] : kNoColumn;
  plan.removed_col = removed_cid >= 0 ? src.col_of_comp[removed_cid] : kNoColumn;
  plan.overflow = buf_init<ColCopyOp>();
  for (std::size_t sc = 0; sc < src.columns.len; ++sc) {
    ComponentId cid = src.columns.data[sc].comp_id;
    int16_t dc = dst.col_of_comp[cid];
    std::size_t sz = src.columns.data[sc].elem_size;
    if (dc >= 0 && sz > 0) {
      ColCopyOp op{static_cast<uint16_t>(sc), static_cast<uint16_t>(dc), static_cast<uint16_t>(sz), 0};
      if (plan.shared_count < kMaxInlineMoveCols) {
        plan.ops[plan.shared_count] = op;
      } else {
        buf_push(plan.overflow, op);
      }
      plan.shared_count += 1;
    }
  }
  return plan;
}

PX_INLINE void copy_and_swap_col(
    uint8_t* PX_RESTRICT dst_data, uint8_t* PX_RESTRICT src_data,
    std::size_t dst_row, std::size_t src_row, std::size_t last, std::size_t sz, bool need_swap) {
  if (sz == 16) {
    auto* d = reinterpret_cast<uint64_t*>(dst_data);
    auto* s = reinterpret_cast<uint64_t*>(src_data);
    std::size_t d_off = dst_row << 1;
    std::size_t s_off = src_row << 1;
    d[d_off] = s[s_off];
    d[d_off + 1] = s[s_off + 1];
    if (need_swap) {
      std::size_t l_off = last << 1;
      s[s_off] = s[l_off];
      s[s_off + 1] = s[l_off + 1];
    }
  } else if (sz == 8) {
    auto* d = reinterpret_cast<uint64_t*>(dst_data);
    auto* s = reinterpret_cast<uint64_t*>(src_data);
    d[dst_row] = s[src_row];
    if (need_swap) s[src_row] = s[last];
  } else if (sz == 4) {
    auto* d = reinterpret_cast<uint32_t*>(dst_data);
    auto* s = reinterpret_cast<uint32_t*>(src_data);
    d[dst_row] = s[src_row];
    if (need_swap) s[src_row] = s[last];
  } else if (sz == 1) {
    dst_data[dst_row] = src_data[src_row];
    if (need_swap) src_data[src_row] = src_data[last];
  } else {
    std::memcpy(dst_data + dst_row * sz, src_data + src_row * sz, sz);
    if (need_swap) std::memcpy(src_data + src_row * sz, src_data + last * sz, sz);
  }
}

PX_INLINE EntityId move_row_fused(
    ArchetypeTable& dst, std::size_t dst_row, ArchetypeTable& src, std::size_t src_row, const MovePlan& plan) {
  std::size_t last = src.len - 1;
  bool need_swap = src_row < last;
  EntityId moved = kNullEntity;
  if (need_swap) {
    moved = src.entities.data[last];
    src.entities.data[src_row] = moved;
  }
  uint32_t lim = plan.shared_count < kMaxInlineMoveCols ? plan.shared_count : static_cast<uint32_t>(kMaxInlineMoveCols);
  for (uint32_t k = 0; k < lim; ++k) {
    const ColCopyOp& op = plan.ops[k];
    copy_and_swap_col(dst.columns.data[op.dst_col].buf.data,
                      src.columns.data[op.src_col].buf.data,
                      dst_row, src_row, last, op.elem_size, need_swap);
  }
  if (PX_UNLIKELY(plan.overflow.len > 0)) {
    for (std::size_t k = 0; k < plan.overflow.len; ++k) {
      const ColCopyOp& op = plan.overflow.data[k];
      copy_and_swap_col(dst.columns.data[op.dst_col].buf.data,
                        src.columns.data[op.src_col].buf.data,
                        dst_row, src_row, last, op.elem_size, need_swap);
    }
  }
  if (need_swap && plan.removed_col >= 0) {
    std::size_t sz = src.columns.data[plan.removed_col].elem_size;
    if (sz > 0) {
      uint8_t* r = src.columns.data[plan.removed_col].buf.data;
      std::memcpy(r + src_row * sz, r + last * sz, sz);
    }
  }
  src.len = last;
  src.entities.len = last;
  return moved;
}

// ---------------------------------------------------------------------------
// World
// ---------------------------------------------------------------------------

struct HashEntry {
  uint64_t hash;
  int32_t table_id;
};

struct World {
  EntityDir entities;
  AlignedBuf<ArchetypeTable> tables;
  AlignedBuf<MovePlan> move_plans;
  std::size_t comp_sizes[kMaxComponents];
  bool comp_registered[kMaxComponents];
  std::size_t comp_count;
  uint32_t archetype_epoch;
  AlignedBuf<HashEntry> hash_slots;
  uint64_t hash_mask;
  std::size_t hash_count;
};

PX_INLINE void hash_insert(HashEntry* slots, std::size_t n, uint64_t mask, uint64_t h, int32_t tid) {
  std::size_t idx = static_cast<std::size_t>(h & mask);
  for (std::size_t step = 0; step < n; ++step) {
    if (slots[idx].table_id == kHashEmpty) {
      slots[idx] = HashEntry{h, tid};
      return;
    }
    idx = static_cast<std::size_t>((static_cast<uint64_t>(idx) + 1u) & mask);
  }
}

PX_NOINLINE void world_rehash_tables(World& w) {
  std::size_t old_cap = w.hash_slots.len;
  std::size_t new_cap = old_cap < kInitialHashCap ? kInitialHashCap : (old_cap << 1);
  AlignedBuf<HashEntry> fresh = buf_init<HashEntry>();
  buf_reserve(fresh, new_cap);
  for (std::size_t i = 0; i < new_cap; ++i) fresh.data[i] = HashEntry{0, kHashEmpty};
  fresh.len = new_cap;
  uint64_t new_mask = static_cast<uint64_t>(new_cap - 1);
  for (std::size_t i = 0; i < w.tables.len; ++i) {
    hash_insert(fresh.data, new_cap, new_mask, mask_hash(w.tables.data[i].mask), static_cast<int32_t>(i));
  }
  buf_deinit(w.hash_slots);
  w.hash_slots = fresh;
  w.hash_mask = new_mask;
  w.hash_count = w.tables.len;
}

PX_INLINE int32_t world_find_table(const World& w, ComponentMask m) {
  std::size_t n = w.hash_slots.len;
  if (n == 0 || w.tables.len == 0) return kNoEdge;
  uint64_t h = mask_hash(m);
  std::size_t idx = static_cast<std::size_t>(h & w.hash_mask);
  for (std::size_t step = 0; step < n; ++step) {
    HashEntry e = w.hash_slots.data[idx];
    if (e.table_id == kHashEmpty) return kNoEdge;
    if (e.hash == h && mask_eq(w.tables.data[e.table_id].mask, m)) return e.table_id;
    idx = static_cast<std::size_t>((static_cast<uint64_t>(idx) + 1u) & w.hash_mask);
  }
  return kNoEdge;
}

PX_NOINLINE uint32_t world_get_or_create_table(World& w, ComponentMask m) {
  int32_t found = world_find_table(w, m);
  if (found >= 0) return static_cast<uint32_t>(found);
  uint32_t tid = static_cast<uint32_t>(w.tables.len);
  buf_push(w.tables, table_init(tid, m, w.comp_sizes));
  if ((w.hash_count + 1) * 2 >= w.hash_slots.len) {
    world_rehash_tables(w);
  } else {
    hash_insert(w.hash_slots.data, w.hash_slots.len, w.hash_mask, mask_hash(m), static_cast<int32_t>(tid));
    w.hash_count += 1;
  }
  w.archetype_epoch += 1u;
  return tid;
}

PX_INLINE World world_init() {
  World w{};
  w.entities = entity_dir_init();
  w.tables = buf_init<ArchetypeTable>();
  w.move_plans = buf_init<MovePlan>();
  w.comp_count = 0;
  w.archetype_epoch = 1u;
  w.hash_slots = buf_init<HashEntry>();
  buf_reserve(w.hash_slots, kInitialHashCap);
  for (std::size_t i = 0; i < kInitialHashCap; ++i) w.hash_slots.data[i] = HashEntry{0, kHashEmpty};
  w.hash_slots.len = kInitialHashCap;
  w.hash_mask = kInitialHashCap - 1;
  w.hash_count = 0;
  (void)world_get_or_create_table(w, mask_empty());
  return w;
}

PX_INLINE void world_deinit(World& w) {
  entity_dir_deinit(w.entities);
  for (std::size_t i = 0; i < w.tables.len; ++i) table_deinit(w.tables.data[i]);
  buf_deinit(w.tables);
  for (std::size_t i = 0; i < w.move_plans.len; ++i) buf_deinit(w.move_plans.data[i].overflow);
  buf_deinit(w.move_plans);
  buf_deinit(w.hash_slots);
}

template <typename T>
PX_INLINE void world_register(World& w, ComponentId cid) {
  w.comp_sizes[cid] = sizeof(T);
  if (!w.comp_registered[cid]) {
    w.comp_registered[cid] = true;
    w.comp_count += 1;
  }
}

PX_INLINE EntityId world_spawn(World& w) {
  uint32_t row = static_cast<uint32_t>(w.tables.data[0].len);
  EntityId e = entity_alloc(w.entities, 0u, row);
  (void)table_push_row_uninit(w.tables.data[0], e);
  return e;
}

PX_INLINE bool world_despawn(World& w, EntityId e) {
  uint32_t tid = 0, row = 0;
  if (!entity_get_location(w.entities, e, tid, row)) return false;
  EntityId moved = table_swap_remove_row(w.tables.data[tid], row);
  if (moved != kNullEntity) entity_set_location(w.entities, moved, tid, row);
  return entity_free(w.entities, e);
}

PX_NOINLINE int32_t world_create_add_plan(World& w, std::size_t src_tid, ComponentId cid) {
  ComponentMask dst_mask = mask_with_bit(w.tables.data[src_tid].mask, cid);
  std::size_t dst_tid = world_get_or_create_table(w, dst_mask);
  MovePlan add_p = build_move_plan(w.tables.data[src_tid], w.tables.data[dst_tid], static_cast<int32_t>(dst_tid), cid, -1);
  bool need_rev = w.tables.data[dst_tid].remove_edges[cid] == kNoEdge;
  MovePlan rem_p = build_move_plan(w.tables.data[dst_tid], w.tables.data[src_tid], static_cast<int32_t>(src_tid), -1, cid);
  int32_t add_pid = static_cast<int32_t>(w.move_plans.len);
  buf_push(w.move_plans, add_p);
  w.tables.data[src_tid].add_edges[cid] = add_pid;
  if (need_rev) {
    int32_t rem_pid = static_cast<int32_t>(w.move_plans.len);
    buf_push(w.move_plans, rem_p);
    w.tables.data[dst_tid].remove_edges[cid] = rem_pid;
  } else {
    buf_deinit(rem_p.overflow);
  }
  return add_pid;
}

PX_NOINLINE int32_t world_create_remove_plan(World& w, std::size_t src_tid, ComponentId cid) {
  ComponentMask dst_mask = mask_without_bit(w.tables.data[src_tid].mask, cid);
  std::size_t dst_tid = world_get_or_create_table(w, dst_mask);
  MovePlan rem_p = build_move_plan(w.tables.data[src_tid], w.tables.data[dst_tid], static_cast<int32_t>(dst_tid), -1, cid);
  bool need_rev = w.tables.data[dst_tid].add_edges[cid] == kNoEdge;
  MovePlan add_p = build_move_plan(w.tables.data[dst_tid], w.tables.data[src_tid], static_cast<int32_t>(src_tid), cid, -1);
  int32_t rem_pid = static_cast<int32_t>(w.move_plans.len);
  buf_push(w.move_plans, rem_p);
  w.tables.data[src_tid].remove_edges[cid] = rem_pid;
  if (need_rev) {
    int32_t add_pid = static_cast<int32_t>(w.move_plans.len);
    buf_push(w.move_plans, add_p);
    w.tables.data[dst_tid].add_edges[cid] = add_pid;
  } else {
    buf_deinit(add_p.overflow);
  }
  return rem_pid;
}

PX_INLINE std::size_t world_migrate_with_plan(
    World& w, EntityId e, std::size_t src_tid, std::size_t src_row, int32_t pid) {
  const MovePlan& plan = w.move_plans.data[pid];
  std::size_t dst_tid = static_cast<std::size_t>(plan.dst_tid);
  if (src_tid == dst_tid) return src_row;
  ArchetypeTable& dst = w.tables.data[dst_tid];
  ArchetypeTable& src = w.tables.data[src_tid];
  std::size_t dst_row = table_push_row_uninit(dst, e);
  EntityId moved = move_row_fused(dst, dst_row, src, src_row, plan);
  if (moved != kNullEntity) entity_set_row_only(w.entities, moved, static_cast<uint32_t>(src_row));
  entity_set_location(w.entities, e, static_cast<uint32_t>(dst_tid), static_cast<uint32_t>(dst_row));
  return dst_row;
}

template <typename T>
PX_INLINE bool world_set_component(World& w, EntityId e, ComponentId cid, T val) {
  uint32_t src_tid = 0, src_row = 0;
  if (!entity_get_location(w.entities, e, src_tid, src_row)) return false;
  int16_t exist_col = w.tables.data[src_tid].col_of_comp[cid];
  if (exist_col >= 0) {
    table_write_col_at(w.tables.data[src_tid], src_row, exist_col, val);
    return true;
  }
  int32_t pid = w.tables.data[src_tid].add_edges[cid];
  if (PX_UNLIKELY(pid < 0)) pid = world_create_add_plan(w, src_tid, cid);
  const MovePlan& plan = w.move_plans.data[pid];
  std::size_t dst_tid = static_cast<std::size_t>(plan.dst_tid);
  int16_t added_col = plan.added_col;
  std::size_t dst_row = world_migrate_with_plan(w, e, src_tid, src_row, pid);
  table_write_col_at(w.tables.data[dst_tid], dst_row, added_col, val);
  return true;
}

PX_INLINE bool world_remove_component(World& w, EntityId e, ComponentId cid) {
  uint32_t src_tid = 0, src_row = 0;
  if (!entity_get_location(w.entities, e, src_tid, src_row)) return false;
  if (w.tables.data[src_tid].col_of_comp[cid] < 0) return false;
  int32_t pid = w.tables.data[src_tid].remove_edges[cid];
  if (PX_UNLIKELY(pid < 0)) pid = world_create_remove_plan(w, src_tid, cid);
  (void)world_migrate_with_plan(w, e, src_tid, src_row, pid);
  return true;
}

template <typename T>
PX_INLINE T* world_get_component(const World& w, EntityId e, ComponentId cid) {
  uint32_t tid = 0, row = 0;
  if (!entity_get_location(w.entities, e, tid, row)) return nullptr;
  T* col = table_col_ptr<T>(w.tables.data[tid], cid);
  return col != nullptr ? &col[row] : nullptr;
}

template <typename A, typename B>
PX_INLINE EntityId world_spawn2(World& w, ComponentId ca, A a, ComponentId cb, B b) {
  ComponentMask m = mask_with_bit(mask_single(ca), cb);
  uint32_t tid = world_get_or_create_table(w, m);
  ArchetypeTable& tbl = w.tables.data[tid];
  uint32_t row = static_cast<uint32_t>(tbl.len);
  EntityId e = entity_alloc(w.entities, tid, row);
  std::size_t actual_row = table_push_row_uninit(tbl, e);
  table_write_col_at(tbl, actual_row, tbl.col_of_comp[ca], a);
  table_write_col_at(tbl, actual_row, tbl.col_of_comp[cb], b);
  return e;
}

template <typename A, typename B>
PX_INLINE std::size_t world_spawn_batch2(
    World& w, std::size_t count, ComponentId ca, A init_a, ComponentId cb, B init_b) {
  if (count == 0) return 0;
  uint32_t tid = world_get_or_create_table(w, mask_with_bit(mask_single(ca), cb));
  ArchetypeTable& tbl = w.tables.data[tid];
  std::size_t start_row = table_push_rows_uninit(tbl, count);
  entity_reserve_fresh_slots(w.entities, count, tid, static_cast<uint32_t>(start_row), tbl.entities.data + start_row);
  A* PX_RESTRICT col_a = table_col_ptr<A>(tbl, ca);
  B* PX_RESTRICT col_b = table_col_ptr<B>(tbl, cb);
  for (std::size_t r = start_row; r < start_row + count; ++r) {
    col_a[r] = init_a;
    col_b[r] = init_b;
  }
  return start_row;
}

template <typename A, typename B, typename C>
PX_INLINE std::size_t world_spawn_batch3(
    World& w, std::size_t count, ComponentId ca, A init_a, ComponentId cb, B init_b, ComponentId cc, C init_c) {
  if (count == 0) return 0;
  uint32_t tid = world_get_or_create_table(w, mask_with_bit(mask_with_bit(mask_single(ca), cb), cc));
  ArchetypeTable& tbl = w.tables.data[tid];
  std::size_t start_row = table_push_rows_uninit(tbl, count);
  entity_reserve_fresh_slots(w.entities, count, tid, static_cast<uint32_t>(start_row), tbl.entities.data + start_row);
  A* PX_RESTRICT col_a = table_col_ptr<A>(tbl, ca);
  B* PX_RESTRICT col_b = table_col_ptr<B>(tbl, cb);
  C* PX_RESTRICT col_c = table_col_ptr<C>(tbl, cc);
  for (std::size_t r = start_row; r < start_row + count; ++r) {
    col_a[r] = init_a;
    col_b[r] = init_b;
    col_c[r] = init_c;
  }
  return start_row;
}

// ---------------------------------------------------------------------------
// Paged SparsePool (4096-slot lazy pages + 64B-aligned dense arrays)
// ---------------------------------------------------------------------------

struct SparsePage {
  uint32_t rows[kSparsePageSize];
};

template <typename T>
struct SparsePool {
  AlignedBuf<SparsePage*> pages;
  AlignedBuf<EntityId> dense_entities;
  AlignedBuf<T> dense_values;
};

template <typename T>
PX_INLINE SparsePool<T> sparse_init() {
  return SparsePool<T>{buf_init<SparsePage*>(), buf_init<EntityId>(), buf_init<T>()};
}

template <typename T>
PX_INLINE void sparse_deinit(SparsePool<T>& p) {
  for (std::size_t i = 0; i < p.pages.len; ++i) {
    if (p.pages.data[i] != nullptr) std::free(p.pages.data[i]);
  }
  buf_deinit(p.pages);
  buf_deinit(p.dense_entities);
  buf_deinit(p.dense_values);
}

template <typename T>
PX_NOINLINE void sparse_ensure_page(SparsePool<T>& p, std::size_t page_idx) {
  while (p.pages.len <= page_idx) buf_push(p.pages, static_cast<SparsePage*>(nullptr));
  if (p.pages.data[page_idx] == nullptr) {
    auto* pg = static_cast<SparsePage*>(alloc_aligned64(sizeof(SparsePage)));
    std::memset(pg->rows, 0xFF, sizeof(pg->rows));
    p.pages.data[page_idx] = pg;
  }
}

template <typename T>
PX_INLINE bool sparse_has(const SparsePool<T>& p, EntityId e) {
  std::size_t s = entity_slot(e);
  std::size_t page_idx = s >> kSparsePageShift;
  std::size_t page_off = s & kSparsePageMask;
  if (page_idx >= p.pages.len || p.pages.data[page_idx] == nullptr) return false;
  uint32_t row = p.pages.data[page_idx]->rows[page_off];
  return row < p.dense_entities.len && p.dense_entities.data[row] == e;
}

template <typename T>
PX_INLINE bool sparse_upsert(SparsePool<T>& p, EntityId e, T val) {
  std::size_t s = entity_slot(e);
  std::size_t page_idx = s >> kSparsePageShift;
  std::size_t page_off = s & kSparsePageMask;
  if (PX_UNLIKELY(page_idx >= p.pages.len || p.pages.data[page_idx] == nullptr)) {
    sparse_ensure_page(p, page_idx);
  }
  SparsePage* pg = p.pages.data[page_idx];
  uint32_t existing = pg->rows[page_off];
  if (existing != kEmptyDenseRow) {
    p.dense_entities.data[existing] = e;
    p.dense_values.data[existing] = val;
    return false;
  }
  std::size_t row = p.dense_entities.len;
  buf_push(p.dense_entities, e);
  buf_push(p.dense_values, val);
  pg->rows[page_off] = static_cast<uint32_t>(row);
  return true;
}

template <typename T>
PX_INLINE bool sparse_remove(SparsePool<T>& p, EntityId e) {
  std::size_t s = entity_slot(e);
  std::size_t page_idx = s >> kSparsePageShift;
  std::size_t page_off = s & kSparsePageMask;
  if (page_idx >= p.pages.len) return false;
  SparsePage* pg = p.pages.data[page_idx];
  if (pg == nullptr) return false;
  uint32_t raw_row = pg->rows[page_off];
  if (raw_row == kEmptyDenseRow) return false;
  std::size_t row = raw_row;
  std::size_t n = p.dense_entities.len;
  if (row >= n || p.dense_entities.data[row] != e) return false;
  std::size_t last = n - 1;
  if (row < last) {
    EntityId moved = p.dense_entities.data[last];
    p.dense_entities.data[row] = moved;
    p.dense_values.data[row] = p.dense_values.data[last];
    std::size_t ms = entity_slot(moved);
    p.pages.data[ms >> kSparsePageShift]->rows[ms & kSparsePageMask] = static_cast<uint32_t>(row);
  }
  pg->rows[page_off] = kEmptyDenseRow;
  p.dense_entities.len = last;
  p.dense_values.len = last;
  return true;
}

// ---------------------------------------------------------------------------
// Epoch-cached QueryPlan
// ---------------------------------------------------------------------------

struct MatchedTable {
  uint32_t table_id;
  int16_t cols[kMaxQueryCols];
};

struct QueryPlan {
  ComponentMask include_mask;
  ComponentMask exclude_mask;
  ComponentId query_cids[kMaxQueryCols];
  std::size_t arity;
  uint32_t epoch;
  AlignedBuf<MatchedTable> matches;
};

PX_INLINE QueryPlan query_init2(ComponentId c0, ComponentId c1) {
  return QueryPlan{mask_with_bit(mask_single(c0), c1), mask_empty(), {c0, c1, 0, 0}, 2, 0, buf_init<MatchedTable>()};
}

PX_INLINE QueryPlan query_init3(ComponentId c0, ComponentId c1, ComponentId c2) {
  return QueryPlan{mask_with_bit(mask_with_bit(mask_single(c0), c1), c2), mask_empty(), {c0, c1, c2, 0}, 3, 0, buf_init<MatchedTable>()};
}

PX_INLINE void query_deinit(QueryPlan& q) {
  buf_deinit(q.matches);
}

PX_NOINLINE void query_refresh(QueryPlan& q, const World& w) {
  q.matches.len = 0;
  for (std::size_t tid = 0; tid < w.tables.len; ++tid) {
    ComponentMask m = w.tables.data[tid].mask;
    if (mask_contains_all(m, q.include_mask) && mask_contains_none(m, q.exclude_mask)) {
      MatchedTable mt{static_cast<uint32_t>(tid), {kNoColumn, kNoColumn, kNoColumn, kNoColumn}};
      for (std::size_t k = 0; k < q.arity; ++k) {
        mt.cols[k] = w.tables.data[tid].col_of_comp[q.query_cids[k]];
      }
      buf_push(q.matches, mt);
    }
  }
  q.epoch = w.archetype_epoch;
}

PX_INLINE void query_sync(QueryPlan& q, const World& w) {
  if (PX_UNLIKELY(q.epoch != w.archetype_epoch)) query_refresh(q, w);
}

// ---------------------------------------------------------------------------
// Double-buffered EventChannel + EventWriter + EventCursor + SignalBus
// ---------------------------------------------------------------------------

struct EventCursor {
  uint64_t last_epoch;
  std::size_t prev_read;
  std::size_t curr_read;
};

template <typename E>
struct EventChannel {
  AlignedBuf<E> buf0;
  AlignedBuf<E> buf1;
  uint8_t active;
  uint64_t epoch;
};

template <typename E>
struct EventWriter {
  AlignedBuf<E>* buf;
  E* data;
  std::size_t len;
  std::size_t cap;
};

template <typename E>
PX_INLINE EventChannel<E> event_channel_init() {
  return EventChannel<E>{buf_init<E>(), buf_init<E>(), 0, 1};
}

template <typename E>
PX_INLINE void event_channel_deinit(EventChannel<E>& ch) {
  buf_deinit(ch.buf0);
  buf_deinit(ch.buf1);
}

template <typename E>
PX_NOINLINE E* event_writer_grow(AlignedBuf<E>* b, std::size_t cur_len) {
  b->len = cur_len;
  buf_reserve(*b, cur_len + 1);
  return b->data;
}

template <typename E>
PX_INLINE EventWriter<E> event_writer_open(EventChannel<E>& ch) {
  AlignedBuf<E>* b = ch.active == 0 ? &ch.buf0 : &ch.buf1;
  if (b->cap == 0) buf_reserve(*b, 64);
  return EventWriter<E>{b, b->data, b->len, b->cap};
}

template <typename E>
PX_INLINE void event_emit(EventWriter<E>& w, E ev) {
  std::size_t n = w.len;
  if (PX_UNLIKELY(n >= w.cap)) {
    w.data = event_writer_grow(w.buf, n);
    w.cap = w.buf->cap;
  }
  w.data[n] = ev;
  w.len = n + 1;
}

template <typename E>
PX_INLINE void event_commit(EventWriter<E>& w) {
  w.buf->len = w.len;
}

template <typename E>
PX_INLINE void event_swap(EventChannel<E>& ch) {
  if (ch.active == 0) {
    ch.active = 1;
    ch.buf1.len = 0;
  } else {
    ch.active = 0;
    ch.buf0.len = 0;
  }
  ch.epoch += 1;
}

template <typename E>
struct EventDrainView {
  const E* prev_ptr;
  std::size_t prev_len;
  const E* curr_ptr;
  std::size_t curr_len;
};

template <typename E>
PX_INLINE EventDrainView<E> event_drain(const EventChannel<E>& ch, EventCursor& cur) {
  if (cur.last_epoch != ch.epoch) {
    cur.prev_read = (cur.last_epoch + 1 == ch.epoch) ? cur.curr_read : 0;
    cur.curr_read = 0;
    cur.last_epoch = ch.epoch;
  }
  const AlignedBuf<E>& prev_b = ch.active == 0 ? ch.buf1 : ch.buf0;
  const AlignedBuf<E>& curr_b = ch.active == 0 ? ch.buf0 : ch.buf1;
  EventDrainView<E> v{nullptr, 0, nullptr, 0};
  if (prev_b.data != nullptr && cur.prev_read < prev_b.len) {
    v.prev_ptr = PX_ASSUME_ALIGNED64(prev_b.data) + cur.prev_read;
    v.prev_len = prev_b.len - cur.prev_read;
    cur.prev_read = prev_b.len;
  }
  if (curr_b.data != nullptr && cur.curr_read < curr_b.len) {
    v.curr_ptr = PX_ASSUME_ALIGNED64(curr_b.data) + cur.curr_read;
    v.curr_len = curr_b.len - cur.curr_read;
    cur.curr_read = curr_b.len;
  }
  return v;
}

template <typename E>
using SignalHandler = void (*)(void*, E);

template <typename E>
struct SignalSlot {
  bool active;
  SignalHandler<E> handler;
  void* ctx;
};

template <typename E>
struct SignalBus {
  SignalSlot<E> slots[kMaxSignalListeners];
  std::size_t count;
};

template <typename E>
PX_INLINE SignalBus<E> signal_bus_init() {
  return SignalBus<E>{{}, 0};
}

template <typename E>
PX_INLINE int signal_connect(SignalBus<E>& bus, SignalHandler<E> handler, void* ctx) {
  for (std::size_t i = 0; i < kMaxSignalListeners; ++i) {
    if (!bus.slots[i].active) {
      bus.slots[i] = SignalSlot<E>{true, handler, ctx};
      bus.count += 1;
      return static_cast<int>(i);
    }
  }
  return -1;
}

template <typename E>
PX_INLINE bool signal_disconnect(SignalBus<E>& bus, int handle) {
  if (handle < 0 || static_cast<std::size_t>(handle) >= kMaxSignalListeners || !bus.slots[handle].active) {
    return false;
  }
  bus.slots[handle] = SignalSlot<E>{false, nullptr, nullptr};
  bus.count -= 1;
  return true;
}

template <typename E>
PX_INLINE void signal_emit(const SignalBus<E>& bus, E ev) {
  for (std::size_t i = 0; i < kMaxSignalListeners; ++i) {
    if (bus.slots[i].active) bus.slots[i].handler(bus.slots[i].ctx, ev);
  }
}

// ---------------------------------------------------------------------------
// Compile-time static_assert formal invariants (checked by BOTH FTLC & Clang++)
// ---------------------------------------------------------------------------

static_assert(sizeof(EntityRecord) == 16, "EntityRecord must be exactly 16 bytes");
static_assert(sizeof(EntityId) == 8, "EntityId must be 8 bytes");
static_assert(kCacheLineBytes % sizeof(EntityRecord) == 0, "4 EntityRecords per cache line");
static_assert(next_generation(0xFFFF'FFFFu) == 1u, "generation wrap-around must skip 0");
static_assert(next_generation(0u) == 1u, "generation 0 advances to 1");
static_assert(next_generation(1u) == 2u, "generation 1 advances to 2");
static_assert(mask_popcount(mask_single(0)) == 1u);
static_assert(mask_popcount(mask_single(64)) == 1u);
static_assert(mask_popcount(mask_single(128)) == 1u);
static_assert(mask_popcount(mask_single(255)) == 1u);
static_assert(mask_eq(mask_without_bit(mask_single(191), 191), mask_empty()));
static_assert(mask_contains_all(mask_with_bit(mask_single(3), 200), mask_single(200)));
static_assert(mask_contains_none(mask_single(3), mask_single(200)));

}  // namespace phalanx
