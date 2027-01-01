from __future__ import annotations


import sys

from .home import source_checkout


def main() -> int:
    checkout = source_checkout()
    if checkout is None or not (checkout / "tests" / "run.py").is_file():
        print("[PREFLIGHT] Installed copy: no bundled test suite to run, skipping")
        return 0
    if str(checkout) not in sys.path:
        sys.path.insert(0, str(checkout))
    from tests.run import main as test_main

    from .autofix import main as autofix_main

    print("[PREFLIGHT] Running tests")
    if test_main() == 0:
        print("[PREFLIGHT] Tests passed")
        return 0
    print("[PREFLIGHT] Tests failed, running autofix")
    if autofix_main() != 0:
        print("[PREFLIGHT][FAIL] autofix failed")
        return 1
    print("[PREFLIGHT] Re-running tests")
    if test_main() != 0:
        print("[PREFLIGHT][FAIL] tests failed after autofix")
        return 1
    print("[PREFLIGHT] Preflight complete")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
