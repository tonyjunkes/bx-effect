"""Stage the pending-list race from Git beside the current module for raceBench.bxs."""

import subprocess
from pathlib import Path

HERE = Path(__file__).resolve().parent
REFERENCE = "c57bd023f7469bc427b18f2c3337edc340233eb4"


def main():
    source = subprocess.check_output(
        ["git", "show", REFERENCE + ":models/effect/EffectRuntime.bx"], cwd=HERE.parent
    )
    # Both interpreters use today's Fiber and Scope implementation. The old
    # Scope class became the private ScopeState behind the public handle.
    source = source.replace(b"EffectRuntime", b"ReferenceRaceRuntime")
    source = source.replace(b"models.effect.Scope;", b"models.effect.internal.ScopeState;")
    source = source.replace(b"required Scope ", b"required ScopeState ")
    source = source.replace(b"new Scope()", b"new ScopeState()")
    target = HERE / "build" / "ReferenceRaceRuntime.bx"
    target.parent.mkdir(exist_ok=True)
    target.write_bytes(source)
    print(f"Staged {REFERENCE} at {target}")


if __name__ == "__main__":
    main()
