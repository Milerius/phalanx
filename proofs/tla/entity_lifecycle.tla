---- MODULE entity_lifecycle ----
(*
  TLA+ protocol model of Phalanx generational entity allocation, recycling,
  and ABA safety (`src/phalanx/entity.nim`).
  Set `InjectBug = "skip_gen_bump"` to verify `NoStaleHandleReuse` fails loudly.
*)
EXTENDS Naturals, FiniteSets, Sequences

CONSTANTS
  MaxSlots,
  MaxGen,
  InjectBug

VARIABLES
  slotAlive,     \* [0..MaxSlots-1 -> BOOLEAN]
  slotGen,       \* [0..MaxSlots-1 -> 1..MaxGen]
  freeList,      \* Sequence of free slot indices
  issuedHandles, \* Set of [slot |-> s, gen |-> g] ever issued
  liveHandles    \* Set of currently live handles

NextGen(g) ==
  IF InjectBug = "skip_gen_bump" THEN g
  ELSE IF g >= MaxGen THEN 1 ELSE g + 1

Init ==
  /\ slotAlive = [s \in 0..(MaxSlots-1) |-> FALSE]
  /\ slotGen = [s \in 0..(MaxSlots-1) |-> 1]
  /\ freeList = << >>
  /\ issuedHandles = {}
  /\ liveHandles = {}

AllocFromFree ==
  /\ Len(freeList) > 0
  /\ LET s == Head(freeList)
         h == [slot |-> s, gen |-> slotGen[s]]
     IN /\ slotAlive' = [slotAlive EXCEPT ![s] = TRUE]
        /\ freeList' = Tail(freeList)
        /\ liveHandles' = liveHandles \cup {h}
        /\ issuedHandles' = issuedHandles \cup {h}
        /\ UNCHANGED slotGen

AllocFresh ==
  /\ Len(freeList) = 0
  /\ \E s \in 0..(MaxSlots-1):
       /\ ~slotAlive[s]
       /\ \A i \in 1..Len(freeList): freeList[i] /= s
       /\ LET h == [slot |-> s, gen |-> slotGen[s]]
          IN /\ slotAlive' = [slotAlive EXCEPT ![s] = TRUE]
             /\ liveHandles' = liveHandles \cup {h}
             /\ issuedHandles' = issuedHandles \cup {h}
             /\ UNCHANGED <<slotGen, freeList>>

Despawn(h) ==
  /\ h \in liveHandles
  /\ LET s == h.slot IN
     /\ slotAlive[s]
     /\ slotGen[s] = h.gen
     /\ slotAlive' = [slotAlive EXCEPT ![s] = FALSE]
     /\ slotGen' = [slotGen EXCEPT ![s] = NextGen(h.gen)]
     /\ freeList' = Append(freeList, s)
     /\ liveHandles' = liveHandles \ {h}
     /\ UNCHANGED issuedHandles

Next ==
  \/ AllocFromFree
  \/ AllocFresh
  \/ \E h \in liveHandles: Despawn(h)

\* Invariants
GenerationsNeverZero == \A s \in 0..(MaxSlots-1): slotGen[s] >= 1

FreeListUnique ==
  \A i, j \in 1..Len(freeList): i /= j => freeList[i] /= freeList[j]

LiveMatchesSlotState ==
  \A h \in liveHandles: slotAlive[h.slot] /\ slotGen[h.slot] = h.gen

NoStaleHandleReuse ==
  \A h \in (issuedHandles \ liveHandles):
    ~(slotAlive[h.slot] /\ slotGen[h.slot] = h.gen)

====
