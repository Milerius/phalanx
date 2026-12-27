---- MODULE archetype_migration ----
(*
  TLA+ protocol model of Phalanx archetype table migration, swap-remove
  relocation, and dense-row bijection (`src/phalanx/table.nim`, `world.nim`).
  Set `InjectBug = "skip_relocate"` to verify `BijectionInvariant` fails loudly.
*)
EXTENDS Naturals, Sequences, FiniteSets

CONSTANTS
  Entities,
  Tables,
  InjectBug

VARIABLES
  tableRows, \* [Tables -> Seq(Entities)]
  entTable,  \* [Entities -> Tables]
  entRow     \* [Entities -> Nat] (1-indexed row in tableRows[entTable[e]])

Init ==
  /\ \E t0 \in Tables:
       /\ tableRows = [t \in Tables |-> IF t = t0 THEN << >> ELSE << >>]
       /\ entTable = [e \in Entities |-> t0]
       /\ entRow = [e \in Entities |-> 0]

Spawn(e, t) ==
  /\ entRow[e] = 0
  /\ LET r == Len(tableRows[t]) + 1 IN
     /\ tableRows' = [tableRows EXCEPT ![t] = Append(@, e)]
     /\ entTable' = [entTable EXCEPT ![e] = t]
     /\ entRow' = [entRow EXCEPT ![e] = r]

Migrate(e, dst) ==
  /\ entRow[e] > 0
  /\ LET src == entTable[e]
         r == entRow[e]
         srcSeq == tableRows[src]
         lastIdx == Len(srcSeq)
         moved == srcSeq[lastIdx]
         dstRow == Len(tableRows[dst]) + 1
     IN /\ src /= dst
        /\ LET newSrc == IF r < lastIdx
                         THEN [SubSeq(srcSeq, 1, lastIdx - 1) EXCEPT ![r] = moved]
                         ELSE SubSeq(srcSeq, 1, lastIdx - 1)
           IN /\ tableRows' = [tableRows EXCEPT ![src] = newSrc,
                                                ![dst] = Append(@, e)]
              /\ entTable' = [entTable EXCEPT ![e] = dst]
              /\ entRow' = IF r < lastIdx /\ InjectBug /= "skip_relocate"
                           THEN [entRow EXCEPT ![e] = dstRow, ![moved] = r]
                           ELSE [entRow EXCEPT ![e] = dstRow]

Next ==
  \/ \E e \in Entities, t \in Tables: Spawn(e, t)
  \/ \E e \in Entities, dst \in Tables: Migrate(e, dst)

\* Every spawned entity sits at the exact (table, row) its directory claims.
BijectionInvariant ==
  \A e \in Entities:
    entRow[e] > 0 =>
      /\ entRow[e] <= Len(tableRows[entTable[e]])
      /\ tableRows[entTable[e]][entRow[e]] = e

NoDuplicateRows ==
  \A t \in Tables:
    \A i, j \in 1..Len(tableRows[t]): i /= j => tableRows[t][i] /= tableRows[t][j]

====
