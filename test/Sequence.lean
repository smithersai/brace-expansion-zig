/- Signed decimal range model for Sequence.parse and Sequence.next.
   Work with mathematical integers. Stop when the remaining distance
   in the chosen direction becomes negative. -/
namespace Sequence

def limit : Int := 9007199254740991
def inDomain (n : Int) : Prop := -limit ≤ n ∧ n ≤ limit
def stride (step : Int) := max 1 (max step (-step))
def delta (start stop step : Int) :=
  if start ≤ stop then stride step else -stride step
def remaining (n stop d : Int) := if 0 < d then stop - n else n - stop

theorem stride_bounds (step : Int) (h : inDomain step) :
    1 ≤ stride step ∧ stride step ≤ limit := by
  unfold inDomain limit at h
  unfold stride limit
  omega

theorem delta_ne_zero (start stop step : Int) : delta start stop step ≠ 0 := by
  unfold delta stride
  split <;> omega

theorem first_allowed (start stop step : Int) :
    0 ≤ remaining start stop (delta start stop step) := by
  unfold remaining delta stride
  split <;> split <;> omega

theorem allowed_iff (n stop d : Int) :
    0 ≤ remaining n stop d ↔ if d > 0 then n ≤ stop else stop ≤ n := by
  unfold remaining
  split <;> omega

/-- The natural number of remaining positions is a strict ranking
function for the loop, even on the last successful call. -/
theorem progress (n stop d : Int) (hne : d ≠ 0) (allowed : 0 ≤ remaining n stop d) :
    (remaining (n+d) stop d + 1).toNat < (remaining n stop d + 1).toNat := by
  unfold remaining at *
  split at allowed <;> split <;> omega

/-- The increment in next always fits i64, even when the final
increment overshoots either end of the supported input domain. -/
theorem increment_fits (n start stop step : Int) (hn : inDomain n) (hs : inDomain step) :
    -9223372036854775808 ≤ n + delta start stop step ∧
    n + delta start stop step ≤ 9223372036854775807 := by
  have bounds := stride_bounds step hs
  unfold inDomain limit at hn
  unfold limit at bounds
  unfold delta
  split <;> omega

/-- Establish the domain bound for the next call if it can emit. -/
theorem next_in_domain (n stop d : Int) (hn : inDomain n) (hs : inDomain stop)
    (allowed : 0 ≤ remaining (n+d) stop d) : inDomain (n+d) := by
  unfold inDomain at *
  unfold remaining at allowed
  split at allowed <;> omega

def values (n stop d : Int) (fuel : Nat) : List Int :=
  match fuel with
  | 0 => []
  | k+1 => if remaining n stop d < 0 then [] else n :: values (n+d) stop d k

end Sequence

open Sequence in
def main : IO Unit := do
  let ends := [-limit, -limit+1, -11, -1, 0, 1, 11, limit-1, limit]
  for x in ends do
    for y in ends do
      for step in [-limit, -limit+1, -100, -2, -1, 0, 1, 2, 100, limit-1, limit] do
        let expected := (values x y (delta x y step) 5).map toString
        let input := "{" ++ s!"{x}..{y}..{step}" ++ "}"
        IO.println (input ++ "\t" ++ String.intercalate "," expected)
